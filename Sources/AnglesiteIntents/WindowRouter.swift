import Foundation
import Observation

/// Lets `OpenSiteIntent` (which can't call SwiftUI's `openWindow`) request a site window.
/// The "Sites" scene observes `requested` and opens/focuses the matching per-site window.
@MainActor
@Observable
public final class WindowRouter {
    /// The process-wide router. A singleton (with a private init) because both ends of the
    /// hand-off — intents on one side, the observing SwiftUI scenes on the other — have no
    /// common injection point.
    public static let shared = WindowRouter()
    private init() {}

    /// The site id the intent asked to open; ``openRequestedSite()`` or the "Sites" window clears it
    /// after handling. Ask through one of the `request…` methods, not by setting this: a request that
    /// nobody takes would bring the wrong site forward when another window opens later.
    public var requested: String?

    /// Pending navigation per site, set with an open request and consumed once by that site's
    /// window — which observes `pendingNavigation` and clears its own entry, the same shape
    /// `newSiteRequested` uses below. It is *separate* from `requested` (the scene's open/focus
    /// trigger, which the scene clears before the window ever sees it) because a window already
    /// on screen must still react to a new page request. Keyed by siteID so one site's window
    /// can't pick up another's; re-requesting overwrites the pending value (last request wins).
    ///
    /// The value is itself optional: a route navigates there; `nil` resets the preview to the
    /// site root (a plain "preview my site" issued after a prior page navigation).
    public private(set) var pendingNavigation: [String: String?] = [:]

    /// Requests that `siteID`'s window open (or focus), optionally navigating its preview:
    /// `route` navigates there, an explicit `nil` resets to the site root — passing `nil` still
    /// records a pending navigation, which is why an already-open window reacts to a plain
    /// "preview my site".
    public func requestOpen(siteID: String, route: String? = nil) {
        // `updateValue` (not `pendingNavigation[siteID] = route`) so a `nil` route records the
        // key with a nil value — "reset to root" — instead of removing the entry.
        pendingNavigation.updateValue(route, forKey: siteID)
        requested = siteID
        openRequestedSite()
    }

    /// Requests that `siteID`'s window open (or focus), and leaves the page in its preview alone:
    /// for a click on a notification.
    public func requestFocus(siteID: String) {
        requested = siteID
        openRequestedSite()
    }

    /// Opens (or focuses) a site's window by its id. Each window of the app stashes its captured
    /// `OpenWindowAction` here on appear, like ``openSitesWindow``. Only the "Sites" window observes
    /// ``requested``, and it closes itself when it opens a site. So without this, a click on a
    /// Spotlight result did nothing while the owner worked in a site's window (#2758).
    @ObservationIgnored public var openSiteWindow: (@MainActor @Sendable (String) -> Void)?

    /// Opens the requested site's window now, if a window of the app has given the router a way to.
    /// Otherwise, as at launch, the request waits for the first window that appears.
    public func openRequestedSite() {
        guard let siteID = requested, let openSiteWindow else { return }
        requested = nil
        openSiteWindow(siteID)
    }

    /// Take (and clear) the pending navigation for `siteID`. Returns `.none` when nothing is
    /// pending, `.some(nil)` to reset to the site root, or `.some(route)` to navigate there.
    public func consumeNavigation(for siteID: String) -> String?? {
        pendingNavigation.removeValue(forKey: siteID)
    }

    /// Pending "open the design-interview sheet" request per site, set by
    /// `StartDesignInterviewIntent` and consumed once by that site's window — mirrors
    /// `pendingNavigation`'s set-then-consume shape. Kept as its own `Set` (not folded into
    /// `pendingNavigation`) because it targets a different surface (the design-interview sheet,
    /// not the preview's page route) and carries no route value of its own.
    public private(set) var pendingDesignInterview: Set<String> = []

    /// Requests that `siteID`'s window open (or focus), then present the design-interview sheet.
    public func requestDesignInterview(siteID: String) {
        pendingDesignInterview.insert(siteID)
        requested = siteID
        openRequestedSite()
    }

    /// Take (and clear) the pending design-interview request for `siteID`. `true` when one was
    /// pending, `false` otherwise.
    public func consumeDesignInterviewRequest(for siteID: String) -> Bool {
        pendingDesignInterview.remove(siteID) != nil
    }

    /// Pending "show the blocked-publish panel" request per site, set when the owner clicks the
    /// notification for a publish the safety check stopped (#2288). Same set-then-consume shape
    /// as ``pendingDesignInterview``; a separate `Set` because it targets a different surface.
    public private(set) var pendingBlockedPublishDetails: Set<String> = []

    /// Requests that `siteID`'s window open (or focus), then show its blocked-publish panel.
    public func requestBlockedPublishDetails(siteID: String) {
        pendingBlockedPublishDetails.insert(siteID)
        requested = siteID
        openRequestedSite()
    }

    /// Take (and clear) the pending blocked-publish request for `siteID`. `true` when one was
    /// pending, `false` otherwise.
    public func consumeBlockedPublishDetailsRequest(for siteID: String) -> Bool {
        pendingBlockedPublishDetails.remove(siteID) != nil
    }

    /// Set by File ▸ New Site (which can't host the wizard sheet itself). The "Sites"
    /// launcher observes this, runs `presentNewSite()`, then clears it via
    /// `consumeNewSiteRequest()`. `private(set)` so only the two methods below mutate it —
    /// external callers can't subvert the set-then-consume contract the launcher relies on.
    /// Mirrors `requested`/`requestOpen` for the open-existing path.
    public private(set) var newSiteRequested = false

    /// Flags a pending File ▸ New Site request for the "Sites" launcher to consume — see
    /// ``newSiteRequested`` for the contract.
    ///
    /// - Parameter purpose: What the website is for, in the owner's own words, for the search field
    ///   of the New Site window.
    public func requestNewSite(purpose: String = "") {
        newSitePurpose = purpose
        newSiteRequested = true
    }

    private var newSitePurpose = ""

    /// Take (and clear) the request. Called by the launcher when it handles it.
    ///
    /// - Returns: The owner's words, or an empty text when the request has none.
    public func consumeNewSiteRequest() -> String {
        newSiteRequested = false
        defer { newSitePurpose = "" }
        return newSitePurpose
    }

    /// Set by File ▸ New Community (which can't host the wizard sheet itself). Mirrors
    /// ``newSiteRequested``'s set-then-consume contract exactly — see that property's doc
    /// comment (#907, design doc §3, a distinct flow from New Site since a hosted community
    /// is a different site kind, not a theme pick).
    public private(set) var newCommunityRequested = false

    /// Flags a pending File ▸ New Community request for the "Sites" launcher to consume.
    public func requestNewCommunity() { newCommunityRequested = true }

    /// Called by the launcher once it has consumed the request.
    public func clearNewCommunityRequest() { newCommunityRequested = false }

    /// Opens (or focuses) the "Sites" launcher window. AppKit callers — the Dock menu (#522) —
    /// can't reach SwiftUI's `openWindow`, so the launcher root stashes a captured
    /// `OpenWindowAction` here on appear. `OpenWindowAction` is scene-independent, so the closure
    /// stays valid after the capturing view disappears. Nil only before the launcher's first
    /// appearance — and the launcher is the app's default first scene.
    @ObservationIgnored public var openSitesWindow: (@MainActor @Sendable () -> Void)?
}
