import Foundation
import UserNotifications

final class MemoryStore: UrgentLowGlucoseStore {
    var isEnabled = true
    var savedState: Data?
}

enum TestError: Error { case schedulingFailed }

final class FakeCenter: UrgentLowNotificationCenter {
    var mode: UrgentLowDeliveryMode = .critical
    var requests: [UNNotificationRequest] = []
    var removed: [[String]] = []
    var holdAuthorization = false
    var authorizations: [(UrgentLowDeliveryMode) -> Void] = []
    var failAdd = false
    var holdAdd = false
    var addCompletions: [(Error?) -> Void] = []
    func deliveryMode(completion: @escaping (UrgentLowDeliveryMode) -> Void) {
        if holdAuthorization { authorizations.append(completion) } else { completion(mode) }
    }
    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) {
        if failAdd { completion(TestError.schedulingFailed) } else {
            requests.append(request)
            if holdAdd { addCompletions.append(completion) } else { completion(nil) }
        }
    }
    func remove(identifiers: [String]) { removed.append(identifiers) }
}

final class FakeSound: UrgentLowAlarmSound {
    var starts = 0
    var stops = 0
    var error: String?
    var issueHandler: ((String?) -> Void)?
    func setPlaybackIssueHandler(_ handler: @escaping (String?) -> Void) { issueHandler = handler }
    func start() -> String? { starts += 1; return error }
    func stop() { stops += 1 }
}

final class Fixture {
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let center = FakeCenter()
    let store = MemoryStore()
    let sound = FakeSound()
    lazy var notifier = UrgentLowGlucoseNotifier(center: center, store: store, sound: sound, now: { self.clock })
    func update(_ value: Double, age: TimeInterval = 0, muted: Bool = false) {
        notifier.update(milligramsPerDeciliter: value, date: clock.addingTimeInterval(-age), muted: muted)
    }
}

var failures = 0
var count = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() { failures += 1; print("FAIL line \(line): \(message)") }
}
func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
func test(_ name: String, _ body: () -> Void) {
    count += 1
    let before = failures
    body()
    print("\(failures == before ? "PASS" : "FAIL") \(name)")
}

test("strict below-60 boundary") {
    for (value, expected) in [(59.0, 1), (59.999, 1), (60.0, 0), (60.1, 0), (120.0, 0)] {
        let f = Fixture(); f.update(value); drain()
        check(f.center.requests.count == expected, "threshold \(value)")
    }
}
test("invalid, future, and stale readings") {
    for value in [Double.nan, .infinity, -.infinity, 0, -1] {
        let f = Fixture(); f.update(value); drain()
        check(f.center.requests.isEmpty, "invalid value must not alarm")
    }
    for age in [-1.0, 300.001, 600.0, 3600.0] {
        let f = Fixture(); f.update(50, age: age); drain()
        check(f.center.requests.isEmpty, "invalid age \(age)")
    }
    let f = Fixture(); f.update(50, age: 300); drain()
    check(f.center.requests.count == 1, "exactly five minutes is fresh")
}
test("duplicate reading while authorization is pending") {
    let f = Fixture(); f.center.holdAuthorization = true
    f.update(50); f.update(50)
    check(f.center.authorizations.count == 1, "only one authorization lookup")
    f.center.authorizations[0](.critical); drain()
    check(f.center.requests.count == 1, "only one notification")
}
test("duplicate suppression persists across notifier recreation") {
    let f = Fixture(); f.update(50); drain()
    f.update(50); drain()
    let restored = UrgentLowGlucoseNotifier(center: f.center, store: f.store, sound: FakeSound(), now: { f.clock })
    restored.update(milligramsPerDeciliter: 50, date: f.clock); drain()
    check(f.center.requests.count == 1, "duplicate must not repeat after restart")
}
test("repeat limit requires new reading and five elapsed minutes") {
    let f = Fixture(); f.update(50); drain()
    let firstDate = f.clock
    f.clock += 299; f.update(49); drain()
    check(f.center.requests.count == 1, "no early repeat")
    f.clock += 1; f.update(48); drain()
    check(f.center.requests.count == 2, "new low repeats at five minutes")
    f.clock += 300
    f.notifier.update(milligramsPerDeciliter: 50, date: firstDate); drain()
    check(f.center.requests.count == 2, "timer alone cannot repeat old reading")
}
test("recovery keeps an active alarm latched") {
    let f = Fixture(); f.update(50); drain()
    f.clock += 1; f.update(60); drain()
    check(f.notifier.isAlarmActive, "recovery cannot acknowledge a sounding alarm")
    check(f.sound.stops == 0, "recovery must not stop audio")
    f.clock += 1; f.update(59); drain()
    check(f.center.requests.count == 2, "new episode does not wait for old cooldown")
}
test("older low cannot override a newer recovery") {
    let f = Fixture(); f.update(80); drain()
    f.update(50, age: 1); drain()
    check(f.center.requests.isEmpty, "out-of-order low ignored")
}
test("historical recovery cannot rearm current low") {
    let f = Fixture(); f.update(50); drain()
    f.update(100, age: 1); drain()
    f.clock += 2; f.update(49); drain()
    check(f.center.requests.count == 1, "older recovery must not reset cooldown")
}
test("critical content and ordinary-permission fallback") {
    for mode in [UrgentLowDeliveryMode.critical, .standard] {
        let f = Fixture(); f.center.mode = mode; f.update(51); drain()
        guard let request = f.center.requests.first else { check(false, "missing notification"); continue }
        check(request.trigger == nil, "alert is immediate, never a delayed low")
        check(request.identifier == UrgentLowGlucoseNotifier.notificationIdentifier, "stable scoped ID")
        check(request.content.body.contains("51 mg/dL"), "explicit glucose units")
        check(request.content.interruptionLevel == (mode == .critical ? .critical : .timeSensitive), "correct interruption level")
        check(request.content.sound != nil, "audible sound supplied")
    }
}
test("fractional low is not displayed as 60") {
    let f = Fixture(); f.update(59.999); drain()
    check(f.center.requests.first?.content.body.contains("60 mg/dL at") == false, "display must remain below threshold")
}
test("app mute honors explicit silence") {
    let f = Fixture(); f.center.mode = .standard; f.update(50, muted: true); drain()
    check(f.center.requests.first?.content.sound == nil, "standard muted notification is silent")
    let critical = Fixture(); critical.update(50, muted: true); drain()
    check(critical.center.requests.first?.content.interruptionLevel == .critical, "critical priority retained")
    check(critical.center.requests.first?.content.sound != nil, "explicit zero-volume critical sound prevents OS default sound")
}
test("denied permission does not consume reading") {
    let f = Fixture(); f.center.mode = .disabled; f.update(50); drain()
    check(f.center.requests.isEmpty, "no attempt without permission")
    f.center.mode = .standard; f.update(50); drain()
    check(f.center.requests.count == 1, "same fresh reading retries after permission granted")
}
test("failed add remains retryable") {
    let f = Fixture(); f.center.failAdd = true; f.update(50); drain()
    check(f.center.requests.isEmpty, "failed delivery not recorded")
    f.center.failAdd = false; f.update(50); drain()
    check(f.center.requests.count == 1, "retry succeeds")
}
test("recovery invalidates authorization callback") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    f.clock += 1; f.update(75)
    f.center.authorizations[0](.critical); drain()
    check(f.center.requests.isEmpty, "no low after recovery")
}
test("cancel invalidates authorization callback") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    f.notifier.cancel(); f.center.authorizations[0](.critical); drain()
    check(f.center.requests.isEmpty, "snooze/cancel prevents pending low")
}
test("toggle off revokes pending callback") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    f.store.isEnabled = false; f.center.authorizations[0](.critical); drain()
    check(f.center.requests.isEmpty, "disabled feature must not post")
}
test("authorization latency cannot post a stale reading") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    f.clock += 301; f.center.authorizations[0](.critical); drain()
    check(f.center.requests.isEmpty, "stale after authorization lookup")
}
test("out-of-order callbacks post only latest reading") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    f.clock += 1; f.update(49)
    f.center.authorizations[1](.critical); f.center.authorizations[0](.critical); drain()
    check(f.center.requests.count == 1, "old callback discarded")
    check(f.center.requests.first?.content.body.contains("49 mg/dL") == true, "latest value used")
}
test("slow add completion cannot bypass repeat limit") {
    let f = Fixture(); f.center.holdAdd = true
    f.update(50); drain()
    f.clock += 1; f.update(49); drain()
    check(f.center.requests.count == 1, "second low waits for add completion")
    f.center.addCompletions[0](nil); drain()
    check(f.center.requests.count == 1, "deferred low respects first notification cooldown")
}
test("recovery during add prevents obsolete state persistence") {
    let f = Fixture(); f.center.holdAdd = true
    f.update(50); drain()
    f.clock += 1; f.update(80); drain()
    f.center.addCompletions[0](nil); drain()
    f.center.holdAdd = false
    f.clock += 1; f.update(49); drain()
    check(f.center.requests.count == 2, "recovery rearmed despite obsolete add completion")
}
test("clock adjustment does not suppress new fresh low") {
    let f = Fixture(); f.update(50); drain()
    f.clock -= 3600; f.update(49); drain()
    check(f.center.requests.count == 2, "fresh sensor reading after backward clock adjustment")
}
test("test alert is isolated from glucose state") {
    let f = Fixture(); var completed = false
    f.notifier.sendTestAlert { error in check(error == nil, "test scheduled"); completed = true }
    drain()
    check(completed, "test completion returned")
    check(f.center.requests.first?.identifier == UrgentLowGlucoseNotifier.testIdentifier, "distinct test ID")
    check(f.store.savedState == nil, "test doesn't change low history")
    f.update(50); drain()
    check(f.center.requests.count == 2, "test does not suppress real low")
}
test("test alert reports permission failure") {
    let f = Fixture(); f.center.mode = .disabled; var error: String?
    f.notifier.sendTestAlert { error = $0 }; drain()
    check(error != nil && f.center.requests.isEmpty, "permission error surfaced")
}
test("build flag controls permission request") {
    check(UrgentLowGlucoseNotifier.authorizationOptions.contains(.criticalAlert)
          == UrgentLowGlucoseNotifier.criticalAlertsBuildEnabled, "critical permission only in approved build")
}


test("sound starts without waiting for notification authorization") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    check(f.notifier.isAlarmActive && f.sound.starts == 1, "fresh low starts continuous sound")
    f.clock += 1200
    check(f.notifier.isAlarmActive && f.sound.stops == 0, "no automatic timeout")
}
test("Stop starts a five minute pause and requires a new reading") {
    let f = Fixture(); f.update(50); drain()
    f.clock += 240; f.notifier.acknowledge()
    check(!f.notifier.isAlarmActive && f.sound.stops > 0, "Stop silences playback")
    f.clock += 299; f.update(49); drain()
    check(!f.notifier.isAlarmActive, "five minutes measured from Stop, not first alarm")
    let consumed = f.clock
    f.clock += 1
    f.notifier.update(milligramsPerDeciliter: 49, date: consumed); drain()
    check(!f.notifier.isAlarmActive, "a consumed reading cannot restart after timeout")
    f.update(48); drain()
    check(f.notifier.isAlarmActive, "new low at five minutes restarts")
}
test("recovery never shortens acknowledgement pause") {
    let f = Fixture(); f.update(50); drain(); f.notifier.acknowledge()
    f.clock += 1; f.update(85); drain()
    f.clock += 1; f.update(49); drain()
    check(!f.notifier.isAlarmActive, "recovery and another dip still respect Stop")
    f.clock += 298; f.update(48); drain()
    check(f.notifier.isAlarmActive, "fresh low can restart after pause")
}
test("acknowledgement survives notifier recreation") {
    let f = Fixture(); f.update(50); drain(); f.notifier.acknowledge()
    let restored = UrgentLowGlucoseNotifier(center: f.center, store: f.store, sound: FakeSound(), now: { f.clock })
    f.clock += 60; restored.update(milligramsPerDeciliter: 49, date: f.clock); drain()
    check(!restored.isAlarmActive, "restart cannot bypass acknowledgement pause")
}
test("active episode restores even after a recovery reading") {
    let f = Fixture(); f.update(50); drain()
    f.clock += 1; f.update(90); drain()
    let sound = FakeSound()
    let restored = UrgentLowGlucoseNotifier(center: f.center, store: f.store, sound: sound, now: { f.clock })
    restored.restorePlayback(muted: false)
    check(restored.isAlarmActive && sound.starts == 1, "unacknowledged alarm resumes")
}
test("mute pauses active sound and cancel removes resume intent") {
    let f = Fixture(); f.update(50); drain()
    f.notifier.setMuted(true)
    check(f.notifier.isAlarmActive && f.sound.stops > 0, "mute silences without acknowledging")
    let starts = f.sound.starts
    f.notifier.setMuted(false)
    check(f.sound.starts == starts + 1, "unmuting resumes latched alarm")
    f.notifier.cancel(); f.notifier.restorePlayback(muted: false)
    check(!f.notifier.isAlarmActive && f.sound.starts == starts + 1, "cancel cannot resume")
}
test("notification Stop is scoped to the current episode") {
    let f = Fixture(); f.update(50); drain()
    let first = f.center.requests.last!
    check(first.content.categoryIdentifier == UrgentLowGlucoseNotifier.alarmCategoryIdentifier, "Stop category included")
    check(f.notifier.handleAction(UrgentLowGlucoseNotifier.stopActionIdentifier, request: first), "action handled")
    check(!f.notifier.isAlarmActive, "current notification stops alarm")
    f.clock += 300; f.update(49); drain()
    _ = f.notifier.handleAction(UrgentLowGlucoseNotifier.stopActionIdentifier, request: first)
    check(f.notifier.isAlarmActive, "old notification cannot stop new episode")
    let second = f.center.requests.last!
    _ = f.notifier.handleAction(UNNotificationDefaultActionIdentifier, request: second)
    check(f.notifier.isAlarmActive, "opening notification is not acknowledgement")
}
test("Stop invalidates pending notification and duplicate reading") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    f.notifier.acknowledge(); f.center.authorizations[0](.critical); drain()
    check(f.center.requests.isEmpty && !f.notifier.isAlarmActive, "no late post after Stop")
    f.clock += 300
    f.notifier.update(milligramsPerDeciliter: 50, date: f.clock.addingTimeInterval(-300)); drain()
    check(!f.notifier.isAlarmActive, "original sample cannot restart")
}
test("denied notifications do not disable local continuous sound") {
    let f = Fixture(); f.center.mode = .disabled; f.update(50); drain()
    check(f.notifier.isAlarmActive && f.sound.starts == 1, "local audio independent of notification permission")
}
test("test playback stops separately and never suppresses a real low") {
    let f = Fixture(); f.notifier.sendTestAlert { _ in }; drain()
    check(f.notifier.isTestAlarmActive && f.store.savedState == nil, "test loops independently")
    let request = f.center.requests.last!
    f.update(50); drain()
    check(f.notifier.isAlarmActive && !f.notifier.isTestAlarmActive, "real low supersedes test")
    _ = f.notifier.handleAction(UrgentLowGlucoseNotifier.stopTestActionIdentifier, request: request)
    check(f.notifier.isAlarmActive, "old test Stop cannot silence real low")
}
test("audio failure leaves alarm visible and Critical Alert available") {
    let f = Fixture(); f.sound.error = "Audio unavailable"; f.update(50); drain()
    check(f.notifier.isAlarmActive && f.notifier.playbackIssue != nil, "playback failure visible")
    check(f.center.requests.count == 1, "notification fallback retained")
}

test("Stop cancels resume intent after audio activation fails") {
    let f = Fixture(); f.sound.error = "Unavailable"; f.update(50); drain()
    f.notifier.acknowledge()
    check(f.sound.stops == 1, "backend is stopped even when start reported failure")
    f.notifier.restorePlayback(muted: false)
    check(!f.notifier.isAlarmActive && f.sound.starts == 1, "failed sound cannot restart after Stop")
}
test("legacy notification-only state migrates without starting an alarm") {
    let f = Fixture()
    var old = UrgentLowGlucosePolicy()
    old.record(.init(milligramsPerDeciliter: 50, date: f.clock), notifiedAt: f.clock)
    f.store.savedState = try! JSONEncoder().encode(old)
    let sound = FakeSound()
    let restored = UrgentLowGlucoseNotifier(center: f.center, store: f.store, sound: sound, now: { f.clock })
    restored.restorePlayback(muted: false)
    check(!restored.isAlarmActive && sound.starts == 0, "old notification is not a latched episode")
    f.clock += 300
    restored.update(milligramsPerDeciliter: 49, date: f.clock); drain()
    check(restored.isAlarmActive, "new low works after migration")
}
test("stopping a test never consumes or acknowledges real glucose") {
    let f = Fixture(); f.notifier.sendTestAlert { _ in }; drain()
    f.notifier.stopTestAlarm()
    check(!f.notifier.isTestAlarmActive && f.store.savedState == nil, "test Stop leaves history alone")
    f.update(50); drain()
    check(f.notifier.isAlarmActive, "real low still starts immediately")
}
test("cancelled test authorization cannot start later") {
    let f = Fixture(); f.center.holdAuthorization = true
    f.notifier.sendTestAlert { _ in }
    f.notifier.stopTestAlarm(); f.center.authorizations[0](.critical); drain()
    check(!f.notifier.isTestAlarmActive && f.sound.starts == 0, "late test callback discarded")
}

test("mute applies while notification authorization is pending") {
    let f = Fixture(); f.center.holdAuthorization = true; f.update(50)
    f.notifier.setMuted(true)
    f.center.authorizations[0](.standard); drain()
    check(f.center.requests.first?.content.sound == nil, "latest mute controls pending notification")
}
test("deferred low cannot undo a later mute") {
    let f = Fixture(); f.center.holdAdd = true; f.update(50); drain()
    f.clock += 1; f.update(49)
    f.notifier.setMuted(true)
    f.center.addCompletions[0](nil); drain()
    check(f.sound.starts == 1, "deferred reading cannot resume muted audio")
}

test("speech completion must preserve the audio session for an active alarm") {
    let f = Fixture(); f.update(50); drain()
    check(f.notifier.requiresAudioSession, "latched alarm owns the session")
    f.notifier.setMuted(true)
    check(!f.notifier.requiresAudioSession, "mute releases the audio requirement")
    f.notifier.setMuted(false)
    check(f.notifier.requiresAudioSession, "unmute requests audio again")
    f.notifier.acknowledge()
    check(!f.notifier.requiresAudioSession, "Stop releases the audio requirement")
}
test("continuous test also protects the shared session until Stop") {
    let f = Fixture(); f.notifier.sendTestAlert { _ in }; drain()
    check(f.notifier.requiresAudioSession, "test owns the session")
    f.notifier.stopTestAlarm()
    check(!f.notifier.requiresAudioSession, "test Stop releases the session")
}

test("playback health updates reach the UI only while the alarm needs audio") {
    let f = Fixture(); f.update(50); drain()
    f.sound.issueHandler?("Playback paused")
    check(f.notifier.playbackIssue == "Playback paused", "asynchronous playback loss is visible")
    f.sound.issueHandler?(nil)
    check(f.notifier.playbackIssue == nil, "recovery clears the error without new glucose")
    f.notifier.acknowledge(); f.sound.issueHandler?("Obsolete failure")
    check(f.notifier.playbackIssue == nil, "late audio error cannot reappear after Stop")
}

print("\(count) tests, \(failures) failures; critical build: \(UrgentLowGlucoseNotifier.criticalAlertsBuildEnabled)")
exit(failures == 0 ? 0 : 1)
