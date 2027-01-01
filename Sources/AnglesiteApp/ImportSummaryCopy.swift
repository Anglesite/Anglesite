import Foundation
import AnglesiteCore

/// The alert after File ▸ Import Website… (#2292). Before, the alert always said
/// "Import complete", even when some parts failed to write: `ImportReport.writeProblems` was never
/// shown. Now a failed write changes the title and adds what each kind of problem means for the
/// new site, what is safe and the next step. Each problem's message (which can hold paths and raw
/// error text) goes only under Show Details.
///
/// The sentences are built here, localized, from `ImportSummaryModel.notSaved`'s counts — not
/// from English in Core (#2475 review). The next step never asks the owner to edit an app-owned
/// file (`redirects.json`, `.site-config`): an import always makes a new site, so importing again
/// is always safe and leaves this one as it is.
///
/// Items that had a password on the old site are named, so that the owner knows which ones visitors
/// can't open. They aren't problems, and the import is still complete.
enum ImportSummaryCopy {
    struct Alert: Equatable {
        let title: String
        let text: String
        /// One problem per line, for Show Details, and each list of names that is too long for the
        /// text; `nil` when there are none.
        let detail: String?
    }

    static func alert(for report: ImportReport) -> Alert {
        let summary = ImportSummaryModel(report: report)
        var lines: [String] = []
        // No count line at all, rather than an empty first line, when nothing was counted.
        let counts = summary.countLines.joined(separator: ", ")
        if !counts.isEmpty { lines.append(counts) }
        if let attentionLine = summary.attentionLine { lines.append(attentionLine) }
        if let skippedLine = summary.skippedLine { lines.append(skippedLine) }
        if let smaller = report.picturesMadeSmaller {
            lines.append(inflected(AttributedString(localized: "Made smaller for the web: ^[\(smaller) image](inflect: true).")))
        }
        if let leftOut = report.menuLinksLeftOut, !leftOut.isEmpty {
            let links = leftOut.map(DisplayString.safe).formatted(.list(type: .and))
            lines.append(String(localized: "Your menu doesn't have these links, because the new site doesn't have their pages: \(links)."))
        }

        var details = [summary.problemDetail].compactMap { $0 }
        for (titles, sentence) in [
            (report.passwordDrafts, draftsSentence), (report.passwordItemsLeftOut, leftOutSentence),
            (report.switchedOffPagesLeftOut, switchedOffSentence),
        ] {
            guard let titles, !titles.isEmpty else { continue }
            lines.append(sentence(names(titles, limit: nameLimit)))
            if titles.count > nameLimit { details.append(sentence(names(titles, limit: titles.count))) }
        }
        if report.switchedOffPagesUnknown == true {
            lines.append(String(localized: "Anglesite couldn't find out which pages are switched off on your old site. If you have such pages, they are in the new site now, so look for them before you publish."))
        }
        let detail = details.isEmpty ? nil : details.joined(separator: "\n")

        let notSaved = summary.notSaved
        guard !notSaved.isEmpty else {
            return Alert(title: String(localized: "Import complete"),
                         text: lines.joined(separator: "\n"), detail: detail)
        }
        lines.append(OwnerPhrasing.compose(
            happened: happened(notSaved),
            safe: String(localized: "Everything else is in your new site."),
            next: String(localized: "To try again, import the same export again. That makes another new site, so this one stays as it is. Show Details lists what went wrong.")))
        return Alert(title: String(localized: "Import finished with problems"),
                     text: lines.joined(separator: "\n"), detail: detail)
    }

    /// How many names the alert's text has at most, so that its buttons stay on the screen.
    static let nameLimit = 10

    private static func names(_ titles: [String], limit: Int) -> String {
        var names = titles.prefix(limit).map(DisplayString.safe)
        if titles.count > limit { names.append(String(localized: "\(titles.count - limit) more")) }
        return names.formatted(.list(type: .and))
    }

    private static func draftsSentence(_ names: String) -> String {
        String(localized: "These posts had a password on your old site. They are drafts now, so visitors can't open them: \(names). Their pictures stay on your old site, because anyone can open a picture that is in your new one. Copy them before your old site closes.")
    }

    private static func leftOutSentence(_ names: String) -> String {
        String(localized: "These had a password on your old site and aren't in the new one: \(names). You can copy what you need from your old site, but everyone can open a page that you add here.")
    }

    private static func switchedOffSentence(_ names: String) -> String {
        String(localized: "You left these on your old site: \(names).")
    }

    /// One sentence per kind of problem, each saying what it means for the new site.
    static func happened(_ notSaved: ImportSummaryModel.NotSaved) -> String {
        var sentences: [String] = []
        if notSaved.posts > 0 {
            sentences.append(inflected(AttributedString(localized: "^[\(notSaved.posts) post](inflect: true) couldn't be saved.")))
        }
        if notSaved.images > 0 {
            sentences.append(inflected(AttributedString(localized: "^[\(notSaved.images) image](inflect: true) couldn't be copied, so some posts still show images from your old site.")))
        }
        if notSaved.files > 0 {
            sentences.append(inflected(AttributedString(localized: "^[\(notSaved.files) file](inflect: true) couldn't be copied, so the links still open your old site.")))
        }
        if notSaved.redirects {
            sentences.append(String(localized: "Links to your old posts may not reach the new pages."))
        }
        if notSaved.settings {
            sentences.append(String(localized: "Your site's name and settings from the export weren't saved."))
        }
        if notSaved.menu {
            sentences.append(String(localized: "The menu of your old site isn't in the new one."))
        }
        return sentences.joined(separator: " ")
    }

    /// The plain text of an inflected (`^[…](inflect: true)`) localized string.
    private static func inflected(_ string: AttributedString) -> String {
        String(string.characters)
    }
}
