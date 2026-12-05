import SwiftUI
import UserNotifications
import UIKit

struct UrgentLowGlucoseSettingsSection: View {
    let muteExplanation: String
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(UrgentLowGlucoseNotifier.enabledKey) private var enabled = true
    @State private var permissionStatus = "Checking…"
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        Section {
            Toggle("Alert below 60 mg/dL", isOn: $enabled)
                .onChange(of: enabled) { enabled in
                    if enabled { requestPermission() } else { UrgentLowGlucoseNotifier.shared.cancel() }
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
            Button("Play Test Alert (Loud)") {
                testing = true
                UrgentLowGlucoseNotifier.shared.sendTestAlert { error in
                    testing = false
                    testResult = error ?? "Test notification sent. Check that you heard it with your phone locked, Silent Mode on, and Sleep Focus on."
                }
            }.disabled(testing || !enabled)
            if let testResult = testResult { Text(testResult).font(.footnote).foregroundColor(.secondary) }
        } header: {
            Text("Urgent Low Glucose")
        } footer: {
            Text("Uses sensor readings no older than five minutes. Alerts again on new low readings at most every five minutes. Critical Alerts sound through Silent Mode and Focus when permitted; otherwise a standard notification is used. " + muteExplanation)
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
