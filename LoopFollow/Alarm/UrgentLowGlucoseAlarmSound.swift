// LoopFollow
// UrgentLowGlucoseAlarmSound.swift

import AVFoundation
import MediaPlayer
import UIKit

/// Owns only the urgent-low player. Other alarm recovery cannot stop this sound.
final class UrgentLowGlucoseAlarmSound: UrgentLowAlarmSound {
    private let driver = SystemUrgentLowPlaybackDriver()
    private let systemVolume = SystemUrgentLowVolumeControl()
    private var audioIssue: String?
    private var volumeIssue: String?
    private lazy var maximumVolume: UrgentLowGlucoseVolumeOverride = {
        let control = UrgentLowGlucoseVolumeOverride(volume: systemVolume)
        control.onIssue = { [weak self] issue in
            guard let self else { return }
            self.volumeIssue = issue
            if let issue { LogManager.shared.log(category: .alarm, message: "[UrgentLowAudio] " + issue) }
            self.publishIssue()
        }
        control.onVerified = { actual in
            LogManager.shared.log(category: .alarm, message: "[UrgentLowAudio] Maximum media volume verified (actual=\(actual))")
        }
        return control
    }()
    private var observers: [NSObjectProtocol] = []
    private var issueHandler: ((String?) -> Void)?
    private var recoveryAssertion: UIBackgroundTaskIdentifier = .invalid
    private lazy var recovery: UrgentLowGlucosePlaybackRecovery = {
        let controller = UrgentLowGlucosePlaybackRecovery(driver: driver, canPlay: {
            Storage.shared.alarmConfiguration.value.audioDuringCalls || !isOnPhoneCall()
        })
        controller.onIssue = { [weak self] issue in
            guard let self else { return }
            if let issue {
                LogManager.shared.log(category: .alarm, message: "[UrgentLowAudio] " + issue)
                self.beginRecoveryAssertion()
            } else {
                LogManager.shared.log(category: .alarm, message: "[UrgentLowAudio] Playback recovered")
                self.endRecoveryAssertion()
            }
            self.audioIssue = issue
            self.publishIssue()
        }
        return controller
    }()

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.recovery.isRequested else { return }
            if let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: value) == .began {
                self.driver.stop()
                self.beginRecoveryAssertion()
            }
            // Do not wait indefinitely for an ended event. Activation still
            // obeys iOS audio priority and the app's Audio During Calls setting.
            self.recovery.audioSessionChanged()
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.recovery.isRequested else { return }
            self.driver.stop()
            self.beginRecoveryAssertion()
            self.recovery.audioSessionChanged()
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            if let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: reason) == .categoryChange { return }
            self?.maximumVolume.reapply()
            self?.recovery.audioSessionChanged()
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.maximumVolume.reapply()
            self?.recovery.audioSessionChanged()
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func setPlaybackIssueHandler(_ handler: @escaping (String?) -> Void) {
        issueHandler = handler
    }

    func start() -> String? {
        dispatchPrecondition(condition: .onQueue(.main))
        if !recovery.isRequested {
            let previous = AlarmSound.stopForUrgentAlarm()
            maximumVolume.start(previousVolume: previous)
        }
        driver.beforePlayback = { [weak self] in self?.maximumVolume.reapply() }
        return recovery.start()
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        recovery.stop()
        maximumVolume.stop()
        systemVolume.removeControlAfterPendingUpdates()
        endRecoveryAssertion()
        LogManager.shared.log(category: .alarm, message: "[UrgentLowAudio] Playback request stopped")
        // Do not deactivate the shared session: speech or background refresh
        // audio may still be using it. No silent keepalive is added here.
    }

    private func publishIssue() {
        issueHandler?(audioIssue ?? volumeIssue)
    }

    private func beginRecoveryAssertion() {
        guard UIApplication.shared.applicationState == .background,
              recoveryAssertion == .invalid else { return }
        recoveryAssertion = UIApplication.shared.beginBackgroundTask(withName: "UrgentLowAudioRecovery") { [weak self] in
            self?.endRecoveryAssertion()
        }
    }

    private func endRecoveryAssertion() {
        guard recoveryAssertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(recoveryAssertion)
        recoveryAssertion = .invalid
    }
}

private final class SystemUrgentLowPlaybackDriver: UrgentLowPlaybackDriver {
    private var player: AVAudioPlayer?
    var beforePlayback: (() -> Void)?
    var isPlaying: Bool { player?.isPlaying == true }

    func play() throws {
        guard let url = Bundle.main.url(forResource: "UrgentLowGlucoseAlarm", withExtension: "wav") else {
            throw PlaybackError.missingSound
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.duckOthers])
        try session.setActive(true)
        beforePlayback?()
        let newPlayer = try AVAudioPlayer(contentsOf: url)
        newPlayer.numberOfLoops = -1
        newPlayer.volume = 1
        guard newPlayer.prepareToPlay(), newPlayer.play() else { throw PlaybackError.didNotStart }
        player = newPlayer
        let routes = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: "+")
        LogManager.shared.log(category: .alarm,
            message: "[UrgentLowAudio] Continuous player started (media volume=\(session.outputVolume), route=\(routes))")
    }

    func stop() {
        player?.stop()
        player = nil
    }

    private enum PlaybackError: LocalizedError {
        case missingSound, didNotStart
        var errorDescription: String? {
            switch self {
            case .missingSound: return "The alarm sound could not be loaded."
            case .didNotStart: return "The continuous audio player could not start."
            }
        }
    }
}

/// Uses the same system volume-view technique as LoopFollow's existing alarms.
/// No writable AVAudioSession outputVolume or private selector is used. iOS and
/// the output route can reject a request; the owner checks the observed volume.
private final class SystemUrgentLowVolumeControl: UrgentLowSystemVolume {
    private var volumeView: MPVolumeView?
    private var revision = 0
    var outputVolume: Float { AVAudioSession.sharedInstance().outputVolume }

    func requestVolume(_ value: Float) {
        dispatchPrecondition(condition: .onQueue(.main))
        revision += 1
        if volumeView == nil {
            let view = MPVolumeView(frame: CGRect(x: -200, y: -60, width: 180, height: 40))
            view.alpha = 0.001
            view.isUserInteractionEnabled = false
            volumeView = view
        }
        guard let view = volumeView else { return }
        if view.superview == nil {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let window = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)
                ?? scenes.flatMap { $0.windows }.first(where: \.isKeyWindow)
            window?.addSubview(view)
        }
        view.layoutIfNeeded()
        guard let slider = view.subviews.first(where: { $0 is UISlider }) as? UISlider else {
            LogManager.shared.log(category: .alarm, message: "[UrgentLowAudio] System media volume control is unavailable")
            return
        }
        slider.setValue(min(max(value, 0), 1), animated: false)
        slider.sendActions(for: .valueChanged)
        LogManager.shared.log(category: .alarm, message: "[UrgentLowAudio] Media volume requested (target=\(value), observed=\(outputVolume))")
    }

    func removeControlAfterPendingUpdates() {
        let expectedRevision = revision
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.revision == expectedRevision else { return }
            self.volumeView?.removeFromSuperview()
            self.volumeView = nil
        }
    }
}
