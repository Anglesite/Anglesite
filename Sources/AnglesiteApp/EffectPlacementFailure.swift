import Foundation
import AnglesiteCore

/// Owner copy for a click-to-place effect that failed before any edit was made (#2292). The
/// placement HUD shows it as a short banner with no Show Details, so the controller sends the
/// raw reason to the Debug pane instead. Only `PageModelClient.fetch` throws in that path, so
/// the page is always unchanged. Replaces `ModelError.friendlyMessage` (which quotes the
/// sidecar's raw detail) and `String(describing: error)` on this surface.
enum EffectPlacementFailure {
    static func failure(_ error: any Error) -> OwnerFacingCopy.Failure {
        let unchanged = String(localized: "Your page is unchanged.")
        let couldNotRead = String(localized: "Anglesite couldn't read this page, so it didn't place the effect.")
        let tryAgain = String(localized: "Try again.")
        let happened: String
        let next: String
        switch error as? PageModelClient.ModelError {
        case .notConnected:
            happened = String(localized: "Anglesite couldn't place the effect because the preview isn't running yet.")
            next = String(localized: "Wait for the preview to load, then try again.")
        case .toolFailed(let reason, _) where reason == "invalid-input":
            happened = String(localized: "Anglesite couldn't place the effect on this page.")
            next = String(localized: "Try a different spot.")
        case .decodeFailed:
            happened = couldNotRead
            next = String(localized: "Update Anglesite, then try again.")
        case .toolFailed, nil:
            happened = couldNotRead
            next = tryAgain
        }
        return OwnerFacingCopy.failure(happened, safe: unchanged, next: next, error: error)
    }
}
