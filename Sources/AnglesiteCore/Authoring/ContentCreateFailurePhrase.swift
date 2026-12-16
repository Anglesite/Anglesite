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
///
/// Create-only: the sentence follows an opener such as "Couldn’t add the page to Alpha.". Do not
/// reuse it for delete, publish or another action.
public enum ContentCreateFailurePhrase {
    /// What is safe and what to do next, after a "Couldn’t add the page to Alpha." opener.
    ///
    /// - Parameters:
    ///   - kind: why the create failed, which picks the sentence.
    ///   - field: the word for what collides on `.alreadyExists` — "name" by default,
    ///     "slug" when the caller passed one (an AppleScript `add post … slug`).
    public static func cause(_ kind: ContentFailureKind, field: String = "name") -> String {
        switch kind {
        case .alreadyExists:
            return "Something with that \(field) already exists. Give it a different \(field), then try again."
        case .notFound, .savedButNotCommitted, .other:
            // No create returns `.notFound` or `.savedButNotCommitted` today (they come from
            // delete, update, restore and the variant steps). If one ever does, the generic
            // sentence stays true; the kind-specific ones would not, after a "Couldn’t add" opener
            // (#2451 review). The sentences have no apostrophe, so they match any opener's style.
            return "Your other content is unchanged. Try again."
        }
    }

    /// Writes a failed create's raw `reason` to the system log. Call it where the result arrives
    /// (an intent's `perform()`, an AppleScript command), not in a dialog formatter, so the
    /// formatters stay pure.
    ///
    /// The reason is logged `.private`, so Console.app and `log show` show `<private>` unless a
    /// logging profile is installed. On Shortcuts, Siri and AppleScript the owner therefore cannot
    /// read the reason; only a support session with a profile can. That is the accepted tradeoff:
    /// the reason can hold the owner's home-folder path, and a sysdiagnose can leave the Mac.
    public static func logIfFailed(_ result: ContentCreateResult, surface: String) {
        guard case .failed(let reason, _) = result else { return }
        #if canImport(os)
        logger.error("\(surface, privacy: .public) create failed: \(reason, privacy: .private)")
        #else
        _ = (reason, surface)
        #endif
    }

    #if canImport(os)
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "content-create")
    #endif
}
