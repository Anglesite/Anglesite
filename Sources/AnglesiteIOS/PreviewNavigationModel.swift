import Observation

/// The page an "Edit Site" session shows, as far as ``PreviewNavigationModel`` needs it. The
/// `WKWebView` wrapper adopts it; tests use a fake.
@MainActor
public protocol PreviewPage: AnyObject {
    /// Loads the page on show again.
    func reload()
    /// Goes to the page before this one.
    func goBack()
    /// Goes to the page after this one.
    func goForward()
}

/// Lets the session's toolbar and the iPad menu bar reach the live preview (#1435): Reload, Back,
/// and Forward, and whether each one can do something now. It holds the page weakly, because the
/// preview comes and goes with the full-screen cover while the session stays warm.
@MainActor
@Observable
public final class PreviewNavigationModel {
    /// Whether a preview is on screen.
    public private(set) var hasPage = false
    /// Whether the preview has a page to go back to.
    public private(set) var canGoBack = false
    /// Whether the preview has a page to go forward to.
    public private(set) var canGoForward = false

    @ObservationIgnored private weak var page: (any PreviewPage)?

    public init() {}

    /// The preview appeared.
    ///
    /// - Parameter page: The page that the commands act on from now on.
    public func attach(_ page: any PreviewPage) {
        self.page = page
        hasPage = true
        canGoBack = false
        canGoForward = false
    }

    /// The preview went away. Does nothing when another page has taken its place already: SwiftUI
    /// can build the new web view before it takes the old one down.
    ///
    /// - Parameter page: The page that went away.
    public func detach(_ page: any PreviewPage) {
        guard self.page === page else { return }
        self.page = nil
        hasPage = false
        canGoBack = false
        canGoForward = false
    }

    /// The preview's history changed.
    ///
    /// - Parameters:
    ///   - page: The page that reports it; ignored when it isn't the one on show.
    ///   - canGoBack: Whether there is a page before this one.
    ///   - canGoForward: Whether there is a page after this one.
    public func historyChanged(in page: any PreviewPage, canGoBack: Bool, canGoForward: Bool) {
        guard self.page === page else { return }
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
    }

    /// Loads the page on show again.
    public func reload() { page?.reload() }

    /// Goes back, when ``canGoBack``.
    public func goBack() {
        guard canGoBack else { return }
        page?.goBack()
    }

    /// Goes forward, when ``canGoForward``.
    public func goForward() {
        guard canGoForward else { return }
        page?.goForward()
    }
}
