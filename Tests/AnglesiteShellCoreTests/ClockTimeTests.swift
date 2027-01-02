import Foundation
import Testing
@testable import AnglesiteShellCore

@Suite("The time of a day")
struct ClockTimeTests {
    @Test("a day when the clocks change keeps the hour that the owner chose", arguments: [(3, 14), (11, 7), (6, 1)])
    func clockChange(month: Int, day: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let noon = try #require(calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: 12)))
        for hour in [0, 1, 14, 23] {
            let chosen = Double(hour * 3600 + 30 * 60)
            let moment = ClockTime.date(on: noon, seconds: chosen, calendar: calendar)
            #expect(calendar.dateComponents([.day, .hour, .minute], from: moment) == DateComponents(day: day, hour: hour, minute: 30))
            #expect(ClockTime.seconds(of: moment, calendar: calendar) == chosen)
        }
    }
}
