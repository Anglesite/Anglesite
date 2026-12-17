import Testing
import Foundation
import WebKit
@testable import AnglesiteBridge
import AnglesiteCore

/// `@MainActor` because `WebViewBridge.makeEngineUserScript` builds a `WKUserScript`, and WebKit
/// types must be created on the main thread. XCTest ran these on the main thread implicitly; Swift
/// Testing otherwise runs them on an arbitrary task.
@MainActor
struct WebViewBridgeTests {
    @Test("Make engine user script returns nil for missing file") func makeEngineUserScriptReturnsNilForMissingFile() {
        let missing = URL(fileURLWithPath: "/tmp/anglesite-engine-missing-\(UUID().uuidString).js")
        #expect(WebViewBridge.makeEngineUserScript(from: missing) == nil)
    }

    @Test("Make engine user script wraps file contents at document end") func makeEngineUserScriptWrapsFileContentsAtDocumentEnd() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("anglesite-engine-\(UUID().uuidString).js")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let source = "/* anglesite engine test fixture */\nwindow.__engineMarker = 1;"
        try source.write(to: tmp, atomically: true, encoding: .utf8)

        let script = try #require(
            WebViewBridge.makeEngineUserScript(from: tmp),
            "expected a user script when the file exists"
        )
        #expect(script.source == source)
        #expect(script.injectionTime == .atDocumentEnd)
        #expect(!script.isForMainFrameOnly)
    }

    @Test("Make engine user script in bundle returns nil for bundle without the engine") func makeEngineUserScriptInBundleReturnsNilForBundleWithoutEngine() {
        // The test runner's own bundle does not contain `wysiwyg-engine/engine.js`; it must report
        // that absence with `nil` rather than crashing.
        #expect(WebViewBridge.makeEngineUserScript(in: Bundle(for: BundleAnchor.self)) == nil)
    }

    @Test("localDevConfiguration registers the handler under the single wysiwyg namespace (#1957)")
    func localDevConfigurationRegistersWysiwygNamespace() {
        let handler = WYSIWYGScriptHandler(transport: nil)
        let config = WebViewBridge.localDevConfiguration(handler: handler)
        #expect(WebViewBridge.scriptMessageNamespace == "wysiwyg")
        // Registering a second handler under the same name throws an ObjC exception in WebKit,
        // so a successful re-add after removal is the observable proof the name was taken.
        config.userContentController.removeScriptMessageHandler(forName: WebViewBridge.scriptMessageNamespace)
        config.userContentController.add(handler, name: WebViewBridge.scriptMessageNamespace)
    }

    @Test("localDevConfiguration exposes the DOM exploder handler to page script (#1999)")
    func localDevConfigurationExposesDomExploderHandler() async throws {
        #expect(WebViewBridge.domExploderMessageNamespace == "domExploder")
        // A page only sees a handler that was really registered, so this fails if
        // `localDevConfiguration` drops the registration (#2543 review). A remove-then-add check
        // can't: removing a name that was never added is a silent no-op.
        let config = WebViewBridge.localDevConfiguration(domExploderHandler: DomExploderScriptHandler())
        #expect(try await PageProbe.evaluate(Self.domExploderProbe, in: config) == "function")
    }

    @Test("localDevConfiguration leaves the DOM exploder handler out when none is given (#1999)")
    func localDevConfigurationOmitsDomExploderHandler() async throws {
        // The Release gate: with the Debug Pane hidden the app passes no handler, and the page
        // must have no `domExploder` channel at all.
        let config = WebViewBridge.localDevConfiguration()
        #expect(try await PageProbe.evaluate(Self.domExploderProbe, in: config) == "undefined")
    }

    private static let domExploderProbe =
        "typeof window.webkit?.messageHandlers?.domExploder?.postMessage"

    @available(macOS 15.0, *)
    @Test("Enable Writing Tools opts the configuration into the complete behavior (#91)")
    func enableWritingToolsSetsCompleteBehavior() {
        let config = WKWebViewConfiguration()
        // A fresh configuration is `.default` (raw 0) — which WebKit treats as the panel-only
        // `.limited` experience. Confirm we move it to the full inline `.complete` experience.
        #expect(config.writingToolsBehavior != .complete)
        WebViewBridge.enableWritingTools(on: config)
        #expect(config.writingToolsBehavior == .complete)
    }

    @available(macOS 15.0, *)
    @Test("localDevConfiguration enables Writing Tools (#91)")
    func localDevConfigurationEnablesWritingTools() {
        let config = WebViewBridge.localDevConfiguration()
        #expect(config.writingToolsBehavior == .complete)
    }

    @Test("injectSessionToken sets an HttpOnly Secure cookie for the domain (#67)")
    func injectSessionTokenSetsCookie() async throws {
        let store = WKWebsiteDataStore.nonPersistent()
        let token = SessionToken(value: "deadbeef" + String(repeating: "0", count: 56))
        await WebViewBridge.injectSessionToken(into: store.httpCookieStore, token: token, for: "preview.trycloudflare.com")
        let cookies = await store.httpCookieStore.allCookies()
        let cookie = try #require(cookies.first { $0.name == WebViewBridge.sessionTokenCookieName })
        #expect(cookie.value == token.value)
        #expect(cookie.domain == "preview.trycloudflare.com")
        #expect(cookie.isSecure)
        #expect(cookie.isHTTPOnly)
        #expect(cookie.path == "/")
    }

    @Test("applyPreviewDefaults makes the web view inspectable in all build configurations")
    func applyPreviewDefaultsEnablesInspection() {
        let webView = WKWebView()
        WebViewBridge.applyPreviewDefaults(to: webView)
        #expect(webView.isInspectable)
    }
}

/// Anchors `Bundle(for:)` to the test bundle. Swift Testing suites are structs, so there's no
/// `XCTestCase` subclass to hand to `Bundle(for:)` — this class stands in for that.
private final class BundleAnchor {}

/// Loads a blank page in a `WKWebView` built from a configuration, then evaluates a script that
/// returns a string. Fails, rather than hanging the run, when WebKit never finishes the load.
@MainActor
private final class PageProbe: NSObject, WKNavigationDelegate {
    private var loaded: CheckedContinuation<Bool, Never>?

    struct LoadFailed: Error {}

    static func evaluate(_ script: String, in configuration: WKWebViewConfiguration) async throws -> String? {
        let probe = PageProbe()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = probe
        let didLoad = await withCheckedContinuation { continuation in
            probe.loaded = continuation
            webView.loadHTMLString("<!doctype html><title>probe</title>", baseURL: nil)
            Task { @MainActor [weak probe] in
                try? await Task.sleep(for: .seconds(30))
                probe?.finish(false)
            }
        }
        guard didLoad else { throw LoadFailed() }
        return try await webView.evaluateJavaScript(script) as? String
    }

    private func finish(_ didLoad: Bool) {
        loaded?.resume(returning: didLoad)
        loaded = nil
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in finish(true) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in finish(false) }
    }

    nonisolated func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        Task { @MainActor in finish(false) }
    }
}
