import Foundation
import AnglesiteCore

/// The alert after File ▸ Import WordPress Export… (#2292). Before, the alert always said
/// "Import complete", even when some parts failed to write: `ImportReport.writeProblems` was never
/// shown. Now a failed write changes the title and adds what happened, what is safe and the next
/// step. Each problem's message (which can hold paths and raw error text) goes only under Show
/// Details.
enum ImportSummaryCopy {
    struct Alert: Equatable {
        let title: String
        let text: String
        /// One problem per line, for Show Details; `nil` when nothing went wrong.
        let detail: String?
    }

    static func alert(for report: ImportReport) -> Alert {
        let summary = ImportSummaryModel(report: report)
        var lines: [String] = []
        let counts = summary.countLines.joined(separator: ", ")
        if !counts.isEmpty { lines.append(counts) }
        if let attentionLine = summary.attentionLine { lines.append(attentionLine) }
        if let skippedLine = summary.skippedLine { lines.append(skippedLine) }

        guard let notSavedLine = summary.notSavedLine else {
            return Alert(title: String(localized: "Import complete"),
                         text: lines.joined(separator: "\n"), detail: summary.problemDetail)
        }
        lines.append(OwnerPhrasing.compose(
            happened: notSavedLine + ".",
            safe: String(localized: "Everything else is in your new site."),
            next: String(localized: "Show Details lists what wasn't saved, so you can add it by hand.")))
        return Alert(title: String(localized: "Import finished with problems"),
                     text: lines.joined(separator: "\n"), detail: summary.problemDetail)
    }
}
