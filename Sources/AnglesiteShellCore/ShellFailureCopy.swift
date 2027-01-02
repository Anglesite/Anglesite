import AnglesiteBridgeCore
import AnglesiteCore
import Foundation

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

    /// Design Settings couldn't save. The form and its Save button stay.
    public static func design(_ error: DesignApplyError) -> Failure {
        switch error {
        case .missingGlobalCSS, .missingRootBlock:
            return Failure(
                summary: OwnerPhrasing.compose(
                    happened: "Anglesite couldn't find where your site keeps its colors and fonts, so it didn't apply the design.",
                    safe: "Your site is unchanged.",
                    next: "If your site was edited outside Anglesite, undo that change. Then click Save to try again."),
                detail: "\(error): \(DesignApplyService.globalCSSRelativePath)")
        case .writeFailed(let message, let written) where written.isEmpty:
            return Failure(
                summary: OwnerPhrasing.compose(
                    happened: "Anglesite couldn't save the design.", safe: "Your site is unchanged.",
                    next: "Your changes are still in the form. Click Save to try again."),
                detail: message)
        case .writeFailed(let message, let written):
            // The style sheet is written first, so some of the site has changed.
            return Failure(
                summary: OwnerPhrasing.compose(
                    happened: "Anglesite applied only part of the design, then stopped.", next: "Click Save again to finish."),
                detail: "\(message). Already written: \(written.joined(separator: ", "))")
        }
    }

    /// What the owner does with a page or a post (``SiteActions``).
    enum PageAction {
        case addPage, addPost, duplicate, delete, move, change, undo

        var happened: String {
            switch self {
            case .addPage: "Anglesite couldn't create the page."
            case .addPost: "Anglesite couldn't create the post."
            case .duplicate: "Anglesite couldn't duplicate the page."
            case .delete: "Anglesite couldn't delete the page."
            case .move: "Anglesite couldn't change the address."
            case .change: "Anglesite couldn't save the change."
            case .undo: "Anglesite couldn't undo or redo the change."
            }
        }
    }

    /// An action on a page or a post that failed.
    static func page(_ action: PageAction, _ kind: ContentFailureKind, reason: String) -> Failure {
        let summary = switch kind {
        case .alreadyExists:
            OwnerPhrasing.compose(
                happened: action.happened, safe: "Something with that name already exists.", next: "Give it a different name, then try again.")
        case .notFound: OwnerPhrasing.compose(happened: action.happened, safe: "It is no longer in your site.")
        case .savedButNotCommitted:
            OwnerPhrasing.compose(
                happened: "The change is in your site, but Anglesite couldn't save it in your site's history.", next: "Try again in a moment.")
        case .other:
            // Undo can stop part-way, so it makes no claim.
            OwnerPhrasing.compose(happened: action.happened, safe: action == .undo ? nil : "Your pages are unchanged.", next: "Try again.")
        }
        return Failure(summary: summary, detail: reason)
    }

    /// An address that a page or a post can't have.
    static func move(_ problem: PageMover.Problem) -> Failure {
        let summary = switch problem {
        case .noAddress: "An address needs letters or numbers, such as about-us."
        case .taken(let route): "\(route) is the address of another page. Choose a different one."
        case .cannotMove: "The address of this page can't change here."
        }
        return Failure(summary: summary, detail: nil)
    }

    static let emptyTitle = Failure(summary: "A page needs a title, so Anglesite kept the old one.", detail: nil)

    /// The ends of the names of the files that these shells can use. They can't make a JPEG of an iPhone's
    /// picture, or take the place out of an MP4 video, as the Mac app does.
    public static func usableFiles(for kind: WYSIWYGMediaFileKind) -> [String] {
        kind.fileExtensions.filter { !["heic", "tif", "tiff", "bmp", "mp4", "m4v", "mov"].contains($0) || kind == .audio }
    }

    /// The site can't use a file that the owner chose for a block.
    public static func file(_ problem: WYSIWYGBlockFields.FileProblem, _ kind: WYSIWYGMediaFileKind) -> Failure {
        let usable = switch kind {
        case .audio: "Choose a sound file, such as an MP3 or M4A file."
        case .video: "Choose a video file that ends in .webm."
        case .captions: "Choose a captions file that ends in .vtt."
        case .image: "Choose a picture, such as a JPEG or PNG file."
        }
        let summary = switch problem {
        case .noSite, .failed: "The file couldn't be added. Try again."
        case .refused(.unsupportedFile): usable
        case .refused(.imageRefused): "This picture can't be used on your site. Try a different one."
        case .refused(.notAFile): "That item isn't a file. Choose a file."
        case .refused(.tooLarge): "This file is too big to publish. Choose a file smaller than 25 MB."
        case .refused(.videoNotConverted): "This video can say where it was filmed, and Anglesite can't take that out here. Choose one that ends in .webm."
        }
        return Failure(summary: summary, detail: "\(problem)")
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
