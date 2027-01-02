import Foundation
import AnglesiteCore

/// The owner copy of the Linux and Windows shells for a site that won't open or a preview that won't start (#2292).
/// Each failure says what happened, what is safe, and the next step. The technical text (the
/// runtime's message, or the thrown error) is returned as `detail`: the shell writes it to the
/// log, which the launching terminal shows, and never puts it on the status page.
///
/// Plain strings, not `String(localized:)`: these shells have no String Catalog yet. The
/// classification is the shared `OwnerPhrasing.previewKind(for:)`, so all shells
/// agree about what a failure means.
public enum ShellFailureCopy {
    /// A failure as the shell shows it: `summary` on the status page, `detail` in the log.
    public typealias Failure = OwnerFailure

    /// What runs the container on this system, by the name that the owner can look for.
    #if os(Windows)
    static let containerTool = "Windows Subsystem for Linux"
    #else
    static let containerTool = "Podman"
    #endif

    /// The package couldn't be opened. Only a missing marker means "wrong folder"; a marker that
    /// exists but can't be read (permissions, a damaged file, a newer format) needs a different
    /// next step, because the owner already chose the right folder.
    public static func openFailed(_ error: any Error) -> Failure {
        let safe = "The site's files are unchanged."
        let summary: String
        switch error as? AnglesitePackage.PackageError {
        case .markerUnreadable?, .markerTooNew?:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't read this site.",
                safe: safe,
                next: "Make sure you can open the folder, or update Anglesite, then try again.")
        default:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't open this site.",
                safe: safe,
                next: "Choose a folder that ends in .anglesite, then try again.")
        }
        return Failure(summary: summary, detail: OwnerPhrasing.technicalDetail(for: error))
    }

    /// The page refused a new block (`WYSIWYGShell.refusedBlock`).
    public static func refusedBlock(reason: OpRejectionReason, message: String?) -> Failure {
        let detail = "\(reason.rawValue): \(message ?? "no detail")"
        // An edit that was set aside comes with its own words for the owner.
        if reason == .setAside, let message, !message.isEmpty { return Failure(summary: message, detail: detail) }
        // After a host error, the block can be on the page.
        let isUnchanged = reason == .versionMismatch || reason == .invalidTarget
        return Failure(
            summary: OwnerPhrasing.compose(
                happened: "Anglesite couldn't add the block here.", safe: isUnchanged ? "Your page is unchanged." : nil,
                next: "Try again."),
            detail: detail)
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
        case .virtualizationUnavailable:
            summary = OwnerPhrasing.compose(
                happened: "This computer can't run the preview, because virtualization is off.",
                safe: safe,
                next: "It is a setting of the computer itself. Microsoft's page “Enable virtualization on Windows” has the steps.")
        case .blockedByOrganization:
            summary = OwnerPhrasing.compose(
                happened: "This computer can't run the preview, because your organization turned \(containerTool) off.",
                safe: safe,
                next: "Ask your administrator to allow containers for Anglesite, then open the site again.")
        case .runtimeUnavailable:
            // `LocalContainerError.runtimeMissing`: what runs the container isn't installed.
            summary = OwnerPhrasing.compose(
                happened: "This computer can't run the preview, because \(containerTool) isn't installed.",
                safe: safe,
                next: "Install \(containerTool), then open the site again.")
        case .imageMissing:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't start the preview, because part of Anglesite is missing.",
                safe: safe,
                next: "Reinstall Anglesite, then open the site again.")
        case .imageDownloadFailed:
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't download the tools it needs to show the preview.",
                safe: safe,
                next: "Check your internet connection and your free disk space, then open the site again.")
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
            // These shells run only the local runtime; these come from the remote one.
            summary = OwnerPhrasing.compose(
                happened: "Anglesite couldn't start the preview on Cloudflare.",
                safe: safe,
                next: "Open the site again.")
        }
        return Failure(summary: summary, detail: detail)
    }
}
