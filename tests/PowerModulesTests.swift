import Foundation

@main
enum PowerModulesTests {
    static func main() {
        let profile = PowerProfiles("""
        Battery Power:
         lowpowermode         1
         Sleep On Power Button 1
         womp                 0
        AC Power:
         lowpowermode         0
         womp                 1
        """)
        precondition(profile.battery == ["lowpowermode": 1, "womp": 0])
        precondition(profile.ac == ["lowpowermode": 0, "womp": 1])
        precondition(PowerModules.authorizationRule(for: "alice, ALL") == nil)
        precondition(PowerModules.authorizationRule(for: "alice")?.contains("/usr/bin/pmset ^schedule wake ") == true)

        let january = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 3, minute: 4, second: 5))!
        precondition(PowerModules.formatWake(january) == "01/02/27 03:04:05")
        print("Power profile, scoped authorization, and wake format checks passed")
    }
}
