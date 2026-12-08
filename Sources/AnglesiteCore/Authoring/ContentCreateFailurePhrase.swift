import Foundation
#if canImport(os)
import os
#endif

/// Owner sentences for a failed create on the surfaces outside the app window: Shortcuts and Siri
/// (`ContentDialogs`, `LinkPostDialogs`), AppleScript (`AppleScriptCommandService`) and the Share
/// extension (`ShareComposeModel`) (#2292).
///
/// A failure's `reason` can hold a file path or a thrown error, so these sentences never quote
/// it. They use the reason's ``ContentFailureKind`` to keep the one thing the owner can act on.
/// The app window has its own, localized copy (`ContentActionFailure`); these surfaces were
/// English-only before, and stay so.
public enum ContentCreateFailurePhrase {
    /// What is safe and what to do next, after a "Couldn't add the page to Alpha." opener.
    public static func cause(_ kind: ContentFailureKind) -> String {
        switch kind {
        case .alreadyExists:
            "Something with that name already exists. Give it a different name, then try again."
        case .notFound:
            "The item is no longer in your site."
        case .savedButNotCommitted:
            "The change is in your site, but Anglesite couldn't save it in your site's history. Try again in a moment."
        case .other:
            "Your other content is unchanged. Try again."
        }
    }

    /// Writes the raw `reason` to the system log (private, so a path stays out of a shared log),
    /// because a spoken or scripted surface has no Show Details.
    public static func log(reason: String, surface: String) {
        #if canImport(os)
        logger.error("\(surface, privacy: .public) create failed: \(reason, privacy: .private)")
        #endif
    }

    #if canImport(os)
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "content-create")
    #endif
}
