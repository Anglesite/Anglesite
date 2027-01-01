import Foundation

/// Which page of a site the preview shows, or will show when the site is ready.
///
/// The page changes in two ways: the app asks for one, or the owner follows a link in the page.
/// Each shell owns its web view and tells this type what the web view did. So the rules for what
/// counts as "the page that the owner looks at" are the same in every app, and are tested without one.
public struct PreviewLocation: Equatable, Sendable {
    /// The page's route, or `nil` for the home page.
    public private(set) var route: String?
    /// True from a page change that the app asked for until the next page finishes loading, or can't
    /// load. A page that finishes in between is one that the app already left, or where the site
    /// redirected to.
    public private(set) var isRequestedPageComing: Bool

    /// Creates a preview that shows `route`.
    public init(route: String? = nil, isRequestedPageComing: Bool = false) {
        (self.route, self.isRequestedPageComing) = (route, isRequestedPageComing)
    }

    /// Where a finished load left the preview.
    public enum Landing: Equatable, Sendable {
        /// A page of the site.
        case page(route: String)
        /// Another website: the owner followed a link out of the site.
        case elsewhere
    }

    /// The address that the web view should load.
    ///
    /// - Parameters:
    ///   - base: Where the running preview is.
    ///   - unprocessedESI: Whether the page shows its `<esi:include>` tags as they are.
    public func url(base: URL, unprocessedESI: Bool = false) -> URL {
        let target = route.map { PreviewNavigation.targetURL(base: base, route: $0) } ?? base
        return PreviewNavigation.applyingEsiPreviewMode(target, unprocessed: unprocessedESI)
    }

    /// Takes the page that the app asks for.
    ///
    /// - Parameters:
    ///   - route: The page, or `nil` for the home page.
    ///   - base: Where the running preview is, or `nil` while there is none.
    ///   - shown: The address that the web view shows now, if it shows one.
    ///   - unprocessedESI: As for ``url(base:unprocessedESI:)``.
    /// - Returns: An address that the shell must load itself, because ``url(base:unprocessedESI:)``
    ///   did not change and so nothing else asks the web view for it.
    public mutating func request(_ route: String?, base: URL?, shown: URL?, unprocessedESI: Bool = false) -> URL? {
        let before = base.map { url(base: $0, unprocessedESI: unprocessedESI) }
        self.route = route
        guard let base else { return nil }
        let target = url(base: base, unprocessedESI: unprocessedESI)
        if target != before {
            // The shell loads nothing when the web view shows the page already, such as after a
            // redirect to it. No load then finishes, so there is no page to wait for.
            isRequestedPageComing = shown.map { !PreviewNavigation.isShowing(target, in: $0) } ?? true
        } else if !isRequestedPageComing, let shown, PreviewNavigation.route(of: shown, base: base) == nil {
            // The owner followed a link to another website and now asks for the page they left.
            isRequestedPageComing = true
            return target
        }
        return nil
    }

    /// Call once for each load that failed. The page before it stays in the preview, and a link in it
    /// must work again. A load that was cancelled is one that a newer load replaced, which still comes.
    public mutating func loadDidFail(cancelled: Bool) {
        if !cancelled { isRequestedPageComing = false }
    }

    /// Call once for each finished load. `nil` when it says nothing about the page that the owner
    /// wants to see, because the app has already asked for another one.
    public mutating func landing(at url: URL?, base: URL?) -> Landing? {
        let wasRequestedPageComing = isRequestedPageComing
        isRequestedPageComing = false
        guard let url, let base else { return nil }
        guard let landed = PreviewNavigation.route(of: url, base: base) else {
            return wasRequestedPageComing ? nil : .elsewhere
        }
        if wasRequestedPageComing, !PreviewNavigation.isSamePage(landed, requestedRoute(base: base)) { return nil }
        return .page(route: landed)
    }

    /// Takes `route` as the page to show, because the web view already shows it: the owner clicked a
    /// link in the page, or went back. Without this, ``route`` would stay on the page they left, and a
    /// click on that page's row in the sidebar would do nothing.
    ///
    /// - Returns: Whether that is another page than before.
    public mutating func follow(to route: String, base: URL?) -> Bool {
        guard let base, !PreviewNavigation.isSamePage(route, requestedRoute(base: base)) else { return false }
        self.route = route == "/" ? nil : route
        return true
    }

    private func requestedRoute(base: URL) -> String {
        PreviewNavigation.route(of: url(base: base), base: base) ?? "/"
    }
}
