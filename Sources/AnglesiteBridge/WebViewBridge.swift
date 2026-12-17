import Foundation
import WebKit
import AnglesiteCore
import AnglesiteBridgeCore

/// Bridges the WKWebView preview to the native edit pipeline.
///
/// Phase 4 step 1 shipped the WKWebView configuration tuned for previewing a local Astro dev
/// server; step 2 (#16) registered the JS → native script-message handler on that same
/// configuration. Since #1957 there is exactly one injected script — the block editor bundle
/// (`wysiwyg-engine/engine.js`, which also carries the always-on page bridge) — and one
/// script-message namespace, `wysiwyg`.
public enum WebViewBridge {
    /// The script-message namespace, shared with every platform adapter — see
    /// `WYSIWYGOpsDispatcher.scriptMessageNamespace`. Re-exported here so `AnglesiteApp`'s
    /// `PreviewView` can register/unregister its `WKScriptMessageHandler` from `updateNSView`
    /// without needing a direct `AnglesiteBridgeCore` package dependency.
    public static let scriptMessageNamespace = WYSIWYGOpsDispatcher.scriptMessageNamespace

    /// The 3D DOM exploder's script-message namespace (#1999) — see `DomExploderMessage`.
    /// Separate from `scriptMessageNamespace` so the exploder, a development aid, adds nothing to
    /// the block editor's own message schema.
    public static let domExploderMessageNamespace = DomExploderMessage.scriptMessageNamespace

    /// A `WKWebViewConfiguration` tuned for previewing a local Astro dev server. In Debug builds it
    /// uses a non-persistent data store so nothing is cached between launches (the dev server moves
    /// fast); in Release it uses the default store. When `handler` is provided it is registered on
    /// the user-content controller under the `wysiwyg` namespace — the JS → native channel for
    /// the block engine's ops protocol and the page bridge's reports (Siri visible elements,
    /// Component Editor canvas, Effects/experiment picks). The engine bundle
    /// (`wysiwyg-engine/engine.js`, built by `scripts/build-wysiwyg-engine.sh`) is injected via
    /// `WKUserScript` at `atDocumentEnd` when present; a missing bundle is non-fatal — the preview
    /// just loads without edit affordances. The configuration is also opted into the full inline
    /// Writing Tools experience (#91, see `enableWritingTools`) so Apple Intelligence's rewrite /
    /// proofread / tone / summarize popover is offered in editable text.
    ///
    /// `@MainActor` because every WebKit type touched here (`WKWebViewConfiguration`,
    /// `WKUserContentController`, `WKWebsiteDataStore`, `WKUserScript`) is main-actor isolated
    /// in modern SDKs. This matches the existing call sites: SwiftUI view bodies and the
    /// `WKScriptMessageHandler` delegate, both of which are already on the main actor.
    ///
    /// `domExploderHandler`, when provided, is registered under the `domExploder` namespace — the
    /// 3D DOM exploder's state and pick reports (#1999). Only the preview passes one.
    @MainActor
    public static func localDevConfiguration(
        handler: WKScriptMessageHandler? = nil,
        domExploderHandler: WKScriptMessageHandler? = nil,
        bundle: Bundle = .main
    ) -> WKWebViewConfiguration {
        localDevConfiguration(
            handler: handler, domExploderHandler: domExploderHandler, bundle: bundle,
            userContentController: WKUserContentController())
    }

    /// The same configuration, built around a given `WKUserContentController`. A test seam: the
    /// controller has no public way to list its handlers, and a `WKWebView` can't load a page
    /// under `swift test`, so tests pass a subclass that records each `add(_:name:)` (#2543
    /// review).
    @MainActor
    static func localDevConfiguration(
        handler: WKScriptMessageHandler?,
        domExploderHandler: WKScriptMessageHandler?,
        bundle: Bundle,
        userContentController: WKUserContentController
    ) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.userContentController = userContentController
        #if DEBUG
        config.websiteDataStore = .nonPersistent()
        #endif
        enableWritingTools(on: config)
        if let handler {
            config.userContentController.add(handler, name: scriptMessageNamespace)
        }
        if let domExploderHandler {
            config.userContentController.add(domExploderHandler, name: domExploderMessageNamespace)
        }
        if let script = makeEngineUserScript(in: bundle) {
            config.userContentController.addUserScript(script)
        }
        return config
    }

    /// Loads the bundled block-editor engine (built by `scripts/build-wysiwyg-engine.sh`) as a
    /// `WKUserScript`, or returns `nil` when the bundle hasn't been produced (e.g. `swift test`,
    /// or a build where the prebuild script was skipped). The lookup + read is shared with every
    /// platform adapter via `AnglesiteWysiwygEngineBundle`; only the `WKUserScript` wrapping is
    /// WKWebView-specific.
    @MainActor
    public static func makeEngineUserScript(in bundle: Bundle = .main) -> WKUserScript? {
        guard let source = AnglesiteWysiwygEngineBundle.source(in: bundle) else { return nil }
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    /// Reads `url` and wraps it as a `WKUserScript` at `atDocumentEnd`. Returns `nil` on read
    /// failure. Public so it's testable with a real file path independent of any `Bundle`.
    @MainActor
    public static func makeEngineUserScript(from url: URL) -> WKUserScript? {
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    /// Per-instance defaults that aren't expressible on the configuration. Opts the preview into
    /// Safari's Develop-menu inspection in all build configurations through public WebKit API.
    @MainActor
    public static func applyPreviewDefaults(to webView: WKWebView) {
        webView.isInspectable = true
    }

    /// The cookie name the in-container auth-proxy expects (design 2026-06-23 §4).
    public static let sessionTokenCookieName = "session_token"

    /// Injects the session token as an HttpOnly, Secure cookie into a `WKHTTPCookieStore` so the
    /// `WKWebView` carries it on every request (including WebSocket upgrades for HMR) to the
    /// tunneled auth-proxy. Call this before loading the preview URL.
    @MainActor
    public static func injectSessionToken(
        into cookieStore: WKHTTPCookieStore,
        token: SessionToken,
        for domain: String
    ) async {
        let properties: [HTTPCookiePropertyKey: Any] = [
            .name: sessionTokenCookieName,
            .value: token.value,
            .domain: domain,
            .path: "/",
            .secure: "TRUE",
            HTTPCookiePropertyKey("HttpOnly"): true,
        ]
        guard let cookie = HTTPCookie(properties: properties) else {
            assertionFailure("Failed to create session token cookie for domain \(domain)")
            return
        }
        await cookieStore.setCookie(cookie)
    }

    /// Opt the preview into the full inline Writing Tools experience (#91).
    ///
    /// Writing Tools is Apple Intelligence's on-device / Private Cloud Compute rewrite engine —
    /// rewrite, proofread, tone shift (friendly / professional / concise), and summarize, all with
    /// **zero** external API / LLM token cost. WebKit surfaces the system popover natively for
    /// *editable* web content (`contenteditable` / `<input>` / `<textarea>`): when the block
    /// editor's `RichTextEditor` (`JS/wysiwyg-engine/src/rich-text.ts`) promotes a text block to
    /// `contentEditable = "true"`, selecting text inside it offers the popover. The rewrite is
    /// applied **inline to the DOM**, so it flows back through the existing pipeline unchanged —
    /// the editor's `input`/`blur` handling captures the rewritten runs as an `editText` op and
    /// lands it through the sidecar as a single undoable commit. No new message type is needed.
    ///
    /// On macOS the behavior is a **configuration** property (`WKWebViewConfiguration`, settable
    /// before the web view is created), not a `WKWebView` instance property — `WKWebView` only
    /// exposes the read-only `isWritingToolsActive`. `.complete` selects the full inline experience;
    /// the WebKit default is `.limited` (a panel-only fallback), so this opt-in is required to get
    /// the inline popover. The setting is macOS-only for Anglesite's current WebKit usage, so the
    /// shared bridge gates it at compile time and leaves the future iOS `UIViewRepresentable`
    /// preview on WebKit's platform default. On a Mac without Apple Intelligence this is a safe
    /// no-op: WebKit simply never offers the affordance.
    @MainActor
    public static func enableWritingTools(on configuration: WKWebViewConfiguration) {
        #if os(macOS)
        configuration.writingToolsBehavior = .complete
        #endif
    }
}
