import Foundation
import AnglesiteCore

/// Owner-facing copy for a failed Apply in the "Edited on Two Macs" sheet (#881, #2292): what
/// happened, what is safe, and the next step. The resolver's own message (git terms, file
/// paths, libgit2 text) goes only in `detail`, behind Show Details. The sheet stays open on a
/// failure, so Apply is always there to try again.
enum SyncConflictFailure {
    static func resolve(_ error: SyncConflictResolver.ResolveError) -> OwnerFacingCopy.Failure {
        let detail = error.description
        switch error {
        case .missingChoices:
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "Anglesite couldn't apply your choices."),
                    safe: String(localized: "Your site is unchanged."),
                    next: String(localized: "Choose a version for every file, then click Apply.")),
                detail: detail)
        case .checkoutFailed:
            // The choices are saved in the site's history, so "unchanged" would be wrong. Apply
            // again with the same choices finds that commit and only checks the files out again
            // (`SyncConflictResolver.resolve` is idempotent there, #2447 review).
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "Anglesite saved your choices but couldn't update this site's files to match."),
                    next: String(localized: "Click Apply to try again.")),
                detail: detail)
        case .repositoryUnavailable, .invalidConflict, .stillConflicted, .libgit2:
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "Anglesite couldn't apply your choices."),
                    safe: String(localized: "Your site is unchanged."),
                    next: String(localized: "Click Apply to try again.")),
                detail: detail)
        }
    }
}
