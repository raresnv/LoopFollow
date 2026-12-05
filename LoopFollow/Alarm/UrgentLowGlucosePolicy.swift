import Foundation

/// Notification policy only. This never changes glucose storage or insulin dosing.
struct UrgentLowGlucosePolicy: Codable {
    struct Reading: Equatable {
        let milligramsPerDeciliter: Double
        let date: Date

        func isFresh(at now: Date) -> Bool {
            let age = now.timeIntervalSince(date)
            return milligramsPerDeciliter.isFinite && milligramsPerDeciliter > 0
                && age >= 0 && age <= 5 * 60
        }
    }

    enum Decision { case ignore, consume, recover, notify }

    private(set) var lastReadingDate: Date?
    private(set) var lastNotificationDate: Date?

    func decision(for reading: Reading, now: Date) -> Decision {
        guard reading.isFresh(at: now),
              lastReadingDate.map({ reading.date > $0 }) ?? true else { return .ignore }
        guard reading.milligramsPerDeciliter < 60 else { return .recover }
        if let lastNotificationDate = lastNotificationDate,
           now >= lastNotificationDate,
           now.timeIntervalSince(lastNotificationDate) < 5 * 60 {
            return .consume
        }
        return .notify
    }

    mutating func record(_ reading: Reading, notifiedAt: Date? = nil) {
        lastReadingDate = reading.date
        if reading.milligramsPerDeciliter >= 60 {
            lastNotificationDate = nil
        } else if let notifiedAt = notifiedAt {
            lastNotificationDate = notifiedAt
        }
    }
}
