import Foundation
import AnglesiteCore

/// The alert before File ▸ Import Existing Site… for a site whose building blocks are older than Anglesite
/// supports (#2690). Updates are otherwise applied without a question (#1962), because the app
/// knows the right answer for a site it made. An imported site has code that the app doesn't know,
/// and a new major version can break it, so the owner decides before anything is made (owner
/// decision, 2026-12-23).
///
/// The text says what happens to the site; package names and versions go only under Show Details.
enum ImportUpdateCopy {
    struct Alert: Equatable {
        let title: String
        let text: String
        /// One package per line, for Show Details.
        let detail: String
    }

    /// The alert for a folder called `folderName`, or `nil` when `updates` is empty: then there is
    /// nothing to decide, and the import goes on.
    static func alert(folderName: String, updates: [DependencyUpdateOffer]) -> Alert? {
        guard !updates.isEmpty else { return nil }
        return Alert(
            title: String(localized: "Anglesite Will Update “\(folderName)”"),
            text: String(localized: "This site's building blocks are older than Anglesite supports. If you continue, Anglesite updates its copy of the site to the current version that it supports. Some pages may need changes after that. The folder you chose stays as it is."),
            detail: updates.map { "\($0.name): \($0.currentRange) → \($0.offeredRange)" }.joined(separator: "\n"))
    }
}
