// Compile-only app dependency adapters for checking the production iOS backend.
// The production recovery controller has a separate executable regression suite.
struct AudioTestConfiguration { var audioDuringCalls = true }
struct AudioTestValue { var value = AudioTestConfiguration() }
final class Storage {
    static let shared = Storage()
    var alarmConfiguration = AudioTestValue()
}
enum AlarmSound { static func stop() {}
    static func stopForUrgentAlarm() -> Float { 0 }
}
func isOnPhoneCall() -> Bool { false }
final class LogManager {
    enum Category { case alarm }
    static let shared = LogManager()
    func log(category: Category, message: String, isDebug: Bool = false) {}
}
