import Foundation

final class Driver: UrgentLowPlaybackDriver {
    var isPlaying = false
    var starts = 0
    var stops = 0
    var fails = false
    var staysStopped = false
    func play() throws {
        starts += 1
        if fails { throw NSError(domain: "SessionUnavailable", code: 1) }
        isPlaying = !staysStopped
    }
    func stop() { stops += 1; isPlaying = false }
}

final class Clock {
    final class Job {
        let delay: TimeInterval
        let action: () -> Void
        var cancelled = false
        init(_ delay: TimeInterval, _ action: @escaping () -> Void) {
            self.delay = delay; self.action = action
        }
    }
    var jobs: [Job] = []
    func schedule(_ delay: TimeInterval, _ action: @escaping () -> Void) -> () -> Void {
        let job = Job(delay, action)
        jobs.append(job)
        return { job.cancelled = true }
    }
    func tick() {
        guard let job = jobs.first(where: { !$0.cancelled }) else { return }
        job.cancelled = true
        job.action()
    }
    var pending: Int { jobs.filter { !$0.cancelled }.count }
}

var count = 0
var failures = 0
func check(_ value: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !value() { failures += 1; print("FAIL \(line): \(message)") }
}
func test(_ name: String, _ body: () -> Void) {
    count += 1
    let before = failures
    body()
    print("\(before == failures ? "PASS" : "FAIL") \(name)")
}

func fixture() -> (Driver, Clock, UrgentLowGlucosePlaybackRecovery) {
    let driver = Driver(); let clock = Clock()
    let controller = UrgentLowGlucosePlaybackRecovery(driver: driver, schedule: clock.schedule)
    return (driver, clock, controller)
}

test("recovers after session deactivation without any interruption notification") {
    let (driver, clock, controller) = fixture()
    check(controller.start() == nil && driver.isPlaying, "initial playback")
    // Models shared AVAudioSession deactivation by another in-app audio owner.
    driver.isPlaying = false
    clock.tick()
    check(controller.isRequested && driver.isPlaying && driver.starts == 2, "restore actual audio while alarm stays latched")
}
test("healthy continuous audio never times out or restarts its sound file") {
    let (driver, clock, controller) = fixture()
    controller.start()
    for _ in 0..<1200 { clock.tick() }
    check(driver.starts == 1 && driver.isPlaying && controller.isRequested, "continuous playback survives twenty minutes")
    check(clock.pending == 1, "only one health check remains queued")
}
test("interruption recovery does not require an ended notification") {
    let (driver, clock, controller) = fixture()
    controller.start(); driver.stop(); driver.fails = true
    controller.audioSessionChanged(); clock.tick()
    check(!driver.isPlaying && controller.isRequested, "OS activation denial retains request")
    driver.fails = false; clock.tick()
    check(driver.isPlaying && driver.starts == 3, "retry resumes when the session is available")
}
test("Stop cancels restart even if an old timer callback is delivered") {
    let (driver, clock, controller) = fixture()
    controller.start()
    let queued = clock.jobs.last!
    controller.stop(); queued.action()
    check(!controller.isRequested && !driver.isPlaying && driver.starts == 1, "Stop wins against an already queued timer")
    check(clock.pending == 0, "Stop removes periodic checks")
}
test("old callbacks cannot restart or duplicate a subsequent alarm") {
    let (driver, clock, controller) = fixture()
    controller.start(); let old = clock.jobs.last!
    controller.stop(); controller.start()
    driver.isPlaying = false; old.action()
    check(driver.starts == 2 && !driver.isPlaying, "old generation discarded")
    clock.tick()
    check(driver.starts == 3 && driver.isPlaying && clock.pending == 1, "current generation still recovers")
}
test("repeated start requests are idempotent while sounding") {
    let (driver, clock, controller) = fixture()
    for _ in 0..<20 { controller.start() }
    check(driver.starts == 1 && clock.pending == 1, "no extra player or duplicate timer")
}
test("call policy pauses and resumes the same alarm request") {
    let driver = Driver(); let clock = Clock(); var permitted = true
    let controller = UrgentLowGlucosePlaybackRecovery(driver: driver, schedule: clock.schedule, canPlay: { permitted })
    controller.start(); permitted = false; clock.tick()
    check(!driver.isPlaying && controller.isRequested, "policy pauses audio without acknowledging")
    permitted = true; clock.tick()
    check(driver.isPlaying && driver.starts == 2, "policy allows restart after the call")
}
test("failed activation uses capped retries and remains manually stoppable") {
    let (driver, clock, controller) = fixture(); driver.fails = true
    check(controller.start() != nil, "start failure surfaced")
    for _ in 0..<20 { clock.tick() }
    check(clock.pending == 1 && clock.jobs.last!.delay <= 8, "bounded retry rate, single queued attempt")
    controller.stop(); let attempts = driver.starts
    clock.jobs.forEach { $0.action() }
    check(driver.starts == attempts && !controller.isRequested, "no retry survives Stop")
}
test("player refusing to play is not reported as healthy") {
    let (driver, clock, controller) = fixture(); driver.staysStopped = true
    check(controller.start() != nil && clock.pending == 1, "actual isPlaying is checked")
    driver.staysStopped = false; clock.tick()
    check(driver.isPlaying, "later attempt recovers")
}
test("UI receives failure and recovery without another glucose reading") {
    let (driver, clock, controller) = fixture(); var issues: [String?] = []
    controller.onIssue = { issues.append($0) }
    controller.start(); driver.isPlaying = false; driver.fails = true; clock.tick()
    check(issues.last! != nil, "playback loss reported")
    driver.fails = false; clock.tick()
    check(issues.last! == nil && driver.isPlaying, "recovery clears error")
}
test("idle session notifications never create an alarm") {
    let (driver, clock, controller) = fixture()
    controller.audioSessionChanged()
    check(driver.starts == 0 && clock.pending == 0, "no unsolicited playback")
}

final class Volume: UrgentLowSystemVolume {
    var outputVolume: Float = 0
    var requests: [Float] = []
    var acceptsChanges = true
    func requestVolume(_ value: Float) {
        requests.append(value)
        if acceptsChanges { outputVolume = value }
    }
}

test("urgent alarm requests maximum from a zero media volume") {
    let volume = Volume(); let clock = Clock()
    let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
    override.start()
    check(volume.requests.last == 1 && volume.outputVolume == 1, "maximum requested instead of silent loop")
}
test("Stop restores the volume that preceded the alarm") {
    for original: Float in [0, 0.35, 0.8, 1] {
        let volume = Volume(); volume.outputVolume = original; let clock = Clock()
        let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
        override.start()
        check(volume.outputVolume == 1, "alarm first reaches maximum")
        override.stop()
        check(volume.outputVolume == original && !override.isActive, "restored original volume \(original)")
    }
}
test("recovery requests never overwrite the original volume snapshot") {
    let volume = Volume(); volume.outputVolume = 0.25; let clock = Clock()
    let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
    override.start(); override.reapply(); override.start()
    check(volume.outputVolume == 1, "reapplied alarm volume remains maximum")
    override.stop()
    check(volume.outputVolume == 0.25, "recovery cannot save the overridden 100 percent as original")
}
test("Stop prevents queued volume checks from setting maximum again") {
    let volume = Volume(); volume.acceptsChanges = false; let clock = Clock()
    let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
    override.start(); guard let pending = clock.jobs.last else { check(false, "volume verification must be scheduled"); return }
    override.stop(); let requestsAfterStop = volume.requests.count
    pending.action()
    check(volume.requests.count == requestsAfterStop && volume.requests.last == 0, "Stop wins against a pending volume retry")
}
test("verification uses actual output volume and reports a refused request") {
    let volume = Volume(); volume.acceptsChanges = false; let clock = Clock()
    let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
    var verified = false; var issue: String?
    override.onVerified = { _ in verified = true }; override.onIssue = { issue = $0 }
    override.start()
    for _ in 0..<4 { clock.tick() }
    check(!verified && issue != nil, "a requested value is not proof of actual volume")
    check(volume.requests.count == 3 && clock.pending == 0, "bounded volume requests")
}
test("a delayed system volume change is confirmed after it is applied") {
    let volume = Volume(); volume.acceptsChanges = false; let clock = Clock()
    let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
    var actual: Float?
    override.onVerified = { actual = $0 }
    override.start(); volume.outputVolume = 1; clock.tick()
    check(actual == 1 && clock.pending == 0, "verify the system's observed maximum")
}
test("taking over an ordinary alarm restores its pre-override volume") {
    let volume = Volume(); volume.outputVolume = 0.5; let clock = Clock()
    let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
    override.start(previousVolume: 0.1); override.stop()
    check(volume.outputVolume == 0.1, "transfer original volume from the ordinary alarm")
}
test("old volume callbacks cannot affect a new alarm episode") {
    let volume = Volume(); let clock = Clock()
    let override = UrgentLowGlucoseVolumeOverride(volume: volume, schedule: clock.schedule)
    override.start(); guard let old = clock.jobs.last else { check(false, "volume verification must be scheduled"); return }; override.stop()
    volume.outputVolume = 0.4; override.start(); let requestCount = volume.requests.count
    old.action()
    check(volume.requests.count == requestCount, "old callback discarded")
    override.stop()
    check(volume.outputVolume == 0.4, "new alarm restores its own original volume")
}

print("\(count) playback tests, \(failures) failures")
exit(failures == 0 ? 0 : 1)
