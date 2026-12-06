import SwiftUI
import UserNotifications
import UIKit

/// Home and settings share the same explicit acknowledgement control.
struct UrgentLowGlucoseAlarmBanner: View {
    @ObservedObject private var alarm = UrgentLowGlucoseNotifier.shared

    var body: some View {
        if alarm.isAlarmActive || alarm.isTestAlarmActive {
            VStack(alignment: .leading, spacing: 8) {
                Text(alarm.isAlarmActive ? "Urgent low alarm active" : "Test alarm active")
                    .font(.headline)
                Text("The alarm requests 100% media volume and stays active until you stop it. Stop restores your previous media volume.")
                    .font(.footnote)
                if !alarm.requiresAudioSession {
                    Text("Alarm sounds are muted in the app. Unmute in Alarms settings to hear this alarm.")
                        .font(.footnote)
                }
                if let issue = alarm.playbackIssue {
                    Text(issue).font(.footnote)
                }
                Button(alarm.isAlarmActive ? "Stop Alarm (5 min)" : "Stop Test Alarm") {
                    if alarm.isAlarmActive { alarm.acknowledge() } else { alarm.stopTestAlarm() }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .accessibilityHint("Stops the current alarm sound")
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.12))
        }
    }
}

struct UrgentLowGlucoseSettingsSection: View {
    let muteExplanation: String
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(UrgentLowGlucoseNotifier.enabledKey) private var enabled = true
    @ObservedObject private var alarm = UrgentLowGlucoseNotifier.shared
    @State private var permissionStatus = "Checking…"
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        Section {
            UrgentLowGlucoseAlarmBanner()
            Toggle("Alert below 60 mg/dL", isOn: $enabled)
                .onChange(of: enabled) { enabled in
                    if enabled { requestPermission() } else { alarm.cancel() }
                }
            HStack {
                Text("Critical Alerts")
                Spacer()
                Text(permissionStatus).foregroundColor(.secondary)
            }
            Button("Enable Alert Permissions", action: requestPermission)
            Button("Open Notification Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Play Continuous Test Alarm (Loud)") {
                testing = true
                alarm.sendTestAlert { error in
                    testing = false
                    testResult = error ?? "Test started at requested maximum media volume. Tap Stop Test Alarm to stop it and restore the previous volume. Check playback with the phone locked, Silent Mode on and Sleep Focus on."
                }
            }.disabled(testing || !enabled || alarm.isAlarmActive || alarm.isTestAlarmActive)
            if let testResult = testResult { Text(testResult).font(.footnote).foregroundColor(.secondary) }
        } header: {
            Text("Urgent Low Glucose")
        } footer: {
            Text("A fresh sensor reading below 60 mg/dL starts a continuous alarm. Recovery does not stop it. Stop silences it for five minutes; only a new low reading can restart it. Looping audio requests maximum media volume on the current audio route and restores the previous volume on Stop or Mute. If iOS does not apply the volume request, a warning is shown. The app must keep running. System interruptions can pause it. Critical notifications separately sound through Silent Mode and Focus when permitted; otherwise a standard notification is used. " + muteExplanation)
        }
        .onAppear(perform: refreshStatus)
        .onChange(of: scenePhase) { phase in if phase == .active { refreshStatus() } }
    }

    private func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: UrgentLowGlucoseNotifier.authorizationOptions) { _, _ in
            refreshStatus()
        }
    }

    private func refreshStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status: String
            if settings.authorizationStatus == .denied || settings.authorizationStatus == .notDetermined {
                status = "Permission needed"
            } else if !UrgentLowGlucoseNotifier.criticalAlertsBuildEnabled {
                status = "Unavailable in this build"
            } else {
                status = settings.criticalAlertSetting == .enabled ? "Enabled" : "Not enabled"
            }
            DispatchQueue.main.async { permissionStatus = status }
        }
    }
}
