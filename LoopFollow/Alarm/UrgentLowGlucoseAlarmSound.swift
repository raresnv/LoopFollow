import AVFoundation
import UIKit

/// Owns only the urgent-low player. Other alarm recovery cannot stop this sound.
/// No silent keepalive: background playback exists only while the alarm sounds.
final class UrgentLowGlucoseAlarmSound: UrgentLowAlarmSound {
    private var player: AVAudioPlayer?
    private var playbackRequested = false
    private var interrupted = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self = self,
                  let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
            self.interrupted = type == .began
            if type == .ended { self.resumeIfRequested() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            self?.player = nil
            self?.interrupted = false
            self?.resumeIfRequested()
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // Queue behind route reconfiguration. Stop clears the intent before
            // this block can resume playback after an output is disconnected.
            DispatchQueue.main.async { self?.resumeIfRequested() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.resumeIfRequested()
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func start() -> String? {
        dispatchPrecondition(condition: .onQueue(.main))
        playbackRequested = true
        guard !interrupted else { return "Audio is interrupted. The alarm will try to resume when the interruption ends." }
        guard player?.isPlaying != true else { return nil }
        AlarmSound.stop() // Urgent playback takes priority over ordinary alarm audio.
        do {
            guard let url = Bundle.main.url(forResource: "UrgentLowGlucoseAlarm", withExtension: "wav") else {
                return "The alarm sound could not be loaded. Check notification permissions for the separate notification sound."
            }
            // Ducking also allows mixing, which permits background activation
            // without attempting to take exclusive ownership from other audio.
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            try session.setActive(true)
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.numberOfLoops = -1
            newPlayer.volume = 1
            guard newPlayer.prepareToPlay(), newPlayer.play() else {
                return "Continuous audio could not start. Check media volume and audio output; Check notification permissions for the separate notification sound."
            }
            player = newPlayer
            return nil
        } catch {
            NSLog("Urgent low continuous audio failed: %@", error.localizedDescription)
            return "Continuous audio is unavailable: " + error.localizedDescription
        }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        playbackRequested = false
        player?.stop()
        player = nil
        // The app may have other players (including LoopFollow background
        // refresh audio). Do not deactivate their shared AVAudioSession here.
    }

    private func resumeIfRequested() {
        guard playbackRequested else { return }
        if let error = start() { NSLog("Urgent low audio resume failed: %@", error) }
    }
}
