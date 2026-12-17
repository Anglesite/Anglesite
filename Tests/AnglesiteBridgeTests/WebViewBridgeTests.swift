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

    @Test("localDevConfiguration registers the DOM exploder handler under its own namespace (#1999)")
    func localDevConfigurationRegistersDomExploderHandler() {
        #expect(WebViewBridge.domExploderMessageNamespace == "domExploder")
        // A recording controller, because a remove-then-add check can't fail: removing a name that
        // was never added is a silent no-op (#2543 review).
        let controller = RecordingUserContentController()
        let handler = DomExploderScriptHandler()
        _ = WebViewBridge.localDevConfiguration(
            handler: nil, domExploderHandler: handler, bundle: .main, userContentController: controller)
        #expect(controller.registered.map(\.name) == ["domExploder"])
        #expect(controller.registered.first?.handler === handler)
    }

    @Test("localDevConfiguration leaves the DOM exploder handler out when none is given (#1999)")
    func localDevConfigurationOmitsDomExploderHandler() {
        // The Release gate: with the Debug Pane hidden the app passes no handler, so the page gets
        // no `domExploder` channel at all.
        let controller = RecordingUserContentController()
        _ = WebViewBridge.localDevConfiguration(
            handler: WYSIWYGScriptHandler(transport: nil), domExploderHandler: nil, bundle: .main,
            userContentController: controller)
        #expect(controller.registered.map(\.name) == [WebViewBridge.scriptMessageNamespace])
    }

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

/// Records every handler registered through `add(_:name:)`, which `WKUserContentController` has
/// no public way to list.
@MainActor
private final class RecordingUserContentController: WKUserContentController {
    private(set) var registered: [(name: String, handler: any WKScriptMessageHandler)] = []

    override func add(_ scriptMessageHandler: any WKScriptMessageHandler, name: String) {
        registered.append((name, scriptMessageHandler))
        super.add(scriptMessageHandler, name: name)
    }
}
