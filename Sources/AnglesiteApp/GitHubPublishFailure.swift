import Foundation
import AnglesiteCore

/// Owner copy for a failed Publish to GitHub (#2292). The pipeline's `reason` can name files,
/// git commands, or GitHub's own message, so it goes only in `detail` (Show Details); the
/// summary comes from the failure's ``RepoPublishFailureKind``.
enum GitHubPublishFailure {
    static func failure(reason: String, kind: RepoPublishFailureKind) -> OwnerFacingCopy.Failure {
        let nothingSent = String(localized: "Nothing was sent to GitHub.")
        let summary: String
        switch kind {
        case .secretFiles:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite stopped this publish, because your site has a private settings file that would go to GitHub."),
                safe: nothingSent,
                next: String(localized: "Move the file out of your site, then try again. Show Details names it."))
        case .emptySite:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your site has no files to publish yet."),
                safe: nothingSent)
        case .noIdentity:
            // No next step: the app has no setting for this yet, and a retry fails the same way.
            // Follow-up: let publish use the app's fallback identity, as new sites do.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't save your site's history, because this Mac has no name and email set for it."),
                safe: nothingSent)
        case .historyFailed:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't save your site's history before publishing."),
                safe: nothingSent,
                next: String(localized: "Try again."))
        case .safetyCheckUnavailable:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite's safety check couldn't run."),
                safe: nothingSent,
                next: String(localized: "Try again."))
        case .noToken:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't find your GitHub token."),
                safe: nothingSent,
                next: String(localized: "Add your GitHub token in Settings → Credentials, then try again."))
        case .tokenRejected:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "GitHub didn't accept your GitHub token."),
                safe: nothingSent,
                next: String(localized: "Update your GitHub token in Settings → Credentials, then try again."))
        case .offline:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't reach GitHub."),
                safe: nothingSent,
                next: String(localized: "Check your internet connection, then try again."))
        case .nameTaken:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your GitHub account already has a repository with this site's name."),
                safe: nothingSent,
                next: String(localized: "Rename the repository on GitHub, or rename this site, then try again."))
        case .githubRefused:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "GitHub didn't create the repository."),
                safe: nothingSent,
                next: String(localized: "Try again in a few minutes. Show Details has GitHub's reason."))
        case .createdNotPushed:
            // The repository exists on GitHub now, possibly empty: say so (HTTPRepoProvider's
            // own rule), and don't claim nothing happened.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite created the repository on GitHub, but couldn't send your site to it."),
                safe: String(localized: "Your site on this Mac is unchanged."),
                next: String(localized: "Delete the empty repository on GitHub, then try again."))
        case .other:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't publish your site to GitHub."),
                next: String(localized: "Try again. Show Details has more information."))
        }
        return OwnerFacingCopy.Failure(summary: summary, detail: reason)
    }
}
