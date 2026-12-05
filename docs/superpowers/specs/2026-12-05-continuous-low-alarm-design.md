# Continuous urgent-low alarm

Approved in chat on 5 December 2026 for Loop and LoopFollow.

A fresh sensor reading strictly below 60 mg/dL starts a looping app-owned sound,
alongside the existing Critical Alert notification. The alarm is latched: a
recovery reading does not stop it. An explicit Stop action in the app or the
notification stops playback and prevents rearming for five minutes. Rearming
requires another fresh, newer low reading; elapsed time alone cannot trigger it.
Recovery must not shorten the five-minute acknowledgement pause.

Persist the active episode and acknowledgement pause. Restore an unacknowledged
episode only after app settings are available. Scope notification Stop actions
to their episode, so an old action cannot stop a later alarm. Preserve ordinary
notifications, glucose storage, dosing, APNs, watch behavior and existing work.

Mute silences playback, including an already active alarm; unmuting can resume
an unacknowledged episode. Snooze All and disabling the feature cancel it. A
separate looping test has its own Stop action and never changes glucose history.

Use AVAudioPlayer with indefinite looping and the existing audio background mode.
Resume after an ended interruption, foregrounding or media-service reset when
still requested. Do not stream silence or claim playback after termination.
Playback uses the current media volume and route; Critical Alert notification
sound remains a separate fallback. Verify behavior deterministically and compile
both actual apps; physical-device audio testing remains necessary.
