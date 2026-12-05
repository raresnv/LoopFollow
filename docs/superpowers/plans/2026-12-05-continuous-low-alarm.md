# Continuous Urgent Low Alarm Implementation Plan

> Execute inline in the existing isolated TestFlight feature checkouts, preserving local work.

**Goal:** Add manually stopped continuous urgent-low playback to both apps.

**Architecture:** Keep existing notification policy and add persisted episode and
acknowledgement state. Inject a sound interface into the notifier for deterministic
tests. Use one independent AVAudioPlayer per app, with notification actions scoped
to episode tokens, and visible Stop controls on Home and in alarm settings.

**Tech Stack:** Swift, Combine, AVFoundation, SwiftUI, UserNotifications, Xcode.

### 1. Behavioral regression tests

- [x] Extend `Scripts/critical-alert-tests/main.swift` in both repositories with
  fake sound playback. Test latching through recovery, five minutes measured from
  Stop, recovery during that pause, duplicate readings, relaunch, mute/cancel,
  stale notification actions, and separate test playback. Run
  `bash Scripts/test-critical-alerts.sh`; observe the new API is initially missing.

### 2. State and playback

- [x] Extend `UrgentLowGlucosePolicy.swift` with optional persisted active token,
  acknowledgement deadline and timestamp. Optional fields preserve old state.
- [x] Extend `UrgentLowGlucoseNotifier.swift` with injected `UrgentLowAlarmSound`,
  published active/test/error state, `acknowledge`, `stopTestAlarm`, `setMuted`,
  `restorePlayback`, episode-scoped `handleAction` and static categories. Start
  audio independently of notification delivery success, preserving retry guards.
- [x] Add `UrgentLowGlucoseAlarmSound.swift` and a generated PCM WAV resource in
  each app. Set `numberOfLoops = -1`, activate `.playback` with `.duckOthers`,
  handle interruption-end, foreground and media reset. Stop cancels resume intent.

### 3. App integration

- [x] Add shared Stop banner and test Stop control to
  `UrgentLowGlucoseSettingsSection.swift`. Explain media volume/background limits.
- [x] Loop: register categories in `NotificationManager`, route actions in
  `LoopAppManager`, restore/pause using `AlertManager` mute settings, show banner
  as the `StatusTableViewController` table header, add sources/resource to pbxproj.
- [x] LoopFollow: register all categories centrally in `AppDelegate`, route Stop
  actions, observe settings and restore only after StorageReadiness. Add the banner
  to `MainTabView`. Give urgent playback priority in `AlarmManager`; ordinary
  alarm recovery must never stop it. Preserve all existing category registrations.

### 4. Verification and delivery

- [x] Run behavioral tests in standard and critical configurations for both apps.
- [x] Run `git diff --check`, Swift parsing, and property-list validation.
- [x] Copy verified Loop changes into the workspace's pinned Loop checkout and
  build `LoopWorkspace` and `LoopFollow` for generic iOS with derived data in /tmp.
- [x] Review final changes and update each `CriticalAlerts.md` with behavior,
  verification results and physical-device checklist. Commit source changes,
  pin the new Loop commit in LoopWorkspace, and continue the existing authorized
  TestFlight release process after verification.

## Results

41 behavioral tests pass in each configuration in each app (164 executions).
Native local workspace and SwiftUI macro services were blocked by the sandbox;
the actual iOS audio core typechecked locally and both full signed Release
archives passed on GitHub runners. Loop 3.14.13 (61) and LoopFollow 8.0.0 (9)
are Approved and Testing for the account holder. No physical iPhone test or app
installation was performed by the agent.

Default-branch promotion remains blocked pending explicit user approval by the
automatic approval review. Existing `main` branches are unchanged; feature
branches, original checkouts and all existing work remain preserved.
