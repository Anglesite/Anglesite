import Foundation

/// The words of the resume question (#2213, design doc §4). The version is named by its weekday
/// within the last week ("Tuesday's version"), and by its date before that, so an older pause
/// never points at the wrong Tuesday.
enum ResumeQuestionCopy {
    /// The command the owner chose, so the alert is recognizably its answer.
    static func title(publishesSite: Bool) -> String {
        publishesSite ? String(localized: "Publish Site") : String(localized: "Resume Publishing")
    }

    static func keepTitle(_ date: Date, now: Date = .now) -> String {
        if let weekday = recentWeekday(date, now: now) {
            return String(localized: "Keep \(weekday)'s Version and Edit From There")
        }
        let day = date.formatted(.dateTime.month(.wide).day())
        return String(localized: "Keep the Version from \(day) and Edit From There")
    }

    static func message(_ question: SiteWindowModel.ResumeQuestion, now: Date = .now) -> String {
        let when = recentWeekday(question.liveVersionDate, now: now)
            ?? question.liveVersionDate.formatted(.dateTime.month(.wide).day())
        let showing = question.newerWorkConfirmed
            ? String(localized: "Your site is showing the version from \(when). You have newer changes that aren't on it.")
            : String(localized: "Your site is showing the version from \(when). You may have newer changes that aren't on it.")
        guard question.restoring != nil else { return showing }
        let keep = String(localized: "Publishing your newer changes replaces that version. Keeping it puts your pages back to how they were then; your newer changes stay in your site's history.")
        return showing + "\n\n" + keep
    }

    private static func recentWeekday(_ date: Date, now: Date) -> String? {
        guard now.timeIntervalSince(date) < 6 * 24 * 60 * 60 else { return nil }
        return date.formatted(.dateTime.weekday(.wide))
    }
}
