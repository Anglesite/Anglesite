#if os(iOS)
import Foundation
import WebKit

/// Coordinator for `RemotePreviewWebView`: remembers the last URL actually loaded so
/// `updateUIView` can skip redundant reloads, and connects the web view to the session's
/// ``PreviewNavigationModel``. Reference semantics are the point — SwiftUI recreates the
/// (value-type) representable freely, but the coordinator persists.
@MainActor
public final class RemotePreviewWebViewCoordinator: PreviewPage {
    var loadedURL: URL?

    private weak var webView: WKWebView?
    private var navigation: PreviewNavigationModel?
    private var historyObservations: [NSKeyValueObservation] = []

    /// Public because `RemotePreviewWebView.makeCoordinator()` is public API and its return
    /// type must be constructible; carries no configuration.
    public init() {}

    /// Makes `webView` the page that `navigation`'s commands act on.
    func connect(_ webView: WKWebView, to navigation: PreviewNavigationModel) {
        self.webView = webView
        self.navigation = navigation
        navigation.attach(self)
        // KVO-compliant and delivered on the main thread, as on the Mac (`PreviewModel`).
        historyObservations = [
            webView.observe(\.canGoBack, options: [.initial]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.reportHistory() }
            },
            webView.observe(\.canGoForward) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.reportHistory() }
            },
        ]
    }

    /// The web view is being taken down.
    func disconnect() {
        historyObservations = []
        navigation?.detach(self)
        navigation = nil
    }

    private func reportHistory() {
        guard let webView else { return }
        navigation?.historyChanged(
            in: self, canGoBack: webView.canGoBack, canGoForward: webView.canGoForward)
    }

    /// Loads the page again; when the first load never got as far as a page, starts it over.
    public func reload() {
        guard let webView else { return }
        if webView.url == nil, let loadedURL {
            webView.load(URLRequest(url: loadedURL))
        } else {
            webView.reload()
        }
    }

    public func goBack() { webView?.goBack() }

    public func goForward() { webView?.goForward() }
}
#endif
