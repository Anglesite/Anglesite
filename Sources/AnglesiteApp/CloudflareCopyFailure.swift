import Foundation
import AnglesiteCore

/// Owner copy for a failed "Keep a Copy on Cloudflare" (#1266), the counterpart of
/// ``GitHubPublishFailure``: the pipeline's `reason` goes only in `detail` (Show Details).
enum CloudflareCopyFailure {
    /// Whether the same site could still go to GitHub: not for a problem in the site itself, or
    /// one that stops every copy.
    static func gitHubCouldHelp(_ kind: RepoPublishFailureKind) -> Bool {
        switch kind {
        case .noToken, .tokenRejected, .mayHaveCreated, .nameTaken, .hostRefused, .createdNotPushed, .notSent, .other: true
        case .secretFiles, .emptySite, .noIdentity, .historyFailed, .safetyCheckUnavailable, .siteNotRunning, .hasOtherOrigin: false
        }
    }

    static func failure(reason: String, kind: RepoPublishFailureKind) -> OwnerFacingCopy.Failure {
        let nothingSent = String(localized: "Nothing was sent to Cloudflare.")
        let unchanged = String(localized: "Your site on this Mac is unchanged.")
        // Cloudflare gives no reason the app can rely on when a site doesn't fit, and no way to ask
        // which plan the account is on, so say what a free account holds. GitHub, which the sheet offers
        // under Other Options, is the way out.
        let mayBeTooBig = String(localized: "Check your internet connection, then try again. If it stops again, your site may be too big: a free Cloudflare account has room for 32 MB for each site and 100 MB in total. GitHub, under Other Options, has more room.")
        let summary: String
        switch kind {
        case .secretFiles:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite stopped, because your site has a private settings file that would go to Cloudflare."),
                safe: nothingSent,
                next: String(localized: "Keep the file on this Mac: Show Details names it and says how, then try again."))
        case .emptySite:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your site has no files to copy yet."),
                safe: nothingSent)
        case .noIdentity:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't save your site's history, because this Mac has no name and email set for it."),
                safe: nothingSent)
        case .historyFailed:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't save your site's history first."),
                safe: nothingSent,
                next: String(localized: "Try again."))
        case .siteNotRunning:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite's safety check needs your site open, and it isn't."),
                safe: nothingSent,
                next: String(localized: "Open your site and wait for its preview to load, then try again."))
        case .safetyCheckUnavailable:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite's safety check couldn't run."),
                safe: nothingSent,
                next: String(localized: "Try again."))
        case .noToken, .tokenRejected:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your Cloudflare sign-in can't store this site."),
                safe: nothingSent,
                next: String(localized: "Check that the Cloudflare account allows Artifacts, or use GitHub under Other Options."))
        case .mayHaveCreated:
            // No "nothing was sent": an empty copy may exist. A retry picks another name, so
            // there is nothing for the owner to clean up first.
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't confirm that Cloudflare made a place for your site."),
                safe: unchanged,
                next: String(localized: "Check your internet connection, then try again."))
        case .nameTaken:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Your Cloudflare account already has several copies with this site's name."),
                safe: nothingSent,
                next: String(localized: "Rename this site, then try again."))
        case .hostRefused:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Cloudflare didn't make a place for your site."),
                safe: nothingSent,
                next: String(localized: "Try again in a few minutes, or use GitHub under Other Options. Show Details has Cloudflare's reason."))
        case .notSent:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't send your site to Cloudflare."),
                safe: String(localized: "Your site on this Mac is unchanged, and nothing was left on Cloudflare."),
                next: mayBeTooBig)
        case .createdNotPushed:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't send your site to Cloudflare, and an empty copy may still be there."),
                safe: unchanged,
                next: mayBeTooBig)
        case .hasOtherOrigin:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "This site already keeps its history somewhere Anglesite doesn't know."),
                safe: nothingSent,
                next: String(localized: "It stays where it is. Show Details has the address."))
        case .other:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't keep a copy of your site on Cloudflare."),
                next: String(localized: "Try again. Show Details has more information."))
        }
        return OwnerFacingCopy.Failure(summary: summary, detail: reason)
    }
}
