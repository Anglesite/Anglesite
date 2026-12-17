import Testing
import Foundation
import WebKit
import AnglesiteCore
@testable import AnglesiteAppCore

/// The 3D DOM exploder's open/closed mirror on `PreviewModel` (#1999), which View ▸ Explode DOM /
/// Collapse DOM reads for its title.
@Suite("PreviewModel DOM exploder mirror (#1999)")
@MainActor
struct PreviewModelDomExploderTests {
    @Test("the mirror follows the page's state messages and starts closed")
    func followsStateMessages() {
        let model = PreviewModel(runtime: UnavailableSiteRuntime(reason: "test"))
        #expect(!model.isDomExploderOpen)
        model.domExploderStateChanged(open: true)
        #expect(model.isDomExploderOpen)
        model.domExploderStateChanged(open: false)
        #expect(!model.isDomExploderOpen)
    }

    @Test("a committed navigation resets the mirror, since the new page starts closed")
    func navigationResets() {
        let model = PreviewModel(runtime: UnavailableSiteRuntime(reason: "test"))
        model.domExploderStateChanged(open: true)
        model.previewDidCommitNavigation()
        #expect(!model.isDomExploderOpen)
    }

    @Test("detaching the web view resets the mirror")
    func detachResets() {
        let model = PreviewModel(runtime: UnavailableSiteRuntime(reason: "test"))
        let webView = WKWebView(frame: .zero)
        model.webView = webView
        model.domExploderStateChanged(open: true)
        model.detachWebView(webView)
        #expect(!model.isDomExploderOpen)
        #expect(!model.hasWebView)
    }

    @Test("toggling with no web view is a safe no-op")
    func toggleWithoutWebView() {
        let model = PreviewModel(runtime: UnavailableSiteRuntime(reason: "test"))
        model.toggleDomExploder()
        #expect(!model.isDomExploderOpen)
    }
}
