import AnglesiteCore
import Foundation

/// Failure dialogs for the Siri/Shortcuts intents that edit a page: Add Effect, Add Text Block
/// and Edit Content (#2292). They switch on a typed failure — `EditReply.failureKind`, an
/// `OpRejectionReason`, or the error a page-model fetch threw — and never quote the router's or
/// the preview server's message, which can be a raw Swift error. English, like the rest of
/// these dialogs; the in-app twin is `EditFailureCopy`.
///
/// `change` is the owner's change as a verb phrase, such as "add Sparkles to Acme" or
/// "edit h1 — Welcome", so each dialog can open with "Anglesite couldn't <change>".
public enum EditIntentDialogs {
    /// The home page's model couldn't be fetched, so no edit was sent.
    public static func pageUnreadable(_ error: any Error, change: String) -> String {
        switch error {
        case PageModelClient.ModelError.notConnected, MCPClient.MCPError.notInitialized:
            return notRunning(change: change)
        case PageModelClient.ModelError.toolFailed(let reason, _) where reason == "parse-failed":
            // The page fails every retry until the page itself is fixed: no retry offered.
            return "Anglesite couldn't \(change) because part of the page isn't written in a way Anglesite understands. Nothing was changed."
        case PageModelClient.ModelError.decodeFailed,
             MCPClient.MCPError.staleSidecarProtocol, MCPClient.MCPError.unsupportedOp:
            return outOfDate(change: change)
        default:
            return "Anglesite couldn't read the page, so it couldn't \(change). Nothing was changed. Try again."
        }
    }

    /// Sends a failure's technical text to the Debug pane, under one source tag for every edit
    /// intent. The dialogs never quote it (#2292).
    public static func logFailure(_ text: String, siteID: String) async {
        await LogCenter.shared.append(source: "shortcuts:\(siteID)", stream: .stderr, text: text)
    }

    /// The router didn't apply the edit. `wrote` is `false` for a dry-run reply: nothing was sent
    /// to be written, so a lost connection can't have changed anything (#2471 review).
    public static func editFailed(_ reply: EditReply, change: String, wrote: Bool = true) -> String {
        if !wrote, reply.failureKind == .previewUnreachable {
            return "Anglesite lost its connection to the site's preview, so it couldn't \(change). Nothing was changed. Try again."
        }
        switch reply.failureKind ?? .refused {
        case .setAside:
            // The router wrote this message for the owner (#2251).
            return reply.message ?? "Anglesite couldn't \(change). Try again."
        case .canceled:
            return "Anglesite stopped before it could \(change)."
        case .stale:
            return "The page changed in another app, so Anglesite didn't \(change). Try again."
        case .notSaved:
            return "Anglesite couldn't save the change, so your saved site is unchanged. Try again."
        case .previewNotRunning:
            return notRunning(change: change)
        case .previewOutOfDate:
            return outOfDate(change: change)
        case .previewUnreachable:
            // The call may have landed, so make no "unchanged" claim.
            return "Anglesite lost its connection to the site's preview, so it can't tell whether it could \(change). Open the site in Anglesite to check, then try again if the change isn't there."
        case .invalidValue:
            return "Anglesite couldn't use that value, so it didn't \(change). Nothing was changed. Try a different value."
        case .ambiguous:
            return "Anglesite couldn't tell which part of the page to change, so it didn't \(change). Nothing was changed. Try a more specific description."
        case .nestsItself:
            // The same insert fails every time, so don't suggest trying again (#2625).
            return "Anglesite didn't \(change), because a component can't contain itself. Nothing was changed."
        case .nameTaken, .usesOuterValues, .refused:
            return "Anglesite couldn't \(change). Nothing was changed. Try again."
        }
    }

    /// The block-editor transport rejected the op.
    public static func opRejected(_ reason: OpRejectionReason, message: String?, change: String) -> String {
        switch reason {
        case .setAside:
            return message ?? "Anglesite couldn't \(change). Try again."
        case .versionMismatch:
            return "The page changed in another app, so Anglesite didn't \(change). Try again."
        case .invalidTarget:
            return "Anglesite couldn't find the place on the page for this change, so it didn't \(change). Nothing was changed."
        case .hostError:
            // A host error can come after part of the change landed (an inserted block whose text
            // failed), so make no "unchanged" claim.
            return "Anglesite couldn't \(change). Open the site in Anglesite to check the page, then try again."
        }
    }

    private static func notRunning(change: String) -> String {
        "The site's preview isn't running yet, so Anglesite didn't \(change). Nothing was changed. Open the site in Anglesite, wait until the preview shows it, then try again."
    }

    private static func outOfDate(change: String) -> String {
        "Anglesite couldn't \(change) because the site's preview needs an update. Nothing was changed. Update Anglesite, then try again."
    }
}
