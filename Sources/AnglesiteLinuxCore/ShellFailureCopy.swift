import Foundation
import AnglesiteCore

/// The Linux shell's owner copy for a site that won't open or a preview that won't start (#2292).
/// Each failure says what happened, what is safe, and the next step. The technical text (the
/// runtime's message, or the thrown error) is returned as `detail`: the shell writes it to the
/// log, which the launching terminal shows, and never puts it on the status page.
///
/// Plain strings, not `String(localized:)`: the Linux shell has no String Catalog yet. The
/// classification is the shared `OwnerPhrasing.previewKind(for:)`, so the Mac and Linux shells
/// agree about what a failure means.
public enum ShellFailureCopy {
    /// A failure as the shell shows it: `summary` on the status page, `detail` in the log.
    public struct Failure: Equatable, Sendable {
        public let summary: String
        public let detail: String?
    }

    /// The package couldn't be opened (no marker, or the marker couldn't be read).
    public static func openFailed(_ error: any Error) -> Failure {
        Failure(
            summary: OwnerPhrasing.compose(
                happened: "Anglesite couldn't open this site.",
                safe: "The site's files are unchanged.",
                next: "Choose a folder that ends in .anglesite, then try again."),
            detail: OwnerPhrasing.technicalDetail(for: error))
    }

    /// The preview didn't start: `message` is the runtime's `SiteRuntimeState.failed` text.
    public static func preview(message: String) -> Failure {
        let safe = "Your site is unchanged."
        let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary: String
        switch OwnerPhrasing.previewKind(for: message) {
        case .unknown:
            // Already owner copy, or unrecognized: show it as-is, with nothing behind it.
            return Failure(summary: detail, detail: nil)
        case .virtualizationUnavailable, .runtimeUnavailable:
            summary = OwnerPhrasing.compose(
                happened: "This computer can't run the preview.",
                safe: safe,
                next: "Make sure Podman is installed, then open the site again.")
        case .imageMissing:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't start the preview, because part of Anglesite is missing.",
                safe: safe,
                next: "Reinstall Anglesite, then open the site again.")
        case .couldNotLoadSite:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't load this site into the preview.",
                safe: safe,
                next: "Open the site again.")
        case .previewOutOfDate:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't connect to the preview.",
                safe: safe,
                next: "Update Anglesite, then open the site again.")
        case .partsDontFit:
            summary = OwnerPhrasing.compose(
                happened: "The preview can't start, because parts of this site need different versions of the same add-on.",
                safe: safe)
        case .networkingStuck, .couldNotStart:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't start the preview.",
                safe: safe,
                next: "Open the site again.")
        case .notConnected, .signInRejected, .cloudflareUnreachable:
            // The Linux shell runs only the local runtime; these come from the remote one.
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't start the preview on Cloudflare.",
                safe: safe,
                next: "Open the site again.")
        }
        return Failure(summary: summary, detail: detail)
    }
}
