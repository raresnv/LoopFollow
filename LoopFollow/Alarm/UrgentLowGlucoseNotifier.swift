import Foundation
import Combine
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
protocol UrgentLowAlarmSound: AnyObject {
    /// Idempotent while playing. Returns a user-visible error if playback fails.
    func start() -> String?
    func stop()
    func setPlaybackIssueHandler(_ handler: @escaping (String?) -> Void)
}

extension UrgentLowAlarmSound {
    func setPlaybackIssueHandler(_ handler: @escaping (String?) -> Void) {}
}

final class UrgentLowGlucoseNotifier: ObservableObject {
    #if os(iOS)
    static let shared = UrgentLowGlucoseNotifier(sound: UrgentLowGlucoseAlarmSound())
    #endif
    static let enabledKey = "urgentLowGlucoseAlertsEnabled"
    static let notificationIdentifier = "urgentLowGlucose.below60"
    static let testIdentifier = "urgentLowGlucose.test"

    static let alarmCategoryIdentifier = "urgentLowGlucose.alarm"
    static let testCategoryIdentifier = "urgentLowGlucose.testAlarm"
    static let stopActionIdentifier = "urgentLowGlucose.stop"
    static let stopTestActionIdentifier = "urgentLowGlucose.stopTest"
    private static let tokenKey = "urgentLowAlarmToken"

    static var notificationCategories: Set<UNNotificationCategory> {
        let stop = UNNotificationAction(identifier: stopActionIdentifier,
            title: NSLocalizedString("Stop Alarm (5 min)", comment: "Acknowledge urgent low alarm"), options: [])
        let stopTest = UNNotificationAction(identifier: stopTestActionIdentifier,
            title: NSLocalizedString("Stop Test Alarm", comment: "Stop looping test alarm"), options: [])
        return [UNNotificationCategory(identifier: alarmCategoryIdentifier, actions: [stop], intentIdentifiers: [], options: []),
                UNNotificationCategory(identifier: testCategoryIdentifier, actions: [stopTest], intentIdentifiers: [], options: [])]
    }

    @Published private(set) var isAlarmActive = false
    @Published private(set) var isTestAlarmActive = false
    @Published private(set) var playbackIssue: String?
    private var testToken: String?
    private var testRevision = 0
    private var muted = false
    private var audioRequested = false
    private var soundAttempted = false
    private let sound: UrgentLowAlarmSound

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
    private var deferredReading: UrgentLowGlucosePolicy.Reading?

    init(center: UrgentLowNotificationCenter = SystemUrgentLowNotificationCenter(),
         store: UrgentLowGlucoseStore = UserDefaultsUrgentLowGlucoseStore(), sound: UrgentLowAlarmSound, now: @escaping () -> Date = Date.init) {
        self.sound = sound
        self.center = center
        self.store = store
        self.now = now
        policy = store.savedState
            .flatMap { try? JSONDecoder().decode(UrgentLowGlucosePolicy.self, from: $0) }
            ?? UrgentLowGlucosePolicy()
        latestObservedDate = policy.lastReadingDate
        isAlarmActive = policy.activeAlarmToken != nil && store.isEnabled
        sound.setPlaybackIssueHandler { [weak self] issue in
            guard let self, self.requiresAudioSession else { return }
            self.playbackIssue = issue
        }
    }

    var isEnabled: Bool {
        store.isEnabled
    }

    /// Other app audio owners must not deactivate the shared session while an
    /// unmuted alarm needs it, even if its player is temporarily interrupted.
    var requiresAudioSession: Bool {
        isEnabled && !muted && (isAlarmActive || isTestAlarmActive)
    }

    func update(milligramsPerDeciliter: Double, date: Date, muted: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isEnabled else { cancel(); return }
        setMuted(muted)
        let reading = UrgentLowGlucosePolicy.Reading(milligramsPerDeciliter: milligramsPerDeciliter, date: date)
        // A backwards wall-clock adjustment must not suppress fresh lows until
        // the previously recorded (now future) timestamp catches up.
        if reading.isFresh(at: now()), let latest = latestObservedDate, latest > now() {
            let token = policy.activeAlarmToken
            let hadPause = policy.acknowledgedUntil != nil && policy.acknowledgedUntil! > now()
            policy = UrgentLowGlucosePolicy()
            policy.activeAlarmToken = token
            if hadPause { policy.acknowledgedUntil = now().addingTimeInterval(300) }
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
            deferredReading = reading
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
            if !isAlarmActive { center.remove(identifiers: [Self.notificationIdentifier]) }
        case .notify:
            if !muted { beginAlarm() }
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
                    let content = Self.content(for: reading, mode: mode, muted: self.muted)
                    content.categoryIdentifier = Self.alarmCategoryIdentifier
                    if let token = self.policy.activeAlarmToken { content.userInfo[Self.tokenKey] = token }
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
                                self.update(milligramsPerDeciliter: deferred.milligramsPerDeciliter,
                                            date: deferred.date, muted: self.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Called only after persisted mute/snooze settings have been loaded.
    func restorePlayback(muted: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isEnabled else { cancel(); return }
        self.muted = muted
        synchronizePlayback()
    }

    func setMuted(_ muted: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.muted = muted
        synchronizePlayback()
    }

    private func beginAlarm() {
        guard !isAlarmActive else { synchronizePlayback(); return }
        stopTestAlarm()
        policy.activeAlarmToken = UUID().uuidString
        isAlarmActive = true
        persist()
        synchronizePlayback()
    }

    private func synchronizePlayback() {
        let shouldPlay = requiresAudioSession
        if shouldPlay && !audioRequested {
            soundAttempted = true
            playbackIssue = sound.start()
            audioRequested = playbackIssue == nil
        } else if !shouldPlay && soundAttempted {
            sound.stop()
            audioRequested = false
            soundAttempted = false
            playbackIssue = nil
        }
    }

    func acknowledge() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isAlarmActive else { return }
        policy.acknowledge(at: now(), latestReadingDate: latestObservedDate)
        cancel()
    }

    @discardableResult
    func handleAction(_ action: String, request: UNNotificationRequest) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        if action == Self.stopActionIdentifier {
            if request.identifier == Self.notificationIdentifier,
               let token = request.content.userInfo[Self.tokenKey] as? String,
               token == policy.activeAlarmToken { acknowledge() }
            return true
        }
        if action == Self.stopTestActionIdentifier {
            if request.identifier == Self.testIdentifier,
               let token = request.content.userInfo[Self.tokenKey] as? String,
               token == testToken { stopTestAlarm() }
            return true
        }
        return false
    }

    func stopTestAlarm() {
        dispatchPrecondition(condition: .onQueue(.main))
        testRevision += 1
        testToken = nil
        isTestAlarmActive = false
        synchronizePlayback()
        center.remove(identifiers: [Self.testIdentifier])
    }

    func cancel() {
        dispatchPrecondition(condition: .onQueue(.main))
        policy.activeAlarmToken = nil
        isAlarmActive = false
        stopTestAlarm()
        synchronizePlayback()
        persist()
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
        persist()
    }

    private func persist() {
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

    /// Loops a test sound without inserting glucose or changing dosing/history.
    func sendTestAlert(completion: @escaping (String?) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isEnabled, !isAlarmActive else {
            completion("Stop the current glucose alarm before testing.")
            return
        }
        testRevision += 1
        let currentRevision = testRevision
        center.deliveryMode { [weak self] mode in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.testRevision == currentRevision, self.isEnabled, !self.isAlarmActive else {
                    completion("Test cancelled.")
                    return
                }
                guard mode != .disabled else {
                    completion("Allow notifications in iPhone Settings first.")
                    return
                }
                let token = UUID().uuidString
                self.testToken = token
                self.isTestAlarmActive = true
                self.synchronizePlayback()
                let content = UNMutableNotificationContent()
                content.title = NSLocalizedString("Test Urgent Low Alert", comment: "Test notification title")
                content.body = NSLocalizedString("This is a test. Tap Stop Test Alarm to stop the sound. No glucose reading or insulin setting has changed.", comment: "Test notification body")
                content.categoryIdentifier = Self.testCategoryIdentifier
                content.userInfo[Self.tokenKey] = token
                content.interruptionLevel = mode == .critical ? .critical : .timeSensitive
                content.sound = self.muted
                    ? (mode == .critical ? .defaultCriticalSound(withAudioVolume: 0) : nil)
                    : (mode == .critical ? .defaultCriticalSound(withAudioVolume: 1) : .default)
                self.center.add(UNNotificationRequest(identifier: Self.testIdentifier, content: content, trigger: nil)) { error in
                    DispatchQueue.main.async {
                        guard self.testRevision == currentRevision else { completion("Test cancelled."); return }
                        completion(error?.localizedDescription ?? self.playbackIssue)
                    }
                }
            }
        }
    }
}
