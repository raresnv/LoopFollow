// LoopFollow
// UrgentLowGlucosePlaybackRecovery.swift

import Foundation

protocol UrgentLowPlaybackDriver: AnyObject {
    var isPlaying: Bool { get }
    func play() throws
    func stop()
}

/// Tracks actual playback, independently of the notification's latched state.
/// A request remains active across session loss, but Stop invalidates every retry.
final class UrgentLowGlucosePlaybackRecovery {
    typealias Cancellation = () -> Void
    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Cancellation

    private let driver: UrgentLowPlaybackDriver
    private let schedule: Scheduler
    private let canPlay: () -> Bool
    private var cancelCheck: Cancellation?
    private var revision = 0
    private var failures = 0
    private var lastIssue: String?
    private(set) var isRequested = false
    var onIssue: ((String?) -> Void)?

    init(driver: UrgentLowPlaybackDriver,
         schedule: @escaping Scheduler = UrgentLowGlucosePlaybackRecovery.scheduleTimer,
         canPlay: @escaping () -> Bool = { true }) {
        self.driver = driver
        self.schedule = schedule
        self.canPlay = canPlay
    }

    deinit { cancelCheck?() }

    @discardableResult
    func start() -> String? {
        dispatchPrecondition(condition: .onQueue(.main))
        if !isRequested { failures = 0 }
        isRequested = true
        return checkPlayback()
    }

    /// Session notifications are hints, not a begin/end latch: iOS may never
    /// deliver an interruption-ended event, including for app-owned deactivation.
    func audioSessionChanged() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isRequested else { return }
        scheduleCheck(after: 0.25)
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        isRequested = false
        invalidateCheck()
        failures = 0
        driver.stop()
        report(nil)
    }

    @discardableResult
    private func checkPlayback() -> String? {
        guard isRequested else { return nil }
        guard canPlay() else {
            driver.stop()
            let issue = "Alarm audio is paused during the call. It will resume when permitted."
            report(issue)
            scheduleCheck(after: 1)
            return issue
        }
        do {
            let needsRestart = !driver.isPlaying
            if needsRestart { try driver.play() }
            guard driver.isPlaying else { throw PlaybackError.didNotStart }
            failures = 0
            report(nil, force: needsRestart)
            scheduleCheck(after: 1)
            return nil
        } catch {
            failures = min(failures + 1, 4)
            let issue = "Alarm audio is paused; retrying: " + error.localizedDescription
            report(issue)
            // Retry while requested, with capped backoff. Do not equate an
            // accepted start request with a player that is still sounding.
            scheduleCheck(after: min(pow(2, Double(failures - 1)), 8))
            return issue
        }
    }

    private func scheduleCheck(after delay: TimeInterval) {
        invalidateCheck()
        let expectedRevision = revision
        cancelCheck = schedule(delay) { [weak self] in
            guard let self, self.isRequested, self.revision == expectedRevision else { return }
            self.cancelCheck = nil
            self.checkPlayback()
        }
    }

    private func invalidateCheck() {
        revision += 1
        cancelCheck?()
        cancelCheck = nil
    }

    private func report(_ issue: String?, force: Bool = false) {
        guard force || lastIssue != issue else { return }
        lastIssue = issue
        onIssue?(issue)
    }

    private static func scheduleTimer(after delay: TimeInterval, action: @escaping () -> Void) -> Cancellation {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in action() }
        // Keep monitoring during scrolling and other UI tracking modes too.
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }

    private enum PlaybackError: LocalizedError {
        case didNotStart
        var errorDescription: String? { "The player did not start." }
    }
}
