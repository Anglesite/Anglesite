import SwiftUI
import AppKit
import UniformTypeIdentifiers
import WebKit
import AppIntents
import AnglesiteBridge
import AnglesiteBridgeCore
import AnglesiteCore
import AnglesiteIntents

/// SwiftUI wrapper around a `WKWebView` showing the live Astro dev server.
///
/// `url` is owned by the caller (a `PreviewModel` driven by a `SiteRuntime`). When it changes —
/// e.g. a supervised dev-server restart rebinds a new port — the web view reloads from the new URL.
///
/// `router` is the `EditRouter` a file dropped onto an `<img>` on the live page is applied
/// through (the block editor's `replace-image` bridge message, #1957). In production it's the
/// `MCPApplyEditRouter` from `PreviewModel`, wrapping the session's `MCPClient`; tests can
/// substitute any `EditRouter`.
///
/// `annotationProvider` is the per-window `PreviewAnnotationProvider` (Siri AI Phase B). When
/// supplied, the script handler routes `anglesite:visible-elements` messages into it, and the
/// WKWebView gets an `appEntityUIElementProvider` so AppKit's hit-test resolves visible regions
/// to live entities. Nil → those features are inert.
///
/// One `WYSIWYGScriptHandler` is registered under the single `wysiwyg` namespace for the web
/// view's whole life (#1957): the page bridge — Siri reports, Effects/experiment picks — posts
/// there whether or not a block canvas is mounted, so the handler can't come and go with edit
/// mode the way it used to. What *does* change with edit mode is the transport behind it: see
/// `wysiwygTransport`.
struct PreviewView: NSViewRepresentable {
    let url: URL
    let router: EditRouter
    let annotationProvider: PreviewAnnotationProvider?

    /// The mounted WYSIWYG canvas controller (#1225), or `nil` when edit mode is off. The
    /// registered `WYSIWYGScriptHandler` wraps it — `WYSIWYGCanvasController` forwards to its
    /// own transport, so no separate transport type is needed here — and `updateNSView` swaps
    /// the handler for one wrapping the new controller (or none) whenever this changes.
    /// `PreviewModel.wysiwygCanvas` is the source of truth; `SiteWindow.previewPane(for:)`
    /// passes it straight through.
    var wysiwygTransport: (any WYSIWYGHostTransport)?

    /// The open site's id, source directory, and a conventions provider — needed to build a
    /// `WritingHelpAssisting` call's `AssistantContext` and brand-voice preamble (#1227 PR 2).
    /// `nil` outside edit mode exactly like `wysiwygTransport`, since writing help is a
    /// WYSIWYG-canvas-only feature. `conventions` is a deferred lookup rather than a resolved
    /// `ProjectConventions?` because `ProjectConventionsEngine` is an actor (same constraint PR 1's
    /// alt-text path hit) — it's awaited fresh on each writing-help request instead of being
    /// snapshotted at `PreviewView` construction time, which would require an `async` view builder.
    var writingHelpSiteContext: (siteID: String, siteDirectory: URL, conventions: @Sendable () async -> ProjectConventions?)?

    /// Called with a decoded `anglesite:pick-placement` message when the owner clicks an element
    /// in the live preview while the Effects gallery's click-to-place mode is armed (#768).
    /// Forwarded straight into the script handler's `onPlacementPick` — see
    /// `WYSIWYGOpsDispatcher.Handlers`. Defaults to a no-op for callers (e.g. tests) that don't
    /// need it.
    var onPlacementPick: WYSIWYGOpsDispatcher.PlacementPickHandler = { _ in }

    /// Called with a decoded `anglesite:pick-goal-element` message when the owner clicks an
    /// element in the live preview while the experiment configure step's goal picker is armed
    /// (#1518). Forwarded straight into the script handler's `onGoalElementPick` — see
    /// `WYSIWYGOpsDispatcher.Handlers`. Defaults to a no-op for callers (e.g. tests) that don't
    /// need it.
    var onGoalElementPick: WYSIWYGOpsDispatcher.GoalElementPickHandler = { _ in }

    /// Called every time a navigation finishes in the preview — an HMR reload, a route change, ⌘R
    /// — with the URL the web view landed on. The page bridge's placement-pick mode is
    /// closure-local JS state that a real navigation wipes (the `WKUserScript` re-runs and comes
    /// back inactive), so anything holding "we're waiting for a placement click" on the native
    /// side has to hear about it or it waits forever on a listener that no longer exists (#768
    /// final review, Finding 8). The URL is what lets `SiteWindowModel.syncEditMode(afterNavigationTo:)`
    /// keep the block canvas on the page actually being shown (#1957) — including a link the
    /// owner clicked *inside* the preview, which `PreviewModel.activeRoute` never learns about.
    var onPreviewNavigated: (URL?) -> Void = { _ in }

    /// Called every time a navigation in the preview fails, before or after it commits, or is
    /// cancelled. Defaults to a no-op.
    var onPreviewLoadFailed: (any Error) -> Void = { _ in }

    /// Called every time a navigation commits in the preview: the moment the old page, and all of
    /// its injected JS state, is thrown away. Unlike `onPreviewNavigated` this also fires for a
    /// navigation that commits and then fails (`didFail`), which never finishes. The 3D DOM
    /// exploder's open/closed mirror resets here (#1999, #2543 review). Defaults to a no-op.
    var onPreviewCommitted: () -> Void = {}

    /// Whether to register the 3D DOM exploder's `domExploder` message handler (#1999). Same gate
    /// as its View-menu item (`DebugPaneVisibility`): with the Debug Pane hidden, no menu item can
    /// open the exploder, so the page gets no channel to write lines into the Debug Pane log
    /// either (#2543 review). Read once in `makeNSView`, since it can't change while the app runs.
    var domExploderEnabled = false

    /// Called with each 3D DOM exploder `state` message (#1999): `true` when it opens, `false`
    /// when it closes, so View ▸ Explode DOM / Collapse DOM reads truthfully. The exploder's
    /// `domExploder` handler is registered for the web view's whole life, unlike edit mode's, and
    /// is built once in `makeNSView` — the closure should capture only things that outlive the
    /// web view (the owning `PreviewModel`). Defaults to a no-op.
    var onDomExploderStateChanged: @MainActor @Sendable (Bool) -> Void = { _ in }

    /// Called with the `WKWebView` once it's created, so the owning `PreviewModel` can hold a weak
    /// reference and drive the View-menu preview commands (reload/history/zoom).
    /// Defaults to a no-op for callers (e.g. tests) that don't need it.
    var onWebView: (WKWebView) -> Void = { _ in }

    /// Called with the `WKWebView` when SwiftUI tears this view down (`dismantleNSView`) — e.g. a
    /// dev-server restart or failure switches `previewPane` away from the `.ready` branch. The
    /// owning `PreviewModel` needs this explicit signal: its `webView` reference is weak, and ARC
    /// zeroing a weak var does NOT fire `didSet`, so without it the model's KVO-fed
    /// `canGoBack`/`canGoForward` mirrors would freeze at their last values (#546 review).
    /// Defaults to a no-op for callers that don't track the web view.
    var onWebViewDismantled: (WKWebView) -> Void = { _ in }

    /// DOM `clientX`/`clientY` (top-left origin) → AppKit view space (bottom-left origin, since
    /// `WKWebView` is non-flipped) for `NSMenu.popUp(positioning:at:in:)`. A pure function so it's
    /// testable without a real `WKWebView` (#1225 final-review fix wave, Finding 3).
    static func convertContextMenuPoint(_ domPoint: CGPoint, viewHeight: CGFloat) -> CGPoint {
        CGPoint(x: domPoint.x, y: viewHeight - domPoint.y)
    }

    func makeNSView(context: Context) -> WKWebView {
        // `wysiwygTransport` is always a `WYSIWYGCanvasController` in production
        // (`PreviewModel.wysiwygCanvas`'s concrete type); casting once here — rather than inside
        // the handler closure on every message — is what lets `updateNSView` below compare "is
        // this the same controller as last render" by plain reference identity.
        let wysiwygController = wysiwygTransport as? WYSIWYGCanvasController
        // `onContextMenu` needs the `WKWebView` to pop the menu up in (`NSMenu.popUp(positioning:at:in:)`),
        // but the handler has to exist before the web view does — it's part of the configuration
        // the web view is constructed from. Resolved the same way `onWebView`/`onWebViewDismantled`
        // resolve their own "needs the view, doesn't exist yet" problem below: a weak capture of
        // `context.coordinator`, whose `webView` is set immediately after construction.
        let handler = makeWYSIWYGHandler(for: wysiwygController, coordinator: context.coordinator)
        let configuration = WebViewBridge.localDevConfiguration(
            handler: handler,
            domExploderHandler: domExploderEnabled
                ? DomExploderScriptHandler(onStateChange: onDomExploderStateChanged) : nil)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.webView = webView
        context.coordinator.wysiwygController = wysiwygController
        WebViewBridge.applyPreviewDefaults(to: webView)
        if let annotationProvider {
            webView.appEntityUIElementProvider = { [weak annotationProvider] _, hitContext in
                guard let annotationProvider else { return [] }
                return annotationProvider.uiElements(for: hitContext)
            }
        }
        // The `WKNavigationDelegate` below is what actually mounts the JS engine once the page
        // (and thus the `WKUserScript` that defines `window.__anglesiteWysiwygMount`) has really
        // finished loading — see `Coordinator.webView(_:didFinish:)`'s doc comment (#1225
        // final-review round 2, Finding B). Assigning it before `load(_:)` below means it's live
        // for this very first navigation too, not just later ones.
        webView.navigationDelegate = context.coordinator
        context.coordinator.onNavigated = onPreviewNavigated
        context.coordinator.onCommitted = onPreviewCommitted
        context.coordinator.onLoadFailed = onPreviewLoadFailed
        webView.load(URLRequest(url: url))
        context.coordinator.loadedURL = url
        // Stashed on the coordinator because `dismantleNSView` is static — it has no access to
        // this instance's closures at teardown time.
        context.coordinator.onDismantle = onWebViewDismantled
        onWebView(webView)
        return webView
    }

    /// Builds the one `WKScriptMessageHandler` this web view registers — wrapping `controller`
    /// (the mounted block engine's transport, or `nil` while edit mode is off) plus the page
    /// bridge's consumers, which don't depend on a canvas at all. Shared by `makeNSView` (initial
    /// registration) and `updateNSView` (re-registration on every edit-mode / page transition,
    /// #1225 final-review fix wave, Finding 6) so the two don't drift.
    private func makeWYSIWYGHandler(for controller: WYSIWYGCanvasController?, coordinator: Coordinator) -> WYSIWYGScriptHandler {
        let onVisibleElements: WYSIWYGOpsDispatcher.VisibleElementsHandler? = annotationProvider.map { provider in
            // `provider` is `@MainActor`, so the implicit hop happens at the `update(_:)` call.
            // Captured strongly: the handler is owned by the WKWebView, which is owned by
            // SwiftUI's NSViewRepresentable lifecycle; the provider is owned by SiteWindow's
            // `@State`, which outlives the WKWebView. The closure becomes unreachable when the
            // WKWebView is torn down, releasing the strong reference.
            { @Sendable report in await provider.update(report) }
        }
        let onMatchedStyles: WYSIWYGOpsDispatcher.MatchedStylesHandler? = controller.map { controller in
            { @Sendable [weak controller] report in await controller?.receive(report) }
        }
        let handlers = WYSIWYGOpsDispatcher.Handlers(
            writingHelp: writingHelpSiteContext.map { context in
                { @Sendable (text: String, instruction: String) async -> WritingHelpOutcome in
                    guard let assistant = WritingHelpAssistantFactory.makeDefault() else {
                        return .unavailable(ContentHelpDialogs.assistantUnavailable(feature: "Writing help"))
                    }
                    let businessType = SiteBusinessType.read(sourceDirectory: context.siteDirectory)
                    let conventions = await context.conventions()
                    let preamble = BrandVoiceGuidance.preamble(
                        conventions: conventions, businessType: businessType, sourceDirectory: context.siteDirectory)
                    let outcome = await assistant.rewrite(
                        text: text, instruction: instruction, preamble: preamble,
                        siteID: context.siteID, siteDirectory: context.siteDirectory)
                    if case .rewritten(let rewritten, _) = outcome {
                        PublicPhoneNumbers(sourceDirectory: context.siteDirectory).noteSuggestion(rewritten, for: text)
                    }
                    return outcome
                }
            },
            // #1957 parity: a file dropped onto an `<img>` on the live page replaces it through the
            // same registered router (and so the same sidecar `replace-image-src` path, alt-text
            // post-processing, and chat edit row) the overlay's `anglesite:apply-edit` used.
            // The page shows the reply's `message` in a toast, so a failure is rewritten into
            // owner copy first; the technical text goes to the Debug pane (#2292). Unlike the
            // Component Editor, a cancel is not silent here: the page has already put the old
            // image back, and the toast is the only sign of why.
            imageReplace: { [router] message in
                let reply = await router.apply(message)
                guard reply.failureKind != nil else { return reply }
                let failure = EditFailureCopy.failure(reply, subject: .page)
                if let detail = failure.detail {
                    await LogCenter.shared.append(
                        source: "image-drop", level: .error, text: "replacing the image failed: \(detail)")
                }
                return reply.replacingMessage(failure.summary)
            },
            onVisibleElements: onVisibleElements,
            onMatchedStyles: onMatchedStyles,
            onPlacementPick: onPlacementPick,
            onGoalElementPick: onGoalElementPick
        )
        guard let controller else {
            // No canvas: the page bridge's consumers above are the whole job.
            return WYSIWYGScriptHandler(transport: nil, handlers: handlers)
        }
        return WYSIWYGScriptHandler(
            transport: controller,
            handlers: handlers,
            onContextMenu: { [weak coordinator] blockId, point in
                Task { @MainActor in
                    guard let webView = coordinator?.webView else { return }
                    let menu = WYSIWYGBlockContextMenu.build(for: blockId, controller: controller)
                    // `point` is the DOM `contextmenu` event's `clientX`/`clientY` (top-left origin);
                    // `WKWebView` is a non-flipped AppKit view (bottom-left origin), so popping the
                    // menu up at the raw DOM point mirrors it vertically — near the top of the page it
                    // appeared near the bottom of the view (#1225 final-review fix wave, Finding 3).
                    let converted = Self.convertContextMenuPoint(point, viewHeight: webView.bounds.height)
                    menu.popUp(positioning: nil, at: converted, in: webView)
                }
            },
            // Each `selection-changed` bridge message is handled by its own unstructured `Task`
            // (`WYSIWYGScriptHandler`), with no ordering guarantee relative to other such messages —
            // compounded here by this closure's own additional `Task` hop to `MainActor`. Under rapid
            // arrow-key auto-repeat this could theoretically let two in-flight messages complete out
            // of order, briefly landing `selectedBlockId` on a stale block until the next
            // selection-changed message corrects it. Accepted for now per the #1589 final review — a
            // real fix needs a sequencing mechanism (e.g. a monotonic version counter) across the
            // JS↔native bridge, which is out of scope for this fix wave.
            onSelectionChanged: { [weak controller] blockId in
                Task { @MainActor in
                    controller?.selectedBlockId = blockId
                }
            },
            // Each message carries a revision, so the controller ignores one that comes late.
            onTextEditingChanged: { [weak controller] editing, revision in
                Task { @MainActor in
                    controller?.updateTextEditing(editing, revision: revision)
                }
            },
            // Each update carries a revision, so the presenter ignores one that comes late.
            onSlashMenu: { [weak controller] update in
                Task { @MainActor in
                    controller?.updateSlashMenu(update)
                }
            },
            onTextBar: { [weak controller] update in
                Task { @MainActor in
                    controller?.updateTextBar(update)
                }
            },
            onTextLayout: { [weak controller] update in
                Task { @MainActor in
                    controller?.updateTextLayout(update)
                }
            },
            onEditFormula: { [weak controller] blockId in
                Task { @MainActor in
                    if let blockId, controller?.model.blocks[blockId]?.componentName == SiteDrawing.componentName {
                        await controller?.editDrawing(blockId)
                    } else {
                        await controller?.editEquation(blockId)
                    }
                }
            },
            // `blockId` rides along with the request rather than trusting `controller
            // .selectedBlockId` to already have caught up: that's set by the separate
            // `selection-changed` message above, posted and dispatched independently (same
            // no-ordering-guarantee caveat that closure's own doc comment states) — a fast
            // select-then-Tab could otherwise land this request while the selection mirror is
            // still stale. Setting both here, in the same MainActor hop, keeps them consistent
            // regardless of which order the two messages' own `Task`s actually settle in.
            onFocusInspectorRequested: { [weak controller] direction, blockId in
                Task { @MainActor in
                    controller?.selectedBlockId = blockId
                    controller?.inspectorFocusRequest = direction
                }
            }
        )
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onDismantle = onWebViewDismantled
        context.coordinator.onNavigated = onPreviewNavigated
        context.coordinator.onCommitted = onPreviewCommitted
        context.coordinator.onLoadFailed = onPreviewLoadFailed

        // `makeNSView` only ever registers the handler / mounts the JS engine once, at
        // construction — a `PreviewView` whose `wysiwygTransport` flips from nil to non-nil (Site ▸
        // Edit Page toggled on against an already-built preview pane), non-nil to nil (toggled
        // off), or one controller to another (the canvas following a navigation to a different
        // page, #1957) re-renders through `updateNSView`, not `makeNSView`, since SwiftUI reuses
        // the existing `WKWebView` rather than tearing it down. Without this block the
        // handler/engine stayed permanently out of sync with `isEditModeEnabled` after the very
        // first toggle (#1225 final-review fix wave, Finding 6 — the mirror-image gap to Finding
        // 1's "never mounted at all"). Compared by reference identity via the coordinator's
        // stashed controller, matching `Coordinator`'s other stored-state pattern (`loadedURL`).
        // The handler is always replaced rather than removed: the page bridge keeps posting
        // Siri reports and pick results on the same namespace with no canvas mounted.
        let newController = wysiwygTransport as? WYSIWYGCanvasController
        if newController !== context.coordinator.wysiwygController {
            context.coordinator.wysiwygController?.unmountEngine()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: WebViewBridge.scriptMessageNamespace)
            context.coordinator.wysiwygController = newController
            let handler = makeWYSIWYGHandler(for: newController, coordinator: context.coordinator)
            webView.configuration.userContentController.add(handler, name: WebViewBridge.scriptMessageNamespace)
            newController?.mountEngine()
        }

        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        // `url` followed a link that the owner clicked in the page (`PreviewModel.follow(toRoute:)`).
        if let shown = webView.url, PreviewNavigation.isShowing(url, in: shown) { return }
        webView.load(URLRequest(url: url))
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.onDismantle?(webView)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// `@MainActor` + `Sendable`: every access happens on the main actor (SwiftUI calls
    /// `makeNSView`/`updateNSView`/`dismantleNSView` there), so the class is safe to conform
    /// directly rather than needing per-property isolation — same reasoning as
    /// `WYSIWYGCanvasController`'s implicit `WYSIWYGHostTransport: Sendable` conformance. Needed
    /// so `makeNSView`'s `onContextMenu` closure (a `@Sendable` parameter of `WYSIWYGScriptHandler`)
    /// can weakly capture `webView` below without the compiler rejecting the capture.
    ///
    /// Subclasses `NSObject` (rather than a plain Swift class) because `WKNavigationDelegate` is
    /// an `@objc` protocol — `WKWebView.navigationDelegate` requires its target to be an
    /// `NSObject`. `webView.navigationDelegate` holds it weakly; SwiftUI's own `Context` is what
    /// keeps this instance alive for the represented view's lifetime, same as every other
    /// `NSViewRepresentable.Coordinator`.
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, Sendable {
        var loadedURL: URL?
        var onDismantle: ((WKWebView) -> Void)?
        /// Set right after `WKWebView(frame:configuration:)` in `makeNSView`, so the
        /// `WYSIWYGScriptHandler`'s `onContextMenu` closure — built *before* the web view exists,
        /// since it's baked into the configuration the web view is constructed from — has
        /// somewhere to find it once a context-menu message actually arrives.
        weak var webView: WKWebView?
        /// The controller last registered/mounted against `webView` — `updateNSView` diffs this
        /// against the current `wysiwygTransport` (by reference identity) to detect an edit-mode
        /// on/off transition (#1225 final-review fix wave, Finding 6). Strong: unlike `webView`,
        /// nothing else on this side keeps the controller alive once edit mode is toggled off, and
        /// `updateNSView` needs it after `wysiwygTransport` has already gone `nil` in order to call
        /// `unmountEngine()`/`removeScriptMessageHandler(forName:)` on the right instance. Also
        /// what `webView(_:didFinish:)` below reads to decide whether a finished navigation should
        /// (re)mount the JS engine.
        var wysiwygController: WYSIWYGCanvasController?

        /// Mounts the JS engine once a navigation has actually finished — the single reliable
        /// mount point (#1225 final-review round 2, Finding B). Every other `mountEngine()` call
        /// site in this file/`SiteWindow.swift`/`PreviewModel.swift` fires synchronously right
        /// after `webView.load(...)` is dispatched, before the page (and the `atDocumentEnd`
        /// `WKUserScript` that defines `window.__anglesiteWysiwygMount`) has actually loaded — so
        /// those calls were silent no-ops except in the one case where the page was *already*
        /// fully loaded when the toggle happened (`PreviewModel.enterEditMode`'s own call,
        /// `updateNSView`'s edit-mode-transition call). This delegate method is what makes the
        /// *other* orderings work: the initial load (including when edit mode is already on
        /// because this whole `PreviewView`/`WKWebView` was just rebuilt, e.g. a dev-server
        /// restart mid-edit), and every later reload/navigation while edit mode stays on — a
        /// route change (`updateNSView`'s own `webView.load(...)` path) or ⌘R
        /// (`PreviewModel.reloadPreview()`) both silently killed the mounted JS engine before this
        /// fix, since a real navigation discards all page-injected JS state; only the native side's
        /// `isEditModeEnabled` kept reading "on".
        ///
        /// No-op when edit mode is currently off (`wysiwygController` nil) — same guard every
        /// other `mountEngine()` call site uses. Safe against the double-mount this could
        /// otherwise cause when a navigation-driven call races one of the toggle-transition call
        /// sites above (e.g. the page finishes loading in the same beat the owner toggles edit
        /// mode on): `mount.ts`'s `mount()` now disposes any already-mounted engine first, making
        /// repeat calls idempotent rather than stacking two live engine instances on one page.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            wysiwygController?.mountEngine()
            onNavigated?(webView.url)
        }

        /// Set from `makeNSView`/`updateNSView` (the represented view's `onPreviewNavigated`), so
        /// a finished navigation can tell the native side that all page-injected JS state — the
        /// page bridge's placement-pick mode included — has just been discarded, and which URL
        /// the web view now shows.
        var onNavigated: ((URL?) -> Void)?

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            onLoadFailed?(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            onLoadFailed?(error)
        }

        /// Set from `makeNSView`/`updateNSView` (the represented view's `onPreviewLoadFailed`).
        var onLoadFailed: ((any Error) -> Void)?

        /// The old page is gone as soon as a navigation commits, even if it then fails and never
        /// finishes, so state that mirrors the old page's JS resets here, not in `didFinish`.
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            onCommitted?()
        }

        /// Set from `makeNSView`/`updateNSView` (the represented view's `onPreviewCommitted`).
        var onCommitted: (() -> Void)?
    }
}

/// Structural insertion target for a palette drop, decoded from the mounted engine's
/// `window.__anglesiteWysiwygMount.dropTargetAt` (Task 10) — matches its JS return shape.
struct WYSIWYGDropTargetPayload: Decodable, Equatable {
    let parentId: String
    let slot: String
    let index: Int
}

/// Why a drop on the canvas found no place to go (#2334). Each case keeps its technical reason
/// for the Debug pane and Show Details; `WYSIWYGDropFailure` turns it into owner copy.
enum WYSIWYGDropTargetFailure: Error, Equatable {
    /// The page couldn't be asked where the drop goes (the JavaScript call threw) — for example
    /// while the page is still loading.
    case pageUnreachable(String)
    /// The page answered, but has no block editor on it yet: `window.__anglesiteWysiwygMount` is
    /// missing, so the `?? null` in the query stringifies to `"null"`.
    case editorNotReady
    /// The editor answered with something that isn't an insertion target.
    case unreadableAnswer(String)

    /// The reason in technical terms, for the Debug pane and Show Details.
    var technicalDetail: String {
        switch self {
        case .pageUnreachable(let reason): "dropTargetAt evaluation failed: \(reason)"
        case .editorNotReady: "dropTargetAt returned null — no block editor mounted on the page"
        case .unreadableAnswer(let reason): "could not decode dropTargetAt payload: \(reason)"
        }
    }
}

/// Resolves a screen location to a structural insertion target via the mounted engine's
/// `dropTargetAt` (Task 10) — shared by every drop mechanism that lands on the canvas
/// (`performWYSIWYGPaletteDrop`'s palette-row drag, and Task 13's Finder/Photos `.onDrop`) so the
/// JS-evaluate-and-decode step isn't duplicated per call site.
///
/// Every failure is logged to `LogCenter` first (the plan's Global Constraints: "no silent
/// failure paths — every bridge rejection/drop logs") and returned as a reason, so the caller can
/// tell the owner the drop didn't work (#2334) instead of doing nothing.
@MainActor
func resolveWYSIWYGDropTarget(
    at location: CGPoint, webView: WKWebView, logCenter: LogCenter = .shared
) async -> Result<WYSIWYGDropTargetPayload, WYSIWYGDropTargetFailure> {
    await resolveWYSIWYGDropTarget(at: location, logCenter: logCenter) { script in
        try await webView.evaluateJavaScript(script)
    }
}

/// `resolveWYSIWYGDropTarget(at:webView:logCenter:)` with the JavaScript call passed in, so tests
/// can stand in for the page.
@MainActor
func resolveWYSIWYGDropTarget(
    at location: CGPoint, logCenter: LogCenter = .shared,
    evaluate: (String) async throws -> Any?
) async -> Result<WYSIWYGDropTargetPayload, WYSIWYGDropTargetFailure> {
    let script = "JSON.stringify(window.__anglesiteWysiwygMount?.dropTargetAt?.(\(location.x), \(location.y)) ?? null)"
    let failure: WYSIWYGDropTargetFailure
    do {
        let evaluated = try await evaluate(script)
        // `?? null` above means a page with no mounted engine stringifies to the literal "null" —
        // i.e. a drop landed on the preview before the page's block editor was there.
        if let json = evaluated as? String, json != "null", let data = json.data(using: .utf8) {
            do {
                return .success(try JSONDecoder().decode(WYSIWYGDropTargetPayload.self, from: data))
            } catch {
                failure = .unreadableAnswer("\(json): \(OwnerPhrasing.technicalDetail(for: error))")
            }
        } else {
            failure = .editorNotReady
        }
    } catch {
        failure = .pageUnreachable(OwnerPhrasing.technicalDetail(for: error))
    }
    await logCenter.append(
        source: WYSIWYGImageAssetIngestor.logSource, level: .error,
        text: "\(failure.technicalDetail) (at \(location.x), \(location.y))") // owner-error-text: not shown (Debug pane)
    return .failure(failure)
}

/// Resolves a palette drop's screen location to a structural insertion target via the mounted
/// engine's `dropTargetAt` (Task 10), then submits the resulting `insertBlock` — the WYSIWYG
/// analog of `ComponentEditorCanvasPane.performCanvasDrop`. A drop that finds no place, or whose
/// insert is refused, shows the owner a message on the canvas (#2334).
@MainActor
func performWYSIWYGPaletteDrop(
    payload: WYSIWYGPaletteDragPayload, location: CGPoint, webView: WKWebView,
    controller: WYSIWYGCanvasController, logCenter: LogCenter = .shared
) async {
    await performWYSIWYGPaletteDrop(payload: payload, controller: controller, logCenter: logCenter) {
        await resolveWYSIWYGDropTarget(at: location, webView: webView, logCenter: logCenter)
    }
}

/// `performWYSIWYGPaletteDrop(payload:location:webView:controller:logCenter:)` with the target
/// lookup passed in, so tests can stand in for the page.
@MainActor
func performWYSIWYGPaletteDrop(
    payload: WYSIWYGPaletteDragPayload, controller: WYSIWYGCanvasController, logCenter: LogCenter = .shared,
    resolveTarget: () async -> Result<WYSIWYGDropTargetPayload, WYSIWYGDropTargetFailure>
) async {
    let target: WYSIWYGDropTargetPayload
    switch await resolveTarget() {
    case .success(let resolved):
        target = resolved
    case .failure(let reason):
        // `resolveWYSIWYGDropTarget` already logged *why*; this records what was lost with it, so
        // the debug pane names the block the owner was trying to add rather than only the failure.
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .warn,
            text: "palette drop of \(payload.id) discarded — no insertion target")
        controller.reportDropFailure(WYSIWYGDropFailure.noPlace(reason, subject: .block))
        return
    }
    // Only a palette of another site's window has a block that isn't in this list.
    guard let entry = controller.blockPalette.first(where: { $0.id == payload.id }) else {
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .error,
            text: "palette drop of \(payload.id) was refused: this site has no such block")
        controller.reportDropFailure(WYSIWYGDropFailure.refused(reason: .invalidTarget, message: nil, subject: .block))
        return
    }
    if entry.id == WYSIWYGSlashMenuItems.equationID {
        return await controller.editEquation(at: .init(parentId: target.parentId, slot: target.slot, index: target.index), logCenter: logCenter)
    }
    if entry.componentName == SiteDrawing.componentName {
        return await controller.addDrawing(at: .init(parentId: target.parentId, slot: target.slot, index: target.index), logCenter: logCenter)
    }
    let result = await controller.insertBlock(
        entry.item.block, at: .init(parentId: target.parentId, slot: target.slot, index: target.index))
    switch result {
    case .applied:
        controller.dismissDropFailure()
    case .rejected(let reason, let message, _):
        await logCenter.append(
            source: WYSIWYGImageAssetIngestor.logSource, level: .error,
            text: "palette drop of \(payload.id) was refused: \(reason.rawValue) — \(message ?? "no detail")")
        controller.reportDropFailure(WYSIWYGDropFailure.refused(reason: reason, message: message, subject: .block))
    }
}

/// Watches whether the preview `WKWebView` holds real AppKit keyboard focus, so
/// `PreviewModel.hasKeyboardFocus` (#1715), `WYSIWYGCanvasController.hasKeyboardFocus` (#1225 Task
/// 11), and `EditorFocusRegistry`'s `.wysiwygCanvas` case (added inert in Task 10 —
/// `FormatCommands`/`EditMenuSkeletonCommands` already read it, nothing wrote it until Task 11)
/// all reflect reality.
///
/// Mounted unconditionally (not just while `wysiwygCanvas` is non-nil): edit mode can toggle
/// on/off — and the canvas is replaced on every navigation to a different page (#1957) — while
/// this sentinel stays mounted for the pane's whole lifetime, so `wysiwygCanvas` is read fresh on
/// each focus change (not captured). Historically (#1715) the unconditional mount also covered
/// the retired overlay's canvas-less `contentEditable` quick-edit, whose focus a canvas-gated
/// sentinel missed — letting `SiteNavigatorView`'s ⌘⌫ delete the selected Navigator item out
/// from under someone typing in a title.
///
/// Scope note: like `SentinelView`'s existing contract, `focused` here means "the window's first
/// responder's visible rect lies inside the preview pane's frame" — ANY responder focus landing
/// there (e.g. clicking a plain link or video, not just a `contentEditable` quick-edit), not
/// narrowly "actively editing text". So `SiteNavigatorView`'s ⌘⌫ now goes inert whenever the
/// preview pane has any kind of focus, with nothing else picking up the keystroke in that case —
/// not just while text is actually being edited. Accepted as-is: it's the same "one focus-scoped
/// command" shape ⌘D Duplicate already uses (`WYSIWYGCanvasController.swift`,
/// `SiteWindow.navigatorSelectionActions(for:)`) — Delete belongs to whichever surface currently
/// holds focus, and the preview pane holding ANY focus, editable or not, is reason enough not to
/// have a sidebar shortcut reach past it and delete the Navigator's selection. It also isn't a new
/// imprecision this PR introduces: the pre-#1715 canvas-only sentinel had the exact same "any
/// responder in the pane" scope while edit mode was on — this widens the window it applies in
/// (always, not just during edit mode), not the check itself.
///
/// Reuses `SentinelView` (`MarkdownTextView.swift`) rather than re-deriving the same mechanism:
/// `PreviewView` wraps a raw `WKWebView` directly as its `NSViewRepresentable.NSViewType` (Task 8
/// mounted the canvas onto the existing preview pane, not a purpose-built SwiftUI-native host), so
/// a plain `.focused($binding)` has nothing AppKit-focusable of SwiftUI's own to bind to — the
/// same "raw AppKit view embedded via NSViewRepresentable" shape `SentinelView` was already built
/// to solve for `NativeTextViewWrapper` (see that file's header comment for why `.focused` /
/// documented `NSText` notifications were tried and dropped in favor of `NSWindow.firstResponder`
/// KVO + geometry containment). Placed as a `.background` on `PreviewView` in
/// `SiteWindow.previewPane(for:)` — sharing that exact frame is what makes the plain geometry
/// containment check correct without needing a `webView` reference here at all.
private struct PreviewFocusSentinel: NSViewRepresentable {
    let model: PreviewModel

    func makeNSView(context: Context) -> SentinelView {
        let view = SentinelView()
        view.onFocusChange = { [weak model] focused in
            guard let model else { return }
            model.hasKeyboardFocus = focused
            guard let canvas = model.wysiwygCanvas else { return }
            canvas.hasKeyboardFocus = focused
            let token = ObjectIdentifier(canvas)
            if focused {
                EditorFocusRegistry.shared.activate(.wysiwygCanvas(Weak(canvas)), token: token)
            } else {
                EditorFocusRegistry.shared.resign(token: token)
            }
        }
        return view
    }

    func updateNSView(_ nsView: SentinelView, context: Context) {}

    static func dismantleNSView(_ nsView: SentinelView, coordinator: ()) {
        nsView.prepareForRemoval()
    }
}

/// `SiteWindow.previewPane(for:)`'s hook for mounting `PreviewFocusSentinel` — kept here (rather
/// than exposing the private type directly) so the sentinel's implementation stays a
/// `PreviewView.swift`-local concern, mirroring `EditorFocusSentinel`'s privacy in
/// `MarkdownTextView.swift`.
extension View {
    @ViewBuilder
    func previewFocusTracking(_ model: PreviewModel) -> some View {
        background(PreviewFocusSentinel(model: model))
    }
}

// The page canvas's and the Navigator's own Edit ▸ Delete, Copy, Cut and Paste.
//
// Each modifier here stays attached whether `isActive` or not, and gets a `nil` action while it is
// off. Never write one as `if isActive { onDeleteCommand(…) } else { self }`: SwiftUI takes the two
// branches for two different views, so each change of `isActive` throws the modified view away and
// makes a new one. For the preview that is a new `WKWebView`, which loads the page again. A click
// in the page's text changes `isActive`, so every click ended the edit that it had just started.
extension View {
    /// `.onDeleteCommand` that acts only while `isActive` (#1423): the canvas's delete target
    /// (`SiteWindow.previewPane(for:)`) and the Navigator's (`SiteNavigatorView`) are gated on
    /// `WYSIWYGCanvasController.hasKeyboardFocus` and `PreviewModel.hasKeyboardFocus` (see
    /// `PreviewFocusSentinel` above, #1715), so at most one of the two has an action at a time.
    /// With two, Edit ▸ Delete sometimes ran the canvas's action for the Navigator's selection.
    ///
    /// `action` is optional (#1714), like SwiftUI's own: `nil` shows Edit ▸ Delete as disabled. So
    /// `isActive` says which surface owns the command (focus), and `nil` says that the current
    /// selection can't be deleted (`SiteNavigatorModel.deletableSelection()`).
    func onDeleteCommand(active isActive: Bool, perform action: (() -> Void)?) -> some View {
        onDeleteCommand(perform: isActive ? action : nil)
    }

    /// `.onCopyCommand` that acts only while `isActive` (#1588 Task 16): the canvas's block copy. A
    /// second `Commands`-level menu item would contend with AppKit's own Edit ▸ Copy.
    func onCopyCommand(active isActive: Bool, perform action: @escaping () -> [NSItemProvider]) -> some View {
        onCopyCommand(perform: isActive ? action : nil)
    }

    /// `.onCutCommand` that acts only while `isActive` (#2316): the canvas's block cut. A `nil`
    /// `action` shows Edit ▸ Cut as disabled, as for Delete.
    func onCutCommand(active isActive: Bool, perform action: (() -> [NSItemProvider])?) -> some View {
        onCutCommand(perform: isActive ? action : nil)
    }

    /// `.onPasteCommand` that acts only while `isActive` (#2316): the canvas's block paste. While it
    /// is off it takes no type at all, so the window's URL paste (#531) still gets its turn.
    /// `validator` is what a `nil` action is for the others: the pasteboard type alone can't tell a
    /// block of this site from one of another site.
    func onPasteCommand(
        active isActive: Bool, of supportedContentTypes: [UTType],
        validator: @escaping () -> Bool, perform action: @escaping () -> Void
    ) -> some View {
        onPasteCommand(
            of: isActive ? supportedContentTypes : [],
            validator: { _ in isActive && validator() ? true : nil },
            perform: { _ in action() })
    }
}
