import Foundation
import AnglesiteCore

/// Owner copy for a click-to-place effect that failed (#2292). It replaces
/// `ModelError.friendlyMessage` (which quotes the sidecar's raw detail), `String(describing:)`,
/// and the edit router's raw `reply.message` on the placement HUD. The HUD keeps a failure on
/// screen until the owner dismisses it and has no Show Details, so the controller sends `detail`
/// to the Debug pane.
enum EffectPlacementFailure {
    /// The page model couldn't be fetched. Only `PageModelClient.fetch` throws in the placement
    /// path, before any edit, so the page is unchanged.
    static func failure(_ error: any Error) -> OwnerFacingCopy.Failure {
        let unchanged = String(localized: "Your page is unchanged.")
        let couldNotRead = String(localized: "Anglesite couldn't read this page, so it didn't place the effect.")
        let happened: String
        var next: String?
        switch error as? PageModelClient.ModelError {
        case .notConnected:
            // The owner has just clicked in the preview, so "not running" would read as false;
            // the app has lost its connection to the site's preview.
            happened = String(localized: "Anglesite couldn't reach your site's preview, so it didn't place the effect.")
            next = String(localized: "Wait until the preview shows your site. If the preview stopped, choose Website ▸ Live Preview ▸ Start. Then try again.")
        case .toolFailed(let reason, _) where reason == "invalid-input":
            // The sidecar refused the page *path*, which is fixed for this placement: another
            // spot or a retry fails the same way, so no next step is offered.
            happened = String(localized: "Anglesite can't place effects on this page.")
        case .toolFailed(let reason, _) where reason == "parse-failed":
            // A page that doesn't parse fails every retry until the page itself is fixed.
            happened = String(localized: "Anglesite couldn't read this page because part of it isn't written in a way Anglesite understands, so it didn't place the effect.")
        case .decodeFailed:
            happened = couldNotRead
            next = String(localized: "Update Anglesite, then try again.")
        case .toolFailed, nil:
            happened = couldNotRead
            next = String(localized: "Try again.")
        }
        return OwnerFacingCopy.failure(happened, safe: unchanged, next: next, error: error)
    }

    /// The edit router didn't apply the `insertBlock` edit. Most branches make no "unchanged"
    /// claim, because a thrown call may have landed. A save failure (`.notSaved`) is the one
    /// exception: the preview shows the effect but the saved site doesn't have it, so it says
    /// "Your saved site is unchanged." `reply.message` can be a raw error (`"\(error)"` in the
    /// router's generic catch) and goes only in `detail`.
    static func refused(_ reply: EditReply) -> OwnerFacingCopy.Failure {
        let detail = reply.technicalDetail
        let summary: String
        switch reply.failureKind {
        case .setAside:
            // Already written for the owner by the router (#2251): not saved, a copy kept, the
            // preview put back.
            summary = reply.message ?? String(localized: "Anglesite couldn't place the effect. Try again.")
        case .previewOutOfDate:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't place the effect because this site's preview needs an update."),
                next: String(localized: "Update Anglesite, then try again."))
        case .notSaved:
            summary = OwnerPhrasing.compose(
                happened: String(localized: "Anglesite placed the effect in the preview but couldn't save it."),
                safe: String(localized: "Your saved site is unchanged."),
                next: String(localized: "Try again."))
        case .ambiguous:
            summary = ambiguousMatch
        default:
            summary = String(localized: "Anglesite couldn't place the effect. Try again.")
        }
        return OwnerFacingCopy.Failure(summary: summary, detail: detail)
    }

    /// `PlacementMatcher` found no element for the click. Nothing was edited.
    static var noMatch: String {
        String(localized: "Couldn't find that spot on the page — try clicking a different element.")
    }

    /// `PlacementMatcher` (or the router) matched more than one place. Nothing was edited.
    static var ambiguousMatch: String {
        String(localized: "That spot matched more than one place on the page — try a more specific element.")
    }
}
