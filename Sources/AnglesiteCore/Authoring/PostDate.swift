import Foundation

/// The date of a post, read from its frontmatter as the site itself reads it (#2811).
///
/// A site's schema has `z.coerce.date()`, so the build takes any text that JavaScript's `Date` takes:
/// `Jul 08 2022` as well as `2022-07-08`. Everything here that reads a post's date uses this type.
/// Otherwise a post can be on the site with one date, and be sent out, or left out, on another one.
enum PostDate: Equatable, Sendable {
    /// The post has no date.
    case missing
    /// The post has a date that this can't read. It can be a future one, so don't send the post out.
    case unreadable
    /// The post's date.
    case known(Date)

    /// Reads the first of `keys` that has a value.
    ///
    /// - Parameters:
    ///   - frontmatter: The post's fields.
    ///   - keys: The fields that can hold the date, in order.
    init(in frontmatter: [String: FrontmatterValue], keys: [String]) {
        for key in keys {
            switch frontmatter[key] {
            case nil, .string(""), .string("null"), .string("~"):
                continue
            case .string(let text):
                self = Self.date(from: text).map(PostDate.known) ?? .unreadable
            default:
                self = .unreadable
            }
            return
        }
        self = .missing
    }

    /// The date, or `nil` when it is missing or unreadable.
    var date: Date? {
        if case .known(let date) = self { return date }
        return nil
    }

    /// Reads a date as the site's build does.
    ///
    /// It reads year-first dates (`2022-07-08`, with `-`, `/` or `.`), dates with an English month name
    /// (`Jul 08 2022`, `Fri, 08 Jul 2022`), and `07/08/2022`, in which the month is first. Each can have
    /// a time after it. Without a time zone the date is in UTC, because the build runs in UTC.
    ///
    /// - Parameter text: The value from the frontmatter.
    /// - Returns: The date, or `nil` for any other form.
    static func date(from text: String) -> Date? {
        var text = text[...]
        // `Frontmatter` leaves a comment after the value, and then the value's quotes too.
        if let comment = text.firstRange(of: " #") {
            text = Frontmatter.unquote(text[..<comment.lowerBound].trimmingCharacters(in: .whitespaces))[...]
        }
        text = text.trimmingCharacters(in: .whitespaces)[...]
        // `(Pacific Daylight Time)`, which JavaScript writes after a time.
        if text.hasSuffix(")"), let note = text.firstIndex(of: "(") {
            text = text[..<note].trimmingCharacters(in: .whitespaces)[...]
        }
        guard let (day, time) = day(in: text), let seconds = seconds(in: time),
              (1...12).contains(day.month), (1...31).contains(day.day) else { return nil }
        // Like JavaScript, this makes February 30 a day in March.
        return utc.date(from: DateComponents(year: day.year, month: day.month, day: day.day))?
            .addingTimeInterval(seconds)
    }

    // MARK: - Helpers

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// The hours from UTC of the zone names that JavaScript reads.
    private static let zones: [String: Int] = [
        "z": 0, "ut": 0, "utc": 0, "gmt": 0,
        "est": -5, "edt": -4, "cst": -6, "cdt": -5, "mst": -7, "mdt": -6, "pst": -8, "pdt": -7,
    ]

    /// The day at the start of `text`, and the text after it.
    private static func day(in text: Substring) -> (day: (year: Int, month: Int, day: Int), rest: Substring)? {
        if let match = text.prefixMatch(of: #/([1-9][0-9]{3})([-/.])([0-9]{1,2})\2([0-9]{1,2})(?![0-9])/#),
           let year = Int(match.1), let month = Int(match.3), let day = Int(match.4) {
            return ((year, month, day), text[match.range.upperBound...])
        }
        if let match = text.prefixMatch(of: #/([0-9]{1,2})([-/.])([0-9]{1,2})\2([1-9][0-9]{3})(?![0-9])/#),
           let month = Int(match.1), let day = Int(match.3), let year = Int(match.4) {
            return ((year, month, day), text[match.range.upperBound...])
        }
        let weekday = #/(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*(?:,\s*|\s+)/#.ignoresCase()
        let text = text.trimmingPrefix(weekday)
        if let match = text.prefixMatch(of: #/([A-Za-z]{3,9})\.?[ -]+([0-9]{1,2})(?:,\s*|[ -]+)([1-9][0-9]{3})(?![0-9])/#),
           let month = month(match.1), let day = Int(match.2), let year = Int(match.3) {
            return ((year, month, day), text[match.range.upperBound...])
        }
        if let match = text.prefixMatch(of: #/([0-9]{1,2})[ -]+([A-Za-z]{3,9})(?:[.,]+\s*|[ -]+)([1-9][0-9]{3})(?![0-9])/#),
           let day = Int(match.1), let month = month(match.2), let year = Int(match.3) {
            return ((year, month, day), text[match.range.upperBound...])
        }
        return nil
    }

    /// The number of a month from its name. As in JavaScript, only the first three letters count.
    private static func month(_ name: Substring) -> Int? {
        months.firstIndex(of: name.prefix(3).lowercased()).map { $0 + 1 }
    }

    /// The seconds from the start of the day to the time in `text`, in UTC. No text is midnight.
    private static func seconds(in text: Substring) -> TimeInterval? {
        guard !text.isEmpty else { return 0 }
        let pattern = #/(?:t|,?\s+)([0-9]{1,2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]+))?)?(?:\s*(am|pm))?(?:\s*([a-z+-].*))?/#
        guard let match = text.wholeMatch(of: pattern.ignoresCase()),
              var hour = Int(match.1), let minute = Int(match.2), let second = Int(match.3 ?? "0"),
              let offset = offset(ofZone: match.6 ?? "z"), minute < 60, second < 60 else { return nil }
        if let half = match.5?.lowercased() {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (half == "pm" ? 12 : 0)
        }
        guard hour < 24 || (hour == 24 && minute == 0 && second == 0) else { return nil }
        // JavaScript keeps three digits of a fraction.
        let milliseconds = Int((match.4 ?? "").prefix(3).padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
        return TimeInterval(hour * 3600 + minute * 60 + second - offset) + TimeInterval(milliseconds) / 1000
    }

    /// The seconds between UTC and a zone such as `Z`, `EST`, `+02:00` or `GMT-0700`.
    private static func offset(ofZone zone: Substring) -> Int? {
        if let hours = zones[zone.lowercased()] { return hours * 3600 }
        let pattern = #/(?:gmt|utc)?([+-])([0-9]{1,2}):?([0-9]{2})?/#
        guard let match = zone.wholeMatch(of: pattern.ignoresCase()),
              let hours = Int(match.2), let minutes = Int(match.3 ?? "0"), minutes < 60 else { return nil }
        return (match.1 == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
    }
}
