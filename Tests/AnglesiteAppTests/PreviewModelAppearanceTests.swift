import AppKit
import Testing
import WebKit
import AnglesiteCore
@testable import AnglesiteAppCore

/// The preview's System / Light / Dark choice (the toolbar's Preview Appearance item): it goes to
/// the web view's own appearance, which WebKit answers `prefers-color-scheme` from.
@Suite("PreviewModel light and dark preview")
@MainActor
struct PreviewModelAppearanceTests {
    private func makeModel() -> PreviewModel {
        PreviewModel(runtime: UnavailableSiteRuntime(reason: "test"))
    }

    @Test("a new window follows the Mac")
    func startsWithSystem() {
        let model = makeModel()
        let webView = WKWebView(frame: .zero)
        model.webView = webView
        #expect(model.appearance == .system)
        #expect(webView.appearance == nil)
    }

    @Test("a choice reaches the web view at once, and System hands it back to the Mac")
    func choiceReachesWebView() {
        let model = makeModel()
        let webView = WKWebView(frame: .zero)
        model.webView = webView

        model.appearance = .dark
        #expect(webView.appearance?.name == .darkAqua)
        #expect(webView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)

        model.appearance = .light
        #expect(webView.appearance?.name == .aqua)

        model.appearance = .system
        #expect(webView.appearance == nil)
    }

    @Test("a choice made before the preview is up, or before a restart, applies to the next web view")
    func choiceSurvivesNewWebView() {
        let model = makeModel()
        model.appearance = .dark
        let first = WKWebView(frame: .zero)
        model.webView = first
        #expect(first.appearance?.name == .darkAqua)

        model.detachWebView(first)
        let second = WKWebView(frame: .zero)
        model.webView = second
        #expect(second.appearance?.name == .darkAqua)
    }
}
