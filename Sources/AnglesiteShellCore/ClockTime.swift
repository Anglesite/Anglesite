import Foundation

/// The time of a day as a clock shows it. On a day when the clocks change, it isn't the time since midnight.
public enum ClockTime {
    /// The hours and minutes of a moment, in seconds.
    public static func seconds(of date: Date, calendar: Calendar = .current) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double((parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60)
    }

    /// The moment when a clock shows this time on the day of `date`. An hour that the day doesn't have gives the next one.
    public static func date(on date: Date, seconds: Double, calendar: Calendar = .current) -> Date {
        let minutes = Int(seconds / 60)
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: date) ?? calendar.startOfDay(for: date)
    }
}
