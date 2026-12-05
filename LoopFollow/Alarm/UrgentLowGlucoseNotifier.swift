import Foundation
import UserNotifications

enum UrgentLowDeliveryMode { case disabled, standard, critical }

protocol UrgentLowNotificationCenter {
    func deliveryMode(completion: @escaping (UrgentLowDeliveryMode) -> Void)
    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void)
    func remove(identifiers: [String])
}

struct SystemUrgentLowNotificationCenter: UrgentLowNotificationCenter {
    func deliveryMode(completion: @escaping (UrgentLowDeliveryMode) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                completion(.disabled)
                return
            }
            completion(UrgentLowGlucoseNotifier.criticalAlertsBuildEnabled && settings.criticalAlertSetting == .enabled
                       ? .critical : .standard)
        }
    }

    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) {
        UNUserNotificationCenter.current().add(request, withCompletionHandler: completion)
    }

    func remove(identifiers: [String]) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

protocol UrgentLowGlucoseStore: AnyObject {
    var isEnabled: Bool { get }
    var savedState: Data? { get set }
}

final class UserDefaultsUrgentLowGlucoseStore: UrgentLowGlucoseStore {
    private let defaults = UserDefaults.standard
    private let stateKey = "urgentLowGlucoseAlertState.v1"
    var isEnabled: Bool { defaults.object(forKey: UrgentLowGlucoseNotifier.enabledKey) as? Bool ?? true }
    var savedState: Data? {
        get { defaults.data(forKey: stateKey) }
        set { defaults.set(newValue, forKey: stateKey) }
    }
}

/// All entry points and state transitions run on the main queue. Authorization
/// and add callbacks may arrive later; revision checks prevent an obsolete low
/// from being posted after a recovery, snooze, or disabling the feature.
final class UrgentLowGlucoseNotifier {
    static let shared = UrgentLowGlucoseNotifier()
    static let enabledKey = "urgentLowGlucoseAlertsEnabled"
    static let notificationIdentifier = "urgentLowGlucose.below60"
    static let testIdentifier = "urgentLowGlucose.test"

    static var criticalAlertsBuildEnabled: Bool {
        #if CRITICAL_ALERTS_ENABLED
        return true
        #else
        return false
        #endif
    }

    static var authorizationOptions: UNAuthorizationOptions {
        var options: UNAuthorizationOptions = [.alert, .sound, .badge]
        if criticalAlertsBuildEnabled { options.insert(.criticalAlert) }
        return options
    }

    private let center: UrgentLowNotificationCenter
    private let store: UrgentLowGlucoseStore
    private let now: () -> Date
    private var policy: UrgentLowGlucosePolicy
    private var latestObservedDate: Date?
    private var pendingReading: UrgentLowGlucosePolicy.Reading?
    private var revision = 0
    private var isAddingNotification = false
    private var deferredReading: (reading: UrgentLowGlucosePolicy.Reading, muted: Bool)?

    init(center: UrgentLowNotificationCenter = SystemUrgentLowNotificationCenter(),
         store: UrgentLowGlucoseStore = UserDefaultsUrgentLowGlucoseStore(), now: @escaping () -> Date = Date.init) {
        self.center = center
        self.store = store
        self.now = now
        policy = store.savedState
            .flatMap { try? JSONDecoder().decode(UrgentLowGlucosePolicy.self, from: $0) }
            ?? UrgentLowGlucosePolicy()
        latestObservedDate = policy.lastReadingDate
    }

    var isEnabled: Bool {
        store.isEnabled
    }

    func update(milligramsPerDeciliter: Double, date: Date, muted: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isEnabled else { cancel(); return }
        let reading = UrgentLowGlucosePolicy.Reading(milligramsPerDeciliter: milligramsPerDeciliter, date: date)
        // A backwards wall-clock adjustment must not suppress fresh lows until
        // the previously recorded (now future) timestamp catches up.
        if reading.isFresh(at: now()), let latest = latestObservedDate, latest > now() {
            policy = UrgentLowGlucosePolicy()
            latestObservedDate = nil
            revision += 1
            pendingReading = nil
            isAddingNotification = false
            deferredReading = nil
        }
        guard reading.isFresh(at: now()),
              latestObservedDate.map({ date >= $0 }) ?? true,
              pendingReading != reading else { return }

        // Wait for an in-flight add to finish before handling another low.
        // Otherwise a slow completion could bypass the five-minute repeat limit.
        if isAddingNotification, reading.milligramsPerDeciliter < 60 {
            latestObservedDate = date
            deferredReading = (reading, muted)
            return
        }

        switch policy.decision(for: reading, now: now()) {
        case .ignore:
            return
        case .consume:
            advanceRevision(to: date)
            record(reading)
        case .recover:
            advanceRevision(to: date)
            record(reading)
            center.remove(identifiers: [Self.notificationIdentifier])
        case .notify:
            advanceRevision(to: date)
            pendingReading = reading
            let currentRevision = revision
            center.deliveryMode { [weak self] mode in
                DispatchQueue.main.async {
                    guard let self = self, self.revision == currentRevision else { return }
                    guard self.isEnabled, reading.isFresh(at: self.now()), mode != .disabled else {
                        self.pendingReading = nil
                        return
                    }
                    let content = Self.content(for: reading, mode: mode, muted: muted)
                    let request = UNNotificationRequest(identifier: Self.notificationIdentifier, content: content, trigger: nil)
                    let submittedAt = self.now()
                    self.isAddingNotification = true
                    self.center.add(request) { [weak self] error in
                        DispatchQueue.main.async {
                            guard let self = self, self.revision == currentRevision else { return }
                            self.pendingReading = nil
                            self.isAddingNotification = false
                            let deferred = self.deferredReading
                            self.deferredReading = nil
                            if let error = error {
                                NSLog("Urgent low notification could not be scheduled: %@", error.localizedDescription)
                            } else {
                                self.record(reading, notifiedAt: submittedAt)
                            }
                            if let deferred = deferred {
                                self.update(milligramsPerDeciliter: deferred.reading.milligramsPerDeciliter,
                                            date: deferred.reading.date, muted: deferred.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    func cancel() {
        dispatchPrecondition(condition: .onQueue(.main))
        revision += 1
        pendingReading = nil
        isAddingNotification = false
        deferredReading = nil
        center.remove(identifiers: [Self.notificationIdentifier])
    }

    private func advanceRevision(to date: Date) {
        revision += 1
        latestObservedDate = date
        pendingReading = nil
        isAddingNotification = false
        deferredReading = nil
    }

    private func record(_ reading: UrgentLowGlucosePolicy.Reading, notifiedAt: Date? = nil) {
        policy.record(reading, notifiedAt: notifiedAt)
        if let data = try? JSONEncoder().encode(policy) { store.savedState = data }
    }

    static func content(for reading: UrgentLowGlucosePolicy.Reading, mode: UrgentLowDeliveryMode,
                        muted: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("Urgent Low Glucose", comment: "Below-60 glucose notification title")
        let time = DateFormatter.localizedString(from: reading.date, dateStyle: .none, timeStyle: .short)
        let formatter = NumberFormatter()
        formatter.maximumFractionDigits = 1
        // A sub-60 fractional reading must not be displayed as 60 after rounding.
        formatter.roundingMode = .down
        let glucose = formatter.string(from: NSNumber(value: reading.milligramsPerDeciliter)) ?? String(reading.milligramsPerDeciliter)
        content.body = String(format: NSLocalizedString("Sensor glucose: %@ mg/dL at %@ (below 60 mg/dL). Check your glucose.",
                                                       comment: "Urgent low body: glucose in mg/dL and reading time"),
                              glucose, time)
        content.threadIdentifier = notificationIdentifier
        content.interruptionLevel = mode == .critical ? .critical : .timeSensitive
        content.sound = muted
            ? (mode == .critical ? .defaultCriticalSound(withAudioVolume: 0) : nil)
            : (mode == .critical ? .defaultCriticalSound(withAudioVolume: 1) : .default)
        return content
    }

    /// Tests notification delivery only; does not insert glucose or change dosing.
    func sendTestAlert(completion: @escaping (String?) -> Void) {
        center.deliveryMode { mode in
            guard mode != .disabled else {
                DispatchQueue.main.async { completion("Allow notifications in iPhone Settings first.") }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = NSLocalizedString("Test Urgent Low Alert", comment: "Test notification title")
            content.body = NSLocalizedString("This is a test. No glucose reading or insulin setting has changed.", comment: "Test notification body")
            content.interruptionLevel = mode == .critical ? .critical : .timeSensitive
            content.sound = mode == .critical ? .defaultCriticalSound(withAudioVolume: 1) : .default
            self.center.add(UNNotificationRequest(identifier: Self.testIdentifier, content: content, trigger: nil)) { error in
                DispatchQueue.main.async { completion(error?.localizedDescription) }
            }
        }
    }
}
