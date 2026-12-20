# Below-60 glucose alerts

## LoopFollow 9.0.0 (12) — 20 December 2026

[TestFlight build 12](https://appstoreconnect.apple.com/teams/24bb299b-1637-46dc-a1c0-acbde89e9955/apps/6807124873/testflight/ios/22c3a99a-3452-4356-bdd3-4fa2da6b4a2d)
was built from `44730a600c12e12ee8257a6fbb13ee94e7d94708` on
`codex/critical-low-glucose-alerts`, based on upstream `v9.0.0`.
The local urgent-low alarm runs before LF Hub filters ordinary alarms. Its Stop
actions share notification registration with Hub acknowledgement and snooze.
Speech and ordinary alarms keep the shared audio session active while urgent
playback needs it. APNs key migration and remote settings export now account
for the target environment.

- Seven local APNs tests passed. The [release workflow](https://github.com/raresnv/LoopFollow/actions/runs/50622966570)
  passed 44 checks in each notification configuration and 19 playback and
  volume checks. It verified Critical Alerts in the signed app and profile,
  plus the shared LoopFollow App Group in the notification extension signature
  and profile. The existing distribution certificate remained valid.
- Apple received the upload at 12:20 UTC and finished processing at 12:23 UTC.
  At verification, Internal Testers showed **Testing** and External Testers
  showed **Waiting for Review**. The workflow did not request tester emails.
- Physical iPhone playback, locked-screen behavior, volume restoration and
  remote delivery remain unverified for this build.

## Maximum media-volume request — 6 December 2026

The affected iPhone's log showed the continuous player successfully running on
Speaker with `media volume=0.0`. The audible 3–4 second notification was separate
from the inaudible loop. At the user's explicit request, urgent-low playback and
its continuous test now request 100% system media volume. Ordinary alarm volume
settings remain separate. Mute, Snooze All and disabling the feature still apply.

The original volume is captured once per audible episode, remains unchanged
through playback recoveries, and is restored on Stop or Mute. Taking over from an
ordinary alarm transfers its original volume without queuing a delayed restore
that could silence the urgent player. Stop invalidates pending verification and
retry callbacks before restoring volume. A later unmute is a new audible episode.

AVAudioSession.outputVolume is read-only. This uses the same MPVolumeView/UISlider
technique as LoopFollow's existing volume override, with one retained system
control and bounded verification of the actual output volume. A requested value
is not treated as proof: success is logged only when observed volume is at least
98%. If three requests are not confirmed, the UI instructs the user to raise media
volume manually. The control is removed after Stop. Physical-device behavior,
including a locked phone and the intended audio route, must be verified; iOS or
the route may reject or limit a programmatic request. No private selectors or
undocumented system-volume setter are used.

The tests cover a zero-volume start, original-volume restoration, recovery without
overwriting the snapshot, Stop racing a retry, refused and delayed system volume
changes, ordinary-alarm handoff, and stale callbacks from previous episodes.

Physical-iPhone checks for the maximum-volume change:

1. Select the intended audio route and set media volume to zero in Control Center.
   Start **Play Continuous Test Alarm (Loud)**. Confirm the media volume rises and
   the alarm keeps repeating for at least one minute while the app stays open.
2. Press Stop. Confirm sound stays stopped and media volume returns to zero.
   Repeat from a nonzero starting volume and confirm that exact volume returns.
3. Repeat with Silent Mode and Sleep Focus enabled and then with the phone locked.
   Check Mute/Snooze All and the intended Bluetooth or headphone route separately.
4. In Menu → View Log, search `UrgentLowAudio`. Look for
   `Maximum media volume verified (actual=...)`; an observed value, rather than a
   requested slider value, confirms the override. If the request is refused, the
   alarm status should show the instruction to raise volume manually.

### Maximum-volume release: LoopFollow 8.0.0 (11)

- Source commit: `a9f1f89006453c2c07cea564250eb7f8dbfde3fd`.
- [Hosted regression and iPhone-SDK checks](https://github.com/raresnv/LoopFollow/actions/runs/47636807179)
  passed: 44 notifier/policy tests in each build configuration and 19 playback and
  volume-controller tests, for 107 executions. The iOS backend typecheck passed.
- [Signed TestFlight release](https://github.com/raresnv/LoopFollow/actions/runs/47636819539),
  build job `146042173652`, checked out source `a9f1f89` and repeated all 107 checks.
  The full Release archive passed, and the exported IPA was verified as
  **8.0.0 (11)** with Critical Alerts in its code signature and provisioning profile.
- On 6 December 2026, signing verification completed at 10:18 UTC, Apple upload at
  10:20 UTC, and processing and tester distribution at 10:23 UTC. The release
  workflow completed successfully. No external tester notification emails were
  requested (`notify_external_testers: false`).
- The volume request, audible loop, locked-phone behavior and volume restoration
  still require the physical-iPhone checks above. Automated checks and a signed
  archive do not establish that iOS accepted the volume request on that device.

## Continuous playback recovery correction — 5 December 2026

A device report on build 9 described the continuous test becoming silent while
LoopFollow stayed open, with Test alarm active still visible and media volume up.
Code review identified a concrete unprotected session owner: completion of a
spoken glucose announcement called `AVAudioSession.setActive(false)` even when an
urgent alarm needed the session. That stops the player without acknowledging the
alarm. The old sound implementation also assumed an accepted start request meant
playback continued and could remain stuck waiting for an interruption-ended event.
This is a demonstrated code path, not confirmation of the exact device event.

The correction protects the shared session after speech, periodically checks the
real AVAudioPlayer's isPlaying state, and reactivates/rebuilds stopped playback
while the alarm is requested. Retry timing is capped, and Stop invalidates every
queued callback. Mute stops recovery, call audio policy is honored, and audio
failures/recovery update the on-screen status and exported app logs. There is no
new silent keepalive and no change to glucose, dosing, thresholds or rearming.

The regression suite now runs the production recovery controller against a fake
player and deterministic scheduler, including session deactivation with no audio
notifications, missing interruption-ended events, repeated failures, twenty minutes
of healthy playback, call policy and a Stop racing an already queued retry. Native
SDK typechecking also covers the iOS player implementation. These checks do not
substitute for repeating the continuous test on the affected iPhone.

### Playback-recovery release: LoopFollow 8.0.0 (10)

- Source commit: `2a5f3dc6bd1a66b63aba7cbd2979d05c28d4f2db`.
- [Regression and iPhone-SDK checks](https://github.com/raresnv/LoopFollow/actions/runs/47540684940)
  passed: 44 notifier/policy tests in each build configuration and 11 production
  playback-controller tests, for 99 executions. The iOS backend typecheck passed.
- [Signed release job, attempt 2](https://github.com/raresnv/LoopFollow/actions/runs/47531292133/attempts/2),
  job `145738122660`, checked out source `2a5f3dc` from the feature branch.
  The reused workflow retains its original run-head metadata; the checkout log
  records the actual corrected source. The build again ran all 99 checks.
- The full Release archive passed. Its exported IPA was verified as
  **8.0.0 (10)** with Critical Alerts in the actual signature and provisioning
  profile. Apple upload completed at 16:23 UTC on 5 December 2026; processing and
  distribution completed at 16:25 UTC. No external tester notification emails were requested (`notify_external_testers: false`).
- The affected iPhone's foreground continuous test still needs to be repeated
  after installing build 10. Run it for at least a minute, confirm that it keeps
  repeating, then press Stop and confirm it stays stopped. Also check the new
  muted-status message if the alarm is intentionally silenced in the app.

## Continuous alarm — 5 December 2026

A fresh reading strictly below 60 mg/dL starts a looping app-owned sound alongside
its Critical Alert notification. The alarm stays active through recovery until
explicitly stopped. Use **Stop Alarm (5 min)** on Home, in urgent-low settings, or
as an expanded notification action. Opening or dismissing a notification does not
acknowledge the alarm. Old notification actions cannot stop a later episode.

Stop starts a five-minute pause measured from acknowledgement. Only a new, fresh
low reading after that pause can restart the alarm. Recovery does not shorten the
pause. Active episodes and acknowledgement pauses persist across launches; an
unacknowledged alarm resumes after app settings are loaded. Mute silences active
playback; unmuting can resume it. Disabling the feature cancels playback. The
separate continuous test has its own Stop action and does not change glucose,
insulin, alarm history, or the real alarm's acknowledgement pause.

The continuous player uses media volume and the current output route, including
headphones/Bluetooth. It uses AVAudioPlayer's indefinite loop and the existing
audio background mode. It attempts to resume after an ended interruption, audio
route change, media-services reset or foregrounding when still requested. It
cannot guarantee sound while iOS interrupts/suspends/terminates the app, after
force-quit, at zero media volume, or without incoming sensor data for a new alarm.
The separately delivered Critical Alert notification retains its own sound and
permission requirements. This feature does not use a silent audio keepalive.

Physical-iPhone checks before relying on this build:

1. Raise media volume; select the intended audio output. Start **Play Continuous
   Test Alarm (Loud)** in urgent-low settings. Confirm it continues through
   multiple repetitions with the phone locked, Silent Mode and Sleep Focus on.
2. Expand the notification and press **Stop Test Alarm**; confirm sound stops.
   Repeat and stop from Home and from settings. Test the desired Bluetooth route.
3. Test an incoming call and return to the app; check interruption/resumption.
   Repeat with Mute enabled and with the feature disabled while sounding.
4. Observe a real low without injecting glucose into the dosing app: recovery
   should leave the alarm active until Stop. After Stop, confirm no restart before
   five minutes and restart only on a fresh new low reading after the pause.

Implementation verification before release:

- 41 behavioral tests pass with each of the standard and Critical Alert flags
  in each app (164 executions total), using fake sound and notification delivery.
- The actual notifier, policy and AVAudioPlayer implementation typecheck against
  the iPhoneOS SDK for arm64/iOS 16.2. Project files, Ruby release scripts and
  whitespace checks pass.
- Local full app builds are blocked by sandboxed Xcode workspace services
  (`is not a workspace file`); direct SwiftUI typechecking is blocked by its
  macro plugin sandbox. Full Release archives and production signing passed through the existing
  GitHub TestFlight workflows for both apps; see the release results below.
- No physical-iPhone audible test has been performed by this implementation.

### Continuous-alarm TestFlight release

- LoopFollow **8.0.0 (9)** was built from `9647769` by
  [GitHub run 47531292133, attempt 1](https://github.com/raresnv/LoopFollow/actions/runs/47531292133/attempts/1).
  The full Release archive passed, and the exported IPA's code signature and
  provisioning profile both contain Critical Alerts. Upload completed at 14:44 UTC
  on 5 December; processing and distribution completed at 14:46 UTC.
- App Store Connect shows the build as **Approved** and **Testing** in Internal
  Testers, which includes the account holder. Existing build 8 remains available;
  the account was still running build 8 when availability was checked.
- [Build 9 in App Store Connect](https://appstoreconnect.apple.com/teams/24bb299b-1637-46dc-a1c0-acbde89e9955/apps/6807124873/testflight/ios/071ba99f-3776-4141-976f-bf1cccbacfa4).
- No iPhone was updated or tested audibly by the agent. Use the continuous test
  and physical-device checklist above after updating from TestFlight.

On 20 December 2026, `main` incorporated the LoopFollow 9.0.0 (12) changes.
The scheduled Build LoopFollow workflow checks for upstream changes on Sundays.
It builds from `main` after a successful sync with new commits or on the second
Sunday of the month. Resolve upstream merge conflicts before retrying a failed
sync. The release runs the alarm checks and verifies the signed app before upload.

Current behavior supersedes the notification-only recovery behavior described
in the original implementation notes below. No dosing or glucose-storage code
has been changed.


The Urgent Low Glucose section in Alarm Settings enables a local alert for a
fresh sensor reading **strictly below 60 mg/dL** (about 3.3 mmol/L). The default is
on. The alert does not change glucose data, predictions, safety limits, or dosing.

Only the newest received reading is considered. Readings more than five minutes
old, future-dated readings, non-finite values, and
nonpositive values do not trigger an alert. Historical/out-of-order readings and
duplicate timestamps cannot retrigger it. There are no predicted or scheduled
future glucose alarms in this feature.

New low notifications retain their five-minute repeat limit. Once continuous
playback is active, recovery does not clear or stop the alarm; explicit Stop is
required and starts its own five-minute acknowledgement pause. Duplicate suppression
and the repeat limit persist across app launches. Scheduling failures and denied
notification permission remain retryable on another evaluation. A delayed
authorization callback is discarded if a newer reading has recovered or the
feature has been disabled. No notification is posted once its reading is stale.

The app's Mute All setting silences this alarm too. Snooze All pauses it; onboarding also pauses it. Per-alarm schedules and snoozes do not disable this separate below-60 alarm. Ordinary CGM alarms remain
independent. Keep them enabled while testing this addition.

## Signing and permission

Standard builds use a normal sound and Time Sensitive interruption level. They
**cannot guarantee sound through Silent Mode or Focus**. No signing capabilities
are added to standard builds.

For genuine Critical Alerts:

1. Obtain Apple's Critical Alerts entitlement for the Apple Developer team and
   the main app identifier being signed. A different app or developer team's
   entitlement is insufficient. Approval cannot be granted by changing code.
2. Enable the approved capability and refresh the provisioning profile.
3. In the repository root, run:

   ```sh
   python3 Scripts/configure-critical-alerts.py enable
   ```

   This creates ignored local entitlement/config files, preserving all existing
   entitlements. The additional entitlement applies to the main app only, not to
   its watch app, widgets, or frameworks. The normal Xcode/GitHub build can then
   be used, provided these local files are present in the build checkout. For a
   GitHub build, run this command in the workflow **after checkout and before
   signing/building**; it must run in the LoopFollow repository directory. Do not commit
   generated signing overrides or assume a local override is uploaded to GitHub.
4. Rebuild/install, open Alarms → Settings → Urgent Low Glucose, and tap Enable
   Alert Permissions. Accept iOS's Critical Alerts permission. Existing users
   also need this step; prior ordinary-notification permission is insufficient.
5. Check that the status says Enabled. Use Play Test Alert (Loud), then verify
   actual notification delivery on a physical iPhone with Silent Mode and Sleep
   Focus enabled and the phone locked. Test notifications do not inject glucose
   or change insulin settings.

If critical permission is disabled, delivery falls back to a standard
notification. The status screen reports that limitation. Apple approval and an
enabled iPhone permission are both required for bypassing Silent Mode/Focus.

To return to standard signing:

```sh
python3 Scripts/configure-critical-alerts.py disable
```

## Apple entitlement request — 24 November 2026

Submitted through Apple's Critical Alert Notifications Entitlement Request form
while signed in as the Account Holder for Overtex Core Solutions SRL.

| Field | Submitted value |
| --- | --- |
| Developer team | `WVNWL3N9G8` |
| Main app Bundle ID | `com.WVNWL3N9G8.LoopFollow` |
| Request ID | `DF458GPQ9R` |
| App type | Healthcare |
| Frequency selection | Rarely; event-driven lows, with repeats at most every five minutes during a continuing low |
| Status | Assigned by Apple; capability enabled on 5 December 2026 |
| Related Loop request | `39545YAAVH` for `com.WVNWL3N9G8.loopkit.Loop` |

The application describes our independently signed open-source follower build,
the strictly below-60 trigger, freshness and duplicate checks, repeat limit,
recovery, user permissions, mute/snooze/disable controls, and standard-notification
fallback. It discloses that the app needs to be running and receiving shared CGM
data and does not claim to represent the upstream maintainers. The first submit
attempt returned Apple's HTTP 503 service error; retrying the preserved form
produced the confirmation and request ID above.

On 5 December 2026, Apple's Capability Requests page showed **Assigned** for
request `DF458GPQ9R`. Critical Alerts was enabled and saved on
`com.WVNWL3N9G8.LoopFollow`. The existing App Store profile was regenerated using
its existing distribution certificate. The downloaded profile and Xcode's refreshed
development profile both contain
`com.apple.developer.usernotifications.critical-alerts = true`. Local Critical
Alerts signing is now enabled for this original checkout.

## Verification

`bash Scripts/test-critical-alerts.sh` compiles the actual notifier and policy
against macOS UserNotifications and tests them with a fake notification center,
clock, and in-memory persistence. It runs both standard and critical build flags.
No real notifications are sent and no glucose or user preferences are changed.

These tests cover threshold/freshness boundaries, invalid values, duplicate and
out-of-order readings, recovery/rearming, persistence, repeat limits, failed
delivery/retry, revoked permission, mute behavior, asynchronous callback races,
and isolated test notifications. They do not prove iPhone background execution,
CGM delivery, audible playback, or successful production signing.

LoopFollow must still be running/receiving shared CGM data to detect new lows. A terminated
app, disconnected sensor, or unavailable sharing service cannot generate a new sensor-triggered alert. Test on
a physical iPhone before relying on it.

## Verification in the original project — 24 November 2026

The changes from prepared commit `e0ba721` have been applied to
`/Users/raresn/Development/loop-dexcom/LoopFollow`. All 13 transferred files
matched the prepared commit before this verification note was updated. The
changes are uncommitted; the original Git revision and existing work were
preserved. The prepared checkout remains unchanged.

- All 24 behavioral tests passed in each of the standard and
  `CRITICAL_ALERTS_ENABLED` configurations (48 test executions in this project).
- The actual policy and notifier typechecked against the installed iPhoneOS SDK
  for arm64/iOS 18.0, this app target's minimum version, in both configurations.
- Every added or modified Swift file passed syntax parsing, the Xcode project
  passed property-list validation, and `git diff --check` passed.
- The signing tool passed isolated enable/disable and repeated-enable checks.
  It preserved every original entitlement and refused to overwrite unrelated
  configuration or entitlement files. At that time, no signing overrides were enabled in the
  original project; Apple approval and production signing were unverified. See
  the 5 December update below.
- Full workspace builds were attempted but Xcode rejected the workspace with
  `is not a workspace file` while system services were restricted. A direct
  project build progressed to dependency resolution, then failed because the
  Swift package cache was not writable and `github.com` could not be resolved
  to download Socket.IO/Starscream. Neither attempt reached app compilation.
- The settings view's direct iOS typecheck was blocked by
  `sandbox-exec: sandbox_apply: Operation not permitted` when Xcode launched the
  SwiftUI macro plugin. Its UI typecheck is still unverified.

To continue the complete unsigned build from a local terminal with Xcode services
and package downloads available:

```sh
cd /Users/raresn/Development/loop-dexcom/LoopFollow
xcodebuild -workspace LoopFollow.xcworkspace -scheme LoopFollow \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/loopfollow-critical-alerts-build \
  CODE_SIGNING_ALLOWED=NO build
```

An unsigned build does not validate provisioning or audible delivery. No signed
build was installed and no physical-iPhone audible test was performed. Follow
the signing and permission steps above before verifying Silent Mode/Focus bypass.

## Approval and signed build verification — 5 December 2026

- Enabled the approved Critical Alerts capability for team `WVNWL3N9G8` and the
  main app Bundle ID. Regenerated the existing App Store profile
  `match AppStore com.WVNWL3N9G8.LoopFollow 1788199095` (profile ID
  `HSLL3RR7QW`, UUID `81960c65-f3ab-410a-840c-243b61894c75`, expires
  31 August 2027). No certificate was created or revoked.
- Ran `python3 Scripts/configure-critical-alerts.py enable`. The generated,
  ignored files preserve the original entitlements and set
  `CRITICAL_ALERTS_ENABLED`. The ignored `LoopFollowConfigOverride.xcconfig`
  selects the approved team. These local files are not uploaded to GitHub.
- Xcode 27.2 fetched Socket.IO and Starscream and successfully built the
  **LoopFollow** scheme in `LoopFollow.xcworkspace` for Any iOS Device (arm64),
  Debug configuration. The build log confirms the critical build flag and the
  actual policy, notifier, and settings view sources were compiled.
- Xcode automatically refreshed the development profile (UUID
  `bef54c97-3325-4201-89a4-87a3db3ddba4`, expires 5 December 2027). The resulting
  `Loop Follow.app` has the expected Bundle ID/team and the Critical Alerts
  entitlement in both its code signature and embedded profile.
  `codesign --verify --deep --strict` passed.
- Reran all 24 behavioral tests in each build configuration: 48 executions,
  zero failures.

The signed app is in Xcode's DerivedData under
`LoopFollow-dsulbamrodvuptatfuvpnyknljte/Build/Products/Debug-iphoneos/Loop Follow.app`.
No app has been installed by this verification, and the physical-iPhone permission
and audible Silent Mode/Focus test remain outstanding.

## TestFlight release source — 5 December 2026

The TestFlight checkout is based on `raresnv/LoopFollow` commit `161cdfd`,
the LoopFollow 8.0.0 baseline already deployed in TestFlight (build 7). The alert
changes were ported onto that baseline, preserving environment-aware APNs
credentials, watch support, and the newer alarm notification body/title behavior.
The original local checkout remains unchanged by this port. The build workflow
enables Critical Alerts after checkout and refreshes the existing Match profiles
before signing. Manual release builds do not run upstream synchronization.
