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

final class Fixture {
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let center = FakeCenter()
    let store = MemoryStore()
    lazy var notifier = UrgentLowGlucoseNotifier(center: center, store: store, now: { self.clock })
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
    let restored = UrgentLowGlucoseNotifier(center: f.center, store: f.store, now: { f.clock })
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
test("recovery clears notification and immediately rearms") {
    let f = Fixture(); f.update(50); drain()
    f.clock += 1; f.update(60); drain()
    check(f.center.removed.contains([UrgentLowGlucoseNotifier.notificationIdentifier]), "recovery clears low")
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

print("\(count) tests, \(failures) failures; critical build: \(UrgentLowGlucoseNotifier.criticalAlertsBuildEnabled)")
exit(failures == 0 ? 0 : 1)
