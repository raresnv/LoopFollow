// LoopFollow
// UrgentLowGlucoseVolumeOverride.swift

import Foundation

protocol UrgentLowSystemVolume: AnyObject {
    var outputVolume: Float { get }
    func requestVolume(_ value: Float)
}

/// Owns the pre-alarm volume for one audible episode, including its recoveries.
/// A request is confirmed only by reading the actual system output volume.
final class UrgentLowGlucoseVolumeOverride {
    private let volume: UrgentLowSystemVolume
    private let schedule: UrgentLowGlucosePlaybackRecovery.Scheduler
    private var previousVolume: Float?
    private var cancelVerification: (() -> Void)?
    private var revision = 0
    private var attempts = 0
    private(set) var isActive = false
    var onIssue: ((String?) -> Void)?
    var onVerified: ((Float) -> Void)?

    init(volume: UrgentLowSystemVolume,
         schedule: @escaping UrgentLowGlucosePlaybackRecovery.Scheduler = UrgentLowGlucosePlaybackRecovery.scheduleTimer) {
        self.volume = volume
        self.schedule = schedule
    }

    deinit { cancelVerification?() }

    func start(previousVolume: Float? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        if !isActive {
            self.previousVolume = previousVolume ?? volume.outputVolume
            isActive = true
        }
        reapply()
    }

    func reapply() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isActive else { return }
        invalidateVerification()
        attempts = 0
        onIssue?(nil)
        requestMaximum()
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isActive else { return }
        isActive = false
        invalidateVerification()
        if let original = previousVolume { volume.requestVolume(original) }
        previousVolume = nil
        onIssue?(nil)
    }

    private func requestMaximum() {
        guard isActive else { return }
        attempts += 1
        volume.requestVolume(1)
        let expectedRevision = revision
        cancelVerification = schedule(0.25) { [weak self] in
            guard let self, self.isActive, self.revision == expectedRevision else { return }
            self.cancelVerification = nil
            let actual = self.volume.outputVolume
            if actual >= 0.98 {
                self.onIssue?(nil)
                self.onVerified?(actual)
            } else if self.attempts < 3 {
                self.requestMaximum()
            } else {
                self.onIssue?("Maximum media volume was not confirmed. Raise the media volume using Control Center or the volume buttons.")
            }
        }
    }

    private func invalidateVerification() {
        revision += 1
        cancelVerification?()
        cancelVerification = nil
    }
}
