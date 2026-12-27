#if os(iOS)
import SwiftUI
import WebKit

/// iOS `WKWebView` preview shell for the remote-only runtime path (#71).
///
/// The caller owns the remote session and supplies the preview URL plus an optional
/// script handler. This wrapper deliberately does not know about local files, subprocesses,
/// local containers, or the macOS `AnglesiteCore` runtime graph.
@MainActor
public struct RemotePreviewWebView: UIViewRepresentable {
    /// `UIViewRepresentable` conformance: the represented view is the `WKWebView` itself.
    public typealias UIViewType = WKWebView

    /// The script-message name the injected engine bundle's page bridge posts to — must match
    /// `WYSIWYGOpsDispatcher.scriptMessageNamespace` on the macOS side (the single namespace
    /// since #1957).
    public static let defaultScriptMessageNamespace = "wysiwyg"

    private let url: URL
    private let scriptHandler: WKScriptMessageHandler?
    private let scriptMessageNamespace: String
    private let makeConfiguration: (() -> WKWebViewConfiguration)?
    private let prepareBeforeLoad: ((WKWebView) async -> Void)?
    private let configureWebView: (WKWebView) -> Void
    private let navigation: PreviewNavigationModel?

    /// Simple variant: the wrapper builds a default `WKWebViewConfiguration`, registering
    /// `scriptHandler` (if any) under `scriptMessageNamespace`. Use the `makeConfiguration:`
    /// variant when the caller needs to own the whole configuration or do async pre-load work.
    public init(
        url: URL,
        scriptHandler: WKScriptMessageHandler? = nil,
        scriptMessageNamespace: String = Self.defaultScriptMessageNamespace,
        configureWebView: @escaping (WKWebView) -> Void = { _ in }
    ) {
        self.url = url
        self.scriptHandler = scriptHandler
        self.scriptMessageNamespace = scriptMessageNamespace
        self.makeConfiguration = nil
        self.prepareBeforeLoad = nil
        self.configureWebView = configureWebView
        self.navigation = nil
    }

    /// Caller-owned configuration variant: the session shell builds the full
    /// `WKWebViewConfiguration` itself (script handler, engine user script) and can await
    /// `prepareBeforeLoad` — e.g. injecting the session-token cookie so the auth-proxy sees it
    /// on the very first request — before the preview URL is loaded. With `navigation`, the
    /// session's Reload, Back, and Forward act on this web view while it is on screen (#1435).
    public init(
        url: URL,
        makeConfiguration: @escaping () -> WKWebViewConfiguration,
        prepareBeforeLoad: ((WKWebView) async -> Void)? = nil,
        navigation: PreviewNavigationModel? = nil,
        configureWebView: @escaping (WKWebView) -> Void = { _ in }
    ) {
        self.url = url
        self.scriptHandler = nil
        self.scriptMessageNamespace = Self.defaultScriptMessageNamespace
        self.makeConfiguration = makeConfiguration
        self.prepareBeforeLoad = prepareBeforeLoad
        self.configureWebView = configureWebView
        self.navigation = navigation
    }

    /// Builds the web view and kicks off the first load. When `prepareBeforeLoad` is set, the
    /// load is deferred until it completes (async cookie-store writes must land before the first
    /// request); `WKWebView` tolerates `load` arriving a beat after creation.
    public func makeUIView(context: Context) -> WKWebView {
        let configuration: WKWebViewConfiguration
        if let makeConfiguration {
            configuration = makeConfiguration()
        } else {
            configuration = WKWebViewConfiguration()
            if let scriptHandler {
                configuration.userContentController.add(scriptHandler, name: scriptMessageNamespace)
            }
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isInspectable = true
        configureWebView(webView)
        context.coordinator.loadedURL = url
        if let navigation {
            // After this update pass: SwiftUI builds the view while it evaluates a body, and the
            // model feeds other bodies.
            let coordinator = context.coordinator
            Task { @MainActor in coordinator.connect(webView, to: navigation) }
        }
        if let prepareBeforeLoad {
            // Await the pre-load work (async cookie-store writes) before the first request;
            // `WKWebView` tolerates `load` arriving a beat after creation.
            let target = url
            Task { @MainActor in
                await prepareBeforeLoad(webView)
                webView.load(URLRequest(url: target))
            }
        } else {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    /// Reloads only when `url` actually changed, using the coordinator's `loadedURL` as the
    /// dedupe marker — SwiftUI calls this on every unrelated state change, and an unconditional
    /// `load` would interrupt the page mid-render.
    public func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        webView.load(URLRequest(url: url))
    }

    /// Lets go of the session's navigation model, so Back and Forward don't stay enabled for a web
    /// view that is gone. After the update pass, for the same reason as in `makeUIView`.
    public static func dismantleUIView(_ webView: WKWebView, coordinator: RemotePreviewWebViewCoordinator) {
        Task { @MainActor in coordinator.disconnect() }
    }

    /// `UIViewRepresentable` conformance; see ``RemotePreviewWebViewCoordinator``.
    public func makeCoordinator() -> RemotePreviewWebViewCoordinator {
        RemotePreviewWebViewCoordinator()
    }
}
#endif
