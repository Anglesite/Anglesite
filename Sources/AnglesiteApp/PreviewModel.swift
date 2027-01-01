import SwiftUI
import WebKit
import AnglesiteBridge
import AnglesiteBridgeCore
import AnglesiteCore

/// SwiftUI-facing wrapper over a `SiteRuntime` actor: mirrors the runtime's `SiteRuntimeState` into
/// an observable property and exposes `open(...)` / `close()` for the view layer.
///
/// Owns one `SiteRuntime`; opening a different site reuses it (the runtime tears down the previous
/// one first). For v1 multi-site each window will own its own `PreviewModel`.
@MainActor
@Observable
final class PreviewModel {
    private(set) var state: SiteRuntimeState = .idle
    /// The site this model was last asked to open, so the UI can show "preview of X" even while
    /// the runtime is still `.starting`.
    private(set) var openSiteID: String?

    /// The `Source/` directory of the last-opened site, kept so the Site ▸ Start/Restart Dev
    /// Server commands (#515) can re-launch the runtime without re-resolving the site. Cleared
    /// in `close()` alongside `openSiteID`.
    private(set) var openSiteDirectory: URL?

    /// True after Site ▸ Stop Dev Server: distinguishes an owner-stopped `.idle` (show the
    /// stopped pane with a Start button) from the transient pre-boot `.idle` (show the spinner).
    /// Cleared by every start path (`open`/`startDevServer`/`restartDevServer`).
    private(set) var devServerStoppedByUser = false

    /// Set by SiteWindowModel right before calling `open()` following an accepted
    /// dependency update (Task 9) — that boot will hit the slow `npm install` path
    /// instead of the instant hardlink path (the lockfile was just deleted), so the
    /// loading UI should say so rather than looking like the #502 stall. Cleared
    /// whenever `state` settles to `.ready` or `.failed`.
    var isUpdatingDependencies = false

    /// The page route the preview should show, set by `navigate(toRoute:)` (e.g. from
    /// `PreviewSiteIntent`), or by `follow(toRoute:)` when the owner goes to a page in the preview
    /// itself. `nil` means the site root. Persisted, not consumed, so a dev-server
    /// restart that rebinds the port re-derives the target against the new base URL.
    private(set) var activeRoute: String?

    private let runtime: any SiteRuntime

    /// The live preview `WKWebView`, registered by `PreviewView` when it's created and detached
    /// via `detachWebView(_:)` when SwiftUI dismantles it. Weak: SwiftUI's `NSViewRepresentable`
    /// owns the web view's lifetime; the model only borrows it for the preview navigation commands
    /// (#514: reload, back/forward, zoom). Setting it (re)installs the KVO mirrors for `canGoBack`/`canGoForward`
    /// and re-applies the persisted `zoomLevel` and `appearance`, so a web view recreated across a
    /// dev-server restart keeps the user's zoom and light/dark choice.
    ///
    /// The explicit detach path matters: ARC zeroing a weak var does NOT fire `didSet`, so
    /// relying on zeroing alone would leave the KVO mirrors frozen at their last values whenever
    /// the web view is torn down without a replacement (dev-server restart/failure switches
    /// `previewPane` off the `.ready` branch) — Back/Forward would stay enabled with no web view.
    weak var webView: WKWebView? {
        didSet {
            guard oldValue !== webView else { return }
            observeNavigationState()
            webView?.pageZoom = CGFloat(zoomLevel)
            webView?.appearance = appearance.nsAppearance
        }
    }

    /// Mirrors of `WKWebView.canGoBack`/`.canGoForward`, observable so the View-menu Back/Forward
    /// items enable/disable live. KVO-fed by `observeNavigationState()`; reset to false when the
    /// web view detaches (`detachWebView(_:)`) or is replaced.
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    /// The preview's page-zoom level (View ▸ Zoom In/Out/Actual Size, #514). Owned by the model —
    /// not read back from the web view — so it survives web-view recreation. Always one of
    /// `PreviewZoom.levels`.
    private(set) var zoomLevel: Double = PreviewZoom.actualSize

    /// Whether the preview shows the site in the Mac's mode, in light, or in dark. Owned by the
    /// model for the same reason as `zoomLevel`. It lives for the window only and touches nothing
    /// in the site, so it never counts as an edit and never starts a publish.
    var appearance: PreviewAppearance = .system {
        didSet { webView?.appearance = appearance.nsAppearance }
    }

    /// KVO tokens for the `canGoBack`/`canGoForward` mirrors; replaced whenever `webView` changes
    /// and cleared on `detachWebView(_:)`. Note the modern closure-based `observe(...)` token does
    /// NOT retain the observed object — it holds it weakly and auto-invalidates when the observed
    /// object deallocates (verified empirically on the Swift 6.4 toolchain), so a stale token here
    /// cannot keep a torn-down web view alive; clearing on detach is about resetting the mirrors,
    /// not about breaking a retain.
    private var webViewObservations: [NSKeyValueObservation] = []

    /// The `EditRouter` the preview's `WYSIWYGScriptHandler` applies page-originated edits through
    /// (a file dropped onto an `<img>`, #1957) and every in-app edit path shares.
    /// Wired to the runtime's `MCPClient` via a weak getter so the router doesn't outlive the
    /// model. If the MCP client isn't running (runtime not started yet, or graceful spawn
    /// failure), `MCPApplyEditRouter` returns `.failed("MCP not running")` per its existing shape.
    private(set) var editRouter: EditRouter

    /// The mounted WYSIWYG canvas controller (#1225), non-nil only while edit mode is active.
    /// Reuses the existing `.preview` `WKWebView` rather than a dedicated pane: `PreviewView`
    /// registers `WYSIWYGScriptHandler` against this controller (it forwards to
    /// `WYSIWYGHostTransport` itself, see the `WYSIWYGCanvasController` conformance) whenever it's
    /// non-nil. Constructed against a `SidecarWYSIWYGHostTransport` (#1222) seeded from a real
    /// `get_page_model` fetch in `enterEditMode`.
    private(set) var wysiwygCanvas: WYSIWYGCanvasController?

    /// Whether the Site ▸ Edit Page toggle is currently on. Equivalent to `wysiwygCanvas != nil`,
    /// exposed separately so callers don't have to spell out the nil check.
    var isEditModeEnabled: Bool { wysiwygCanvas != nil }

    /// Whether the owner wants the block canvas on the page — `true` by default, because the
    /// block editor is the site window's default state (#1957, decision D4): a site window opens
    /// ready to edit, not merely to look. Only Site ▸ Edit Page turning the canvas *off* flips
    /// this, and it stays off across navigations until the toggle turns it back on. Distinct
    /// from ``isEditModeEnabled``, which reports whether a canvas is actually mounted right now —
    /// `false` while a page model is still being fetched, or on a route that doesn't resolve to
    /// an editable `.astro` page.
    private(set) var isEditModeDesired = true

    /// The project-relative page path the current canvas was built for — what
    /// ``syncEditMode(toPath:)`` compares against, so a finished navigation to the same page (an
    /// HMR reload, ⌘R) keeps the existing canvas instead of rebuilding it, while a navigation to
    /// a different page replaces it. Kept here rather than read back from `wysiwygCanvas?.model
    /// .path` so the comparison is against what was *asked for*, independent of how the sidecar
    /// spells the path in its reply. `nil` while no canvas is mounted.
    private(set) var editModePath: String?

    /// The page that the preview shows, after its load finished. It differs from ``activeRoute`` when
    /// the owner followed a link in the page, and from ``editModePath`` while the canvas for the page
    /// is still on its way, or when the page can't be edited.
    struct ShownPage: Equatable {
        let route: String
        /// The page's file, relative to `Source/`, as `PageSourcePath` resolved it.
        let sourcePath: String
    }

    private(set) var shownPage: ShownPage?

    /// Called for each finished navigation, before the canvas follows it.
    func didShowPage(route: String, sourcePath: String) {
        let page = ShownPage(route: route, sourcePath: sourcePath)
        if shownPage != page { shownPage = page }
    }

    /// The window's `UndoManager`, forwarded from `SiteWindowModel.windowUndoManager` so a
    /// canvas built by ``syncEditMode(toPath:)`` — which fires from a navigation callback, with
    /// no menu action in the loop to pass one — still lands its edits on the undo stack. Weak +
    /// `@ObservationIgnored` for the same reason as its source: the window owns it and it isn't
    /// render state.
    @ObservationIgnored
    weak var windowUndoManager: UndoManager?

    /// Monotonic generation for ``enterEditMode(path:undoManager:)``'s async fetch: two
    /// navigations landing before the first page model arrives would otherwise let the *stale*
    /// fetch overwrite the newer canvas, so each entry bumps this and a result is dropped when
    /// a later entry has superseded it.
    private var editModeGeneration = 0

    /// The in-flight `GateContext.build` detached task from ``enterEditMode(path:undoManager:)``'s
    /// most recent call, exposed for testability without a real `Source/` tree large enough to
    /// make the race window observable by wall-clock timing alone. Setting this happens
    /// synchronously, immediately before the `await` of its `.value` — so a test polling for this
    /// to become non-`nil` is guaranteed to observe it exactly when `enterEditMode` has passed its
    /// first generation check and is about to suspend, which is the precise window the second
    /// generation check (see the fix below) has to defend.
    @ObservationIgnored
    private(set) var qualityGateBuildTaskForTesting: Task<GateContext, Never>?

    /// True while the preview `WKWebView` holds real AppKit keyboard focus, for ANY reason —
    /// the `wysiwygCanvas` block editor's text editing, or plain focus on a link or video (#1715).
    /// Kept separate from `wysiwygCanvas?.hasKeyboardFocus` because the canvas comes and goes
    /// (edit mode toggled off, or replaced on a navigation — #1957) while the pane keeps its
    /// focus; a canvas-only check let `SiteNavigatorView`'s ⌘⌫ delete the selected Navigator item
    /// out from under someone typing in the preview. Driven by `PreviewFocusSentinel`
    /// (`PreviewView.swift`), mounted unconditionally on `previewPane(for:)` rather than only while
    /// `wysiwygCanvas` exists.
    var hasKeyboardFocus = false

    /// The `Source/`-relative page file currently mounted in the WYSIWYG canvas, resolved against
    /// `openSiteDirectory` — `nil` outside edit mode, or before a site directory is known.
    /// `.navigationDocument` uses this (Task 18) so the window's proxy icon points at the specific
    /// page being edited rather than the whole package.
    var editingPageSourceURL: URL? {
        guard let canvas = wysiwygCanvas, let openSiteDirectory else { return nil }
        return openSiteDirectory.appendingPathComponent(canvas.model.path)
    }

    /// The edited page's own title while WYSIWYG edit mode is active — the last path component of
    /// `editingPageSourceURL` with its extension stripped, as a readable stand-in until a real
    /// page-title field exists on `BlockModel` (out of scope here; `BlockModel.path` is the only
    /// per-page identifier PR1 gave the model). `nil` outside edit mode, so `SiteWindow` falls
    /// back to the site's own name.
    var editingPageTitle: String? {
        guard let url = editingPageSourceURL else { return nil }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Site ▸ Edit Page toggle (#1225). Fetches the real page model from the sidecar's
    /// `get_page_model` tool and adapts it into the seed `BlockModel` (#1222) — the caller
    /// resolves `path` via `PageSourcePath.resolve(route:pages:)` since this model has no access
    /// to the site's scanned-pages graph (mirrors `SiteWindowModel.makeEffectPlacementController
    /// (path:)`'s identical resolution).
    ///
    /// A fetch failure (site not running, sidecar error, decode mismatch) is logged to
    /// `LogCenter` and the method returns without mounting a canvas — `wysiwygCanvas` stays `nil`
    /// and the Edit Page toggle simply doesn't turn on. No dedicated failure UI: this is the
    /// design's deliberate choice (plan's design decision 4) to keep the failure path visible only
    /// in the debug log, not a new user-facing affordance.
    ///
    /// Also mounts the JS engine (`WYSIWYGCanvasController.mountEngine()`) if this model's own
    /// `webView` is already live — the ordering where the user toggles edit mode against an
    /// already-`.ready`, already-loaded preview, which is the realistic path (the menu item that
    /// drives this is disabled until `hasWebView` is true). The other ordering — edit mode already
    /// on when the web view itself is (re)created, e.g. a dev-server restart — is covered by
    /// `PreviewView`'s `onWebView` callback (`SiteWindow.previewPane(for:)`) and `updateNSView`
    /// (Finding 6's teardown-symmetry fix) calling `mountEngine()` again once the new web view
    /// exists.
    ///
    /// `undoManager` seeds the freshly-built canvas's `undoCoordinator.undoManager` (#1225
    /// final-review round 2, Finding A). `PreviewModel` itself has no way to reach the window's
    /// `UndoManager` — `SiteWindowModel.windowUndoManager`'s `didSet` fan-out only fires when the
    /// environment value arrives/changes, which happens once, early (`SiteWindow`'s
    /// `.onChange(of: undoManager, initial: true)`), well before the owner has toggled edit mode
    /// on and this `wysiwygCanvas` exists to receive it. Without threading it through here, every
    /// canvas built by this method would keep a permanently-nil `undoManager` and
    /// `WYSIWYGUndoCoordinator.register(...)`'s `guard let undoManager else { return nil }` would
    /// silently drop every canvas edit off the undo stack. The caller
    /// (`PreviewNavigationCommands`'s Edit Page toggle) reads the current `SiteWindowModel
    /// .windowUndoManager` at the moment it flips the toggle on, so a later off→on cycle picks up
    /// whatever manager is current then too — not just the first entry.
    ///
    /// `path` is the project-relative `.astro` page path (e.g. `src/pages/index.astro`).
    func enterEditMode(path: String, undoManager: UndoManager?) async {
        editModeGeneration += 1
        let generation = editModeGeneration
        // Mirrors `open(site:)`'s own `pageModelClient` construction: a fresh lookup per call
        // rather than a value pinned at construction, so it keeps working across a dev-server
        // restart that swaps out `runtime`'s underlying MCP connection.
        let pageModelClient = PageModelClient(mcpClient: { [weak self] in await self?.runtime.mcpClient })
        let pageModel: PageModel
        do {
            pageModel = try await pageModelClient.fetch(path: path)
        } catch {
            await LogCenter.shared.append(
                source: "wysiwyg", level: .error,
                text: "enterEditMode: get_page_model failed for \(path): \(error)")
            return // canvas stays nil — the Edit Page toggle simply doesn't turn on (see plan's design decision 4)
        }
        // A newer entry (another navigation, or the toggle) won the race while this fetch was
        // in flight — its canvas is the one the owner is looking at; don't replace it.
        guard generation == editModeGeneration else { return }
        let seedModel = PageModelBlockAdapter.adapt(pageModel)
        // `pageModel.tree.id` is the model's real root-fragment id (e.g. "n0") — the transport
        // needs it up front to substitute for the app-side `rootParentID` sentinel on any
        // root-level insert/move (final-review Finding 1); see
        // `WYSIWYGOpTranslator.translate`'s `rootId` doc comment.
        let transport = SidecarWYSIWYGHostTransport(
            path: path, pageModelClient: pageModelClient, editRouter: editRouter, rootId: pageModel.tree.id,
            phoneNumbers: openSiteDirectory.map(PublicPhoneNumbers.init(sourceDirectory:)))
        let canvas = WYSIWYGCanvasController(
            initialModel: seedModel, transport: transport, manifest: await Self.loadBlockManifest(siteDirectory: openSiteDirectory),
            forms: await Self.loadForms(siteDirectory: openSiteDirectory))
        canvas.undoCoordinator.undoManager = undoManager
        canvas.siteID = openSiteID
        // Block Copy's source read (#2316), over the same live MCP connection as the page model.
        canvas.nodeSourceClient = ComponentModelClient(mcpClient: { [weak self] in await self?.runtime.mcpClient })
        canvas.mediaSiteDirectory = openSiteDirectory
        if let openSiteDirectory {
            // `GateContext.build` walks the whole `src/pages/**` tree and reads `global.css`
            // synchronously — real I/O this main-actor-isolated model shouldn't block on. Off-actor
            // in a detached Task, same reasoning as `WYSIWYGCanvasController.runQualityGates`.
            //
            // `qualityGateBuildTaskForTesting` is recorded *before* the `await` below, not after —
            // a test can poll for it to detect the exact instant this call suspends, which is the
            // window the second generation guard immediately below exists to close.
            let buildTask = Task.detached(priority: .utility) {
                GateContext.build(fromSourceDirectory: openSiteDirectory)
            }
            qualityGateBuildTaskForTesting = buildTask
            canvas.qualityGateContext = await buildTask.value
        }
        // A newer entry (another navigation, or the toggle turning edit mode off) could have
        // superseded this one while `GateContext.build` ran off-actor above — the check at the top
        // of this method only guards the *first* await (the `get_page_model` fetch), not this
        // second one. Without re-checking here, a stale `enterEditMode` call would silently
        // overwrite a newer canvas (or re-enable edit mode after the owner just turned it off) the
        // instant its own `GateContext.build` happened to finish. Every real, opened site takes
        // this path — only the fetch-failure and no-site-directory tests skip it.
        guard generation == editModeGeneration else { return }
        // Replacing a canvas for another page (a route change with the canvas on): the JS engine
        // for the old page is already gone with that page's navigation, and `PreviewView
        // .updateNSView` swaps the script-message handler when it sees the new controller, so
        // nothing else needs tearing down here.
        wysiwygCanvas = canvas
        editModePath = path
        if let webView {
            canvas.webView = webView
            canvas.mountEngine()
        }
        // One analysis pass against the seed model, after the engine is mounted so the push has
        // something to land in: without it the first chips only appear once the owner makes an
        // edit, so a page that already has issues opens looking clean.
        await canvas.runQualityGates(model: seedModel)
    }

    /// The owner's forms (#2946); none when the file can't be read, which Website ▸ Forms… explains.
    private static func loadForms(siteDirectory: URL?) async -> [SiteForm] {
        guard let siteDirectory else { return [] }
        return await Task.detached(priority: .userInitiated) {
            (try? SiteFormsStore(sourceDirectory: siteDirectory).load()) ?? []
        }.value
    }

    /// The site's own list of blocks (#2831), read off the main actor. A file that can't be read is
    /// logged, and the owner still has the text blocks and pictures.
    private static func loadBlockManifest(siteDirectory: URL?) async -> BlockManifest {
        guard let siteDirectory else { return BlockManifest(blocks: []) }
        do {
            return try await Task.detached(priority: .userInitiated) {
                try BlockManifest.load(siteDirectory: siteDirectory)
            }.value
        } catch {
            await LogCenter.shared.append(
                source: "wysiwyg", level: .warn, text: "couldn't read \(BlockManifest.fileName): \(error)")
            return BlockManifest(blocks: [])
        }
    }

    /// Site ▸ Edit Page toggle-off: unmounts the JS engine (best-effort — a no-op if the web view
    /// has already gone away) and tears down the mounted canvas controller so `PreviewView` stops
    /// registering the WYSIWYG ops handler on the next render. Doesn't touch
    /// ``isEditModeDesired`` — that's the toggle's own job (``setEditMode(enabled:path:)``); this
    /// is also what a runtime teardown calls, and a dev-server restart shouldn't flip the
    /// owner's preference.
    func exitEditMode() {
        editModeGeneration += 1 // drops any in-flight `enterEditMode` fetch on the floor
        wysiwygCanvas?.unmountEngine()
        wysiwygCanvas = nil
        editModePath = nil
    }

    /// Site ▸ Edit Page toggle (#1957): records the owner's preference in ``isEditModeDesired``
    /// and mounts or tears down the canvas for `path` accordingly. `undoManager` (the window's,
    /// read fresh by the caller) also becomes ``windowUndoManager`` so later navigation-driven
    /// mounts inherit it.
    func setEditMode(enabled: Bool, path: String, undoManager: UndoManager?) async {
        isEditModeDesired = enabled
        if let undoManager { windowUndoManager = undoManager }
        if enabled {
            await enterEditMode(path: path, undoManager: undoManager ?? windowUndoManager)
        } else {
            exitEditMode()
        }
    }

    /// Keeps the block canvas on the page the preview actually shows (#1957: the canvas is the
    /// window's default state, so it has to follow the owner around rather than wait for a menu
    /// toggle). Called by `SiteWindowModel.syncEditMode(afterNavigationTo:)` from `PreviewView`'s
    /// finished-navigation callback with the route's resolved `.astro` path:
    ///
    /// - canvas off by preference (``isEditModeDesired`` false) → nothing;
    /// - a canvas already mounted for `path` → keep it (an HMR reload or ⌘R of the same page —
    ///   `PreviewView.Coordinator.webView(_:didFinish:)` remounts the JS engine on its own), and
    ///   ``WYSIWYGCanvasController/refreshFromSource(stillCurrent:)`` it: the reload may be the dev
    ///   server answering a change made outside the canvas, which leaves that remount's model stale
    ///   (#2215);
    /// - otherwise → ``enterEditMode(path:undoManager:)`` with ``windowUndoManager``, which
    ///   replaces any canvas for a *different* page or builds the first one.
    ///
    /// A route that doesn't resolve to a fetchable page (the sidecar rejects `get_page_model`)
    /// leaves the canvas off for that page — logged by `enterEditMode`, not surfaced — and the
    /// next navigation tries again.
    func syncEditMode(toPath path: String) async {
        guard isEditModeDesired else { return }
        if editModePath == path, let canvas = wysiwygCanvas {
            // Only while this canvas is still the one on screen for `path`: a navigation that lands
            // while the fetch is out replaces it, and its stale result must not reach the new page.
            await canvas.refreshFromSource { wysiwygCanvas === canvas && editModePath == path }
            return
        }
        await enterEditMode(path: path, undoManager: windowUndoManager)
    }

    /// `contentGraph` is the app-lifetime `SiteContentGraph` (held by `AppDelegate`); it's threaded
    /// into the live runtime factory so opening this site populates the shared graph (A.8,
    /// #142). Tests can inject an explicit `runtime` and leave the graph `nil`.
    convenience init(
        contentGraph: SiteContentGraph? = nil,
        knowledgeIndex: SiteKnowledgeIndex? = nil,
        semanticRanker: SemanticRanker? = nil,
        conventionsEngine: ProjectConventionsEngine? = nil,
        runtimeFactory: any SiteRuntimeFactory
    ) {
        self.init(runtime: runtimeFactory.makeRuntime(
            contentGraph: contentGraph,
            knowledgeIndex: knowledgeIndex,
            semanticRanker: semanticRanker,
            conventionsEngine: conventionsEngine
        ))
    }

    init(runtime: any SiteRuntime, openSiteDirectory: URL? = nil) {
        self.runtime = runtime
        self.openSiteDirectory = openSiteDirectory
        self.editRouter = MCPApplyEditRouter(
            mcpClient: { [weak runtime] in
                // `runtime` is the actor instance; reading `mcpClient` hops onto the actor.
                await runtime?.mcpClient
            },
            persistEdit: Self.editPersister(for: runtime)
        )
        // Mirror runtime state into `state`. `[weak self]` so the model can still be freed; the
        // stream itself outlives a freed model (one PreviewModel per window today, so it's moot).
        Task { @MainActor [weak self] in
            for await newState in await runtime.observe() {
                self?.state = newState
                // Any transition acknowledges the last dispatched dev-server command — every
                // accepted start/stop produces at least one (see `devServerCommandInFlight`).
                self?.devServerCommandInFlight = false
                self?.runPendingDevServerRestartIfReady()
                switch newState {
                case .ready, .failed:
                    self?.isUpdatingDependencies = false
                case .idle, .starting:
                    break
                }
            }
        }
    }

    /// Re-build the edit router with an observer attached. Called by `SiteWindow.loadAndStart`
    /// after `ChatModel` is constructed, so each successful `apply_edit` reply also fires
    /// `ChatModel.recordEdit(_:)` — surfacing the edit as an `.edit` row in the chat panel.
    ///
    /// Subsequent calls replace the prior observer (the router is fully reconstructed each time
    /// with the same `mcpClient` getter; `MCPApplyEditRouter` is a struct so this is cheap). The
    /// new router is re-registered in `EditRouterRegistry.shared` so `EditContentIntent`
    /// (B.5 / #149) routes through the same observer-equipped instance — otherwise the chat
    /// panel would miss Siri-driven edits.
    /// `postProcess` (optional) runs after each successful edit — wired by `SiteWindow` to
    /// `AltTextGenerator` so an image drop auto-generates and applies alt text (C.7 / #157).
    func setEditObserver(
        _ onEdit: @escaping MCPApplyEditRouter.EditObserver,
        postProcess: MCPApplyEditRouter.PostProcessor? = nil
    ) {
        self.editRouter = MCPApplyEditRouter(
            mcpClient: { [weak self] in
                guard let self else { return nil }
                return await self.runtime.mcpClient
            },
            onEdit: onEdit,
            persistEdit: Self.editPersister(for: runtime),
            postProcess: postProcess
        )
        if let siteID = openSiteID {
            let current = self.editRouter
            Task { await EditRouterRegistry.shared.register(current, for: siteID) }
        }
    }

    /// Local container edits happen in a hydrated clone. Their commit must be handed back to the
    /// host repo before the bridge acknowledges success. Other runtime types retain their own
    /// persistence semantics, so the hook is intentionally absent for them — reached via
    /// `containerCapability` (#823) rather than an `as? LocalContainerSiteRuntime` downcast.
    /// `internal` (not `private`) so `PreviewModelContainerCapabilityTests` can exercise the
    /// persister closure directly without a live MCP round trip (#1422).
    static func editPersister(for runtime: any SiteRuntime) -> MCPApplyEditRouter.EditPersister? {
        guard let capability = runtime.containerCapability else { return nil }
        return { [weak capability] reply in
            guard let capability else { throw SiteRuntimePersistenceError.runtimeNotRunning }
            // Always call through, even with a nil `reply.commit` — `persistEdit` itself throws
            // `.missingOrInvalidCommit` for that case (#1422). A short-circuit here used to
            // swallow that throw and report success while silently dropping the edit: the guest
            // preview showed the change, but nothing landed in host `Source/` and no error
            // reached the owner. Let `MCPApplyEditRouter.apply` catch the throw and downgrade the
            // reply to `.failed` instead.
            try await capability.persistEdit(commit: reply.commit)
        }
    }

    func open(site: CurrentSite) {
        let siteID = site.id
        let siteDirectory = site.sourceDirectory
        openSiteID = siteID
        openSiteDirectory = siteDirectory
        devServerStoppedByUser = false
        // `open` dispatches a boot just like the menu commands do, and `siteOpenForDevServer`
        // just became true while `state` may still read `.idle` — without this, Site ▸ Start
        // would be enabled during the dispatch gap and could race the opening boot.
        let token = markDevServerCommandInFlight()
        let router = self.editRouter
        // `PageModelClient` mirrors `editRouter`'s `mcpClient` getter — a fresh lookup per call
        // rather than a value pinned at construction, so it keeps working across a dev-server
        // restart that swaps out `runtime`'s underlying MCP connection.
        let pageModelClient = PageModelClient(mcpClient: { [weak self] in await self?.runtime.mcpClient })
        Task {
            // Register before starting the runtime so a Siri edit fired during dev-server boot
            // hits the router (and gets an "MCP not running" failure reply) rather than
            // returning the bridge's no-router fallback message. `PageModelClientRegistry` is
            // registered alongside it so `AddEffectIntent` (#768) can fetch a page's model for
            // the same site the same way `EditContentIntent` reaches its edit router.
            await EditRouterRegistry.shared.register(router, for: siteID)
            await PageModelClientRegistry.shared.register(pageModelClient, for: siteID)
            await runtime.start(siteID: siteID, siteDirectory: siteDirectory)
            // #587: move the messages that visitors sent since the site was last open to `Config/`,
            // outside git. No-ops for sites without inbox capture configured
            // (SiteSettings.inboxCapture{AccountID,KVNamespaceID} unset).
            let configDirectory = siteDirectory.deletingLastPathComponent()
                .appendingPathComponent("Config", isDirectory: true)
            _ = await InboxSubmissionSync.pullIfConfigured(configDirectory: configDirectory)
            // #362: pull the webmention Worker's verified inbox from D1 and snapshot it into the
            // git working copy. No-ops for sites without a provisioned D1 database
            // (SiteSettings.provisionedWorkerResources.d1DatabaseID unset). #2059: when a Kev
            // decision model is installed, each new mention passes the spam screen first and a
            // held one waits in Config/interaction-screening.json for the owner; with no model
            // the factory returns nil and this is the unscreened path. #2067: the factory also
            // refits and applies this site's temperature from the owner's rulings.
            _ = await ReceivedInteractionSync.pullAndCommitIfConfigured(
                siteDirectory: siteDirectory, configDirectory: configDirectory,
                screener: InteractionScreenerFactory.makeDefault(configDirectory: configDirectory))
            // #1236: pull replies/likes/reposts on every Bluesky-POSSE'd post from the public
            // AppView and snapshot them alongside the webmention/AP interactions above. No-ops
            // for sites that have never syndicated to Bluesky (no "bluesky" entry in the local
            // POSSE ledger) — no Cloudflare token or provisioned Worker resource needed.
            _ = await BlueskyBackfeedSync.pullAndCommitIfConfigured(
                siteDirectory: siteDirectory, configDirectory: configDirectory)
            // #912: pull Micropub-created posts from MICROPUB_DB and sync each into a typed
            // content file under src/content/. No-ops for sites without a provisioned D1
            // database (same gate as ReceivedInteractionSync — Micropub shares the database).
            _ = await MicropubContentSync.pullAndCommitIfConfigured(
                siteDirectory: siteDirectory, configDirectory: configDirectory)
            // #908: pull a hosted community's own announced-post outbox and snapshot it into the
            // git working copy. No-ops for sites that aren't a hosted community
            // (SiteSettings.communityOutboxURL unset — inert until #907 ships that site kind).
            _ = await AnnouncedPostSync.pullAndCommitIfConfigured(
                siteDirectory: siteDirectory, configDirectory: configDirectory)
            // #907: pull a hosted community's own followers collection (members = followers) and
            // snapshot current membership into the git working copy. No-ops for sites that aren't
            // a hosted community (SiteSettings.communityActorURL unset).
            _ = await CommunityMembersSync.pullAndCommitIfConfigured(
                siteDirectory: siteDirectory, configDirectory: configDirectory)
            // The pages for what the pulls above brought, and for content that arrived while the
            // site was closed, such as a git pull.
            await SitePageSets.addNeededAndCommit(sourceDirectory: siteDirectory)
            clearDevServerCommandInFlight(token: token)
        }
    }

    func close() {
        let previousSiteID = openSiteID
        openSiteID = nil
        openSiteDirectory = nil
        devServerStoppedByUser = false
        devServerRestartPending = false
        Task {
            if let previousSiteID {
                await EditRouterRegistry.shared.unregister(siteID: previousSiteID)
                await PageModelClientRegistry.shared.unregister(siteID: previousSiteID)
            }
            await runtime.suspend()
        }
    }

    // MARK: - Dev-server controls (Site menu, #515)

    /// True from dispatching a Start/Stop/Restart command (or `open`'s initial boot) until the
    /// runtime acknowledges it. `canStart…`/`canStop…`/`canRestart…` read `state`, which only
    /// updates asynchronously via the `observe()` stream — without this flag, a rapid
    /// double-click (or a second command fired before the first's transition lands) would pass
    /// the stale-state guard and dispatch two racing runtime calls (PR #542 review).
    ///
    /// Cleared by whichever acknowledgement arrives first:
    /// - any observed state transition (the wedged-boot case: `start` emits `.starting` long
    ///   before it returns, so Restart re-enables while the boot is still in flight), or
    /// - the dispatched runtime call returning (the no-transition case: e.g.
    ///   `UnavailableSiteRuntime` re-settling into an identical `.failed`, which `setState`
    ///   dedups — without this, the flag would stick and permanently disable Start/Retry).
    ///   Token-guarded so a superseded call's late return can't clear a newer command's flag.
    private(set) var devServerCommandInFlight = false

    /// Monotonic token identifying the latest dispatched dev-server command — see
    /// `devServerCommandInFlight`'s completion-clear path.
    @ObservationIgnored private var devServerCommandToken = 0

    private func markDevServerCommandInFlight() -> Int {
        devServerCommandToken += 1
        devServerCommandInFlight = true
        return devServerCommandToken
    }

    private func clearDevServerCommandInFlight(token: Int) {
        guard token == devServerCommandToken else { return }
        devServerCommandInFlight = false
        runPendingDevServerRestartIfReady()
    }

    /// True when ``requestDevServerRestart()`` arrived while another dev-server command was
    /// still in flight, or while the container was in use: one more restart is owed after that. A flag, not
    /// a count, so a burst of requests during one command costs at most one extra restart.
    /// Cleared when that restart runs, and dropped by Stop, `close()`, or a boot that settles
    /// into `.failed` (nothing is running to show the change; the next Start or Retry reads the
    /// latest files anyway).
    @ObservationIgnored private(set) var devServerRestartPending = false

    /// Whether a publish, a backup or a check runs in the container now. A restart that the app asks
    /// for waits for it, because a restart ends the container. It must read observable state, so
    /// that the end of the work is seen.
    @ObservationIgnored var isContainerInUse: @MainActor () -> Bool = { false }

    /// Runs the owed restart once the work in the container has ended.
    private func restartWhenContainerIsFree() {
        withObservationTracking {
            _ = isContainerInUse()
        } onChange: { [weak self] in
            // This comes just before the change, so look again after it.
            Task { @MainActor in self?.runPendingDevServerRestartIfReady() }
        }
    }

    /// Whether a site is open enough to (re)start its dev server: both fields are captured by
    /// `open(site:)`, so this is true from first open until `close()`.
    private var siteOpenForDevServer: Bool {
        openSiteID != nil && openSiteDirectory != nil
    }

    /// Enablement mirrors `DevServerControls` (AnglesiteCore) — the CI-tested rules — so the
    /// menu, the stopped pane's Start button, and any future toolbar affordance stay consistent.
    var canStartDevServer: Bool {
        DevServerControls.canStart(state: state, siteOpen: siteOpenForDevServer, commandInFlight: devServerCommandInFlight)
    }
    var canStopDevServer: Bool {
        DevServerControls.canStop(state: state, siteOpen: siteOpenForDevServer, commandInFlight: devServerCommandInFlight)
    }
    var canRestartDevServer: Bool {
        DevServerControls.canRestart(state: state, siteOpen: siteOpenForDevServer, commandInFlight: devServerCommandInFlight)
    }

    /// Site ▸ Start Dev Server: relaunch the runtime for the already-open site (after an explicit
    /// Stop, or as a recovery from `.failed` — same effect as the preview pane's Retry button).
    func startDevServer() {
        guard canStartDevServer else { return }
        relaunchDevServer()
    }

    /// Site ▸ Live Preview ▸ Restart: for a wedged Astro process that hasn't died. Same body as
    /// Start — `SiteRuntime.start` tears down any previous run first (protocol contract), so a
    /// restart is a plain re-start on every runtime; only the enablement differs (see
    /// `DevServerControls`). Both funnel into `relaunchDevServer()` so the two can't drift.
    func restartDevServer() {
        guard canRestartDevServer else { return }
        relaunchDevServer()
    }

    /// Restarts the preview so it picks up a change to a file the dev server reads only when it
    /// starts (`anglesite.json`'s `typography`, #2557) — the app restarts it rather than asking
    /// the owner to. A publish, a backup or a check that runs in the container ends first
    /// (``isContainerInUse``). Unlike ``restartDevServer()``, a request that arrives while another start,
    /// stop or restart is still in flight isn't dropped: it is remembered, and exactly one
    /// restart runs once that command is acknowledged and a boot is under way, so the newest
    /// change is always the one the preview ends up showing. Does nothing while no preview is
    /// running (no site open, stopped by the owner, or failed): the next Start or Retry reads
    /// the latest files anyway.
    func requestDevServerRestart() {
        guard siteOpenForDevServer, !devServerStoppedByUser else { return }
        if devServerCommandInFlight {
            devServerRestartPending = true
            return
        }
        if isContainerInUse() {
            devServerRestartPending = true
            restartWhenContainerIsFree()
            return
        }
        switch state {
        case .starting, .ready:
            relaunchDevServer()
        case .idle:
            // With a site open and no owner Stop, `.idle` is the gap inside a restart, after the
            // old run is torn down and before the new boot's `.starting` (which already cleared
            // the in-flight flag). Wait for that boot rather than drop the request.
            devServerRestartPending = true
        case .failed:
            return
        }
    }

    /// Runs the restart ``requestDevServerRestart()`` deferred, once no command is in flight.
    /// Called from both acknowledgement paths (an observed state transition, and the dispatched
    /// runtime call returning). A transient `.idle` — a restart passes through one before its
    /// `.starting` — keeps the request waiting for the next transition.
    private func runPendingDevServerRestartIfReady() {
        guard devServerRestartPending, !devServerCommandInFlight else { return }
        guard siteOpenForDevServer, !devServerStoppedByUser else {
            devServerRestartPending = false
            return
        }
        guard !isContainerInUse() else { return restartWhenContainerIsFree() }
        switch state {
        case .starting, .ready:
            devServerRestartPending = false
            relaunchDevServer()
        case .failed:
            devServerRestartPending = false
        case .idle:
            break
        }
    }

    /// Shared Start/Restart dispatch. The edit router stays registered across a stop, so no
    /// re-registration is needed here (unlike `open(site:)`).
    private func relaunchDevServer() {
        guard let siteID = openSiteID, let siteDirectory = openSiteDirectory else { return }
        devServerStoppedByUser = false
        let token = markDevServerCommandInFlight()
        Task {
            await runtime.start(siteID: siteID, siteDirectory: siteDirectory)
            clearDevServerCommandInFlight(token: token)
        }
    }

    /// Site ▸ Stop Dev Server: tear down the runtime but keep the site open in the window
    /// (unlike `close()`, which also unregisters the edit router and forgets the site). Frees
    /// the container/dev-server resources for a backgrounded site window; the runtime settles
    /// to `.idle` and the preview pane shows the stopped state with a Start button.
    func stopDevServer() {
        guard canStopDevServer else { return }
        devServerStoppedByUser = true
        devServerRestartPending = false
        // Clear here (not just on `.ready`/`.failed`): stopping mid-boot never reaches either of
        // those, so without this a Stop issued during a dependency-update boot would leave the
        // flag stuck true — the next Start/Restart would then show "Updating dependencies…" for
        // what's actually a plain restart.
        isUpdatingDependencies = false
        let token = markDevServerCommandInFlight()
        Task {
            await runtime.stop()
            clearDevServerCommandInFlight(token: token)
        }
    }

    /// The ready preview URL, if the session is currently `.ready`.
    var readyURL: URL? {
        if case .ready(_, let url, _) = state { return url }
        return nil
    }

    /// The local `cf dev` endpoint, if the session is `.ready` and the site has an
    /// active worker (#708). `nil` for a static-only site — no debug-panel consumer exists yet
    /// (no Workers tab, #700c), so this is currently unread outside tests, but the accessor
    /// mirrors `readyURL`'s exact pattern so a future consumer needs no runtime changes.
    var workersDevURL: URL? {
        if case .ready(_, _, let workersDevURL) = state { return workersDevURL }
        return nil
    }

    /// Show `route` in the preview. Safe to call before the runtime is `.ready` — `displayURL`
    /// derives the target lazily once a base URL exists (the cold-open Siri case).
    func navigate(toRoute route: String) { request(route) }

    /// Reset the preview to the site root — a plain "preview my site" issued after a prior page
    /// navigation. Without this, `activeRoute` would persist and keep showing the old page.
    func clearRoute() { request(nil) }

    /// True from a page change that the app asked for until the next page finishes loading, or can't
    /// load. A page that finishes in between is one that the app already left, or where the site
    /// redirected to.
    private(set) var isRequestedPageComing = false

    private func request(_ route: String?) {
        let before = displayURL
        activeRoute = route
        guard let base = readyURL, let target = displayURL else { return }
        if target != before {
            // `PreviewView` loads nothing when the web view shows the page already, such as after a
            // redirect to it. No load then finishes, so there is no page to wait for.
            isRequestedPageComing = webView?.url.map { !PreviewNavigation.isShowing(target, in: $0) } ?? true
        } else if !isRequestedPageComing, let webView, let shown = webView.url,
                  PreviewNavigation.route(of: shown, base: base) == nil {
            // The owner followed a link to another website and now asks for the page they left.
            // `displayURL` is the same as before, so `PreviewView` sees no change to load.
            isRequestedPageComing = true
            webView.load(URLRequest(url: target))
        }
    }

    /// Call once for each load that failed. The page before it stays in the preview, and a link in it
    /// must work again. A load that was cancelled is one that a newer load replaced, which still comes.
    func loadDidFail(_ error: any Error) {
        let error = error as NSError
        guard error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled else { return }
        isRequestedPageComing = false
    }

    /// Where a finished load left the preview.
    enum Landing: Equatable {
        /// A page of the site.
        case page(route: String)
        /// Another website: the owner followed a link out of the site.
        case elsewhere
    }

    /// Call once for each finished load. `nil` when it says nothing about the page that the owner
    /// wants to see, because the app has already asked for another one.
    func landing(at url: URL?) -> Landing? {
        let wasRequestedPageComing = isRequestedPageComing
        isRequestedPageComing = false
        guard let url, let base = readyURL, let displayURL else { return nil }
        guard let route = PreviewNavigation.route(of: url, base: base) else {
            return wasRequestedPageComing ? nil : .elsewhere
        }
        let requested = PreviewNavigation.route(of: displayURL, base: base) ?? "/"
        if wasRequestedPageComing, !PreviewNavigation.isSamePage(route, requested) { return nil }
        return .page(route: route)
    }

    /// Takes `route` as the page to show, because the web view already shows it: the owner clicked a
    /// link in the page, or went back. Without this, ``displayURL`` would stay on the page they
    /// left, and a click on that page's row in the sidebar would do nothing.
    ///
    /// - Returns: Whether that is another page than before.
    @discardableResult
    func follow(toRoute route: String) -> Bool {
        guard let base = readyURL, let displayURL,
              !PreviewNavigation.isSamePage(route, PreviewNavigation.route(of: displayURL, base: base) ?? "/")
        else { return false }
        activeRoute = route == "/" ? nil : route
        return true
    }

    /// The URL the preview WKWebView should load: the active page route against the ready base
    /// URL, or the base URL itself when no route is active. `nil` until the runtime is `.ready`.
    /// Also carries the Debug Pane's global ESI preview mode (spec §4a) as a query parameter, so
    /// `EsiInclude`'s dev shim can read it.
    var displayURL: URL? {
        guard let base = readyURL else { return nil }
        let target = activeRoute.map { PreviewNavigation.targetURL(base: base, route: $0) } ?? base
        return PreviewNavigation.applyingEsiPreviewMode(target, unprocessed: EsiPreviewMode.shared.unprocessed)
    }

    // MARK: Preview navigation (#514)

    /// True once the preview web view exists — the enablement gate for the View-menu preview
    /// navigation commands. The web view is created when the dev server first becomes ready.
    var hasWebView: Bool { webView != nil }

    /// Explicit teardown signal from `PreviewView.dismantleNSView` — the counterpart to the
    /// `onWebView` registration. Required because ARC zeroing the weak `webView` does not fire
    /// its `didSet`, so without this call the `canGoBack`/`canGoForward` mirrors (and the KVO
    /// tokens) would outlive the web view they mirror.
    ///
    /// Identity-checked: SwiftUI may create a replacement view (`makeNSView` → `onWebView`)
    /// before dismantling the old one, in which case `webView` already points at the new
    /// instance and the stale dismantle must not clobber it. The `nil` case is accepted too —
    /// ARC may have zeroed the reference before the dismantle callback runs, leaving stale
    /// mirrors that still need the reset (the `didSet` skips its work when old and new are both
    /// nil, so `observeNavigationState()` is called directly).
    func detachWebView(_ dismantled: WKWebView) {
        guard webView === dismantled || webView == nil else { return }
        webView = nil
        shownPage = nil
        observeNavigationState()
        isDomExploderOpen = false
        wysiwygCanvas?.closeFloatingPanels()
    }

    /// Reload the current preview page (View ▸ Reload Preview, ⌘R). No-ops when the web view
    /// doesn't exist yet, so it's always safe to call.
    func reloadPreview() {
        webView?.reload()
    }

    /// Navigate the preview's history (View ▸ Back ⌘[ / Forward ⌘]). WKWebView no-ops these when
    /// there's nowhere to go, and the menu items are additionally disabled via
    /// `canGoBack`/`canGoForward`.
    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    /// Zoom commands (View ▸ Zoom In ⌘+ / Zoom Out ⌘− / Actual Size ⌘0). The step policy lives in
    /// `PreviewZoom` (AnglesiteCore, CI-tested); this glue just applies the chosen detent to
    /// `WKWebView.pageZoom`.
    var canZoomIn: Bool { PreviewZoom.canZoomIn(from: zoomLevel) }
    var canZoomOut: Bool { PreviewZoom.canZoomOut(from: zoomLevel) }

    func zoomIn() {
        setZoomLevel(PreviewZoom.zoomIn(from: zoomLevel))
    }

    func zoomOut() {
        setZoomLevel(PreviewZoom.zoomOut(from: zoomLevel))
    }

    func zoomActualSize() {
        setZoomLevel(PreviewZoom.actualSize)
    }

    private func setZoomLevel(_ level: Double) {
        zoomLevel = level
        webView?.pageZoom = CGFloat(level)
    }

    // MARK: 3D DOM exploder (#1999)

    /// Whether the 3D DOM exploder is open on the current page — what View ▸ Explode DOM /
    /// Collapse DOM reads for its title. Fed by the exploder's own `state` messages
    /// (`domExploderStateChanged(open:)`), never set optimistically by the toggle, because the
    /// exploder can also close itself (Escape, its close button) and the toggle no-ops when the
    /// engine bundle isn't on the page. Reset to `false` on every committed navigation and when
    /// the web view goes away: a new page starts with the exploder closed.
    private(set) var isDomExploderOpen = false

    /// View ▸ Explode DOM / Collapse DOM (⌃⌥⌘E). Asks the page to open or close the exploder; the
    /// page answers with a `state` message. No-ops when the web view doesn't exist yet.
    func toggleDomExploder() {
        webView?.evaluateJavaScript("void window.__anglesiteDomExploder?.toggle()")
    }

    /// Called by the preview's `DomExploderScriptHandler` with each `state` message.
    func domExploderStateChanged(open: Bool) {
        isDomExploderOpen = open
    }

    /// Called from `PreviewView`'s committed-navigation callback: the old page's injected JS, the
    /// exploder included, was just thrown away, and the new page starts with it closed. Commit,
    /// not finish, is the point where that happens: a navigation that commits and then fails
    /// (`didFail`) never finishes, but the old page is already gone, so a reset on finish alone
    /// would leave the title on Collapse DOM (#2543 review).
    func previewDidCommitNavigation() {
        isDomExploderOpen = false
        // Another page is coming in. A reload of the same page keeps it, so that the selection that
        // the chat shows doesn't blink after each edit.
        if let shownPage, webView?.url?.path != shownPage.route { self.shownPage = nil }
    }

    /// (Re)install the KVO mirrors of the web view's history state. `canGoBack`/`canGoForward`
    /// are KVO-compliant on WKWebView and fire on the main thread (`assumeIsolated` asserts that);
    /// mirroring them into observable properties lets the SwiftUI Commands enable/disable without
    /// polling the web view.
    private func observeNavigationState() {
        webViewObservations = []
        canGoBack = false
        canGoForward = false
        guard let webView else { return }
        webViewObservations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                MainActor.assumeIsolated { self?.canGoBack = value }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] _, change in
                let value = change.newValue ?? false
                MainActor.assumeIsolated { self?.canGoForward = value }
            },
        ]
    }

    /// Whether File ▸ Print… has something to print: the preview web view exists and the runtime
    /// is ready with a page to show. The rule itself lives in `PreviewPrinting` (AnglesiteBridge)
    /// so it's covered by `swift test` — this is just the glue reading this model's fields (#525).
    var canPrintPreview: Bool {
        PreviewPrinting.isAvailable(webView: webView, displayURL: displayURL)
    }

    /// Print the previewed page (File ▸ Print ⌘P, #525). Runs the operation as a sheet on the
    /// preview's window when it has one, else app-modal. No-ops when the preview isn't printable
    /// yet (weak `webView` nil or runtime not ready), so this is always safe to call.
    @MainActor
    func printPreview() {
        guard canPrintPreview, let webView else { return }
        let operation = PreviewPrinting.makeOperation(for: webView)
        if let window = webView.window {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    /// Exposes the runtime's `MCPClient` via the same weak-getter pattern `editRouter` uses,
    /// so other features (annotation feed for chat, etc.) can reuse the per-site client
    /// without spawning a duplicate MCP server.
    func mcpClient() async -> MCPClient? {
        await runtime.mcpClient
    }

    /// Returns the active container control and site ID when the runtime exposes a container
    /// capability (#823) that has successfully started a container.
    ///
    /// Returns `nil` when the capability gate chose a runtime with no container capability (e.g.
    /// `RemoteSandboxSiteRuntime`/`UnavailableSiteRuntime`) or when the container runtime has not
    /// completed `start()` yet.
    ///
    /// Uses only `AnglesiteCore` types (`LocalContainerControl`, `SiteRuntimeContainerCapability`)
    /// — no `AnglesiteContainer` import needed here.
    ///
    /// Reads both fields in a single actor hop via `containerSnapshot()` to avoid a
    /// theoretical TOCTOU window between two separate `await` reads.
    func activeContainerControl() async -> (siteID: String, control: any LocalContainerControl)? {
        guard let capability = runtime.containerCapability else { return nil }
        guard let snapshot = await capability.containerSnapshot() else { return nil }
        return (siteID: snapshot.siteID, control: snapshot.control)
    }

    /// The failure pane's "Restart Networking" action (#812) — unlike `activeContainerControl()`,
    /// works from a `.failed` state (no live container to snapshot) since
    /// `LocalContainerSiteRuntime.resetNetworking()` reaches its `control` unconditionally. No-ops
    /// for runtimes with no container capability; the button that calls this is only shown when
    /// `VmnetFailureRecovery.isRecoverable` recognized the failure, which only the local-container
    /// path can produce.
    func resetNetworking() async {
        guard let capability = runtime.containerCapability else { return }
        await capability.resetNetworking()
    }

    /// Fast-forwards the running container's guest working copy to the host's current `Source/`
    /// HEAD (#1420) — called after every native (host-side) content mutation (New Page/Post/
    /// Component, Duplicate, Rename, Delete, Publish, Cleanup) so the already-booted preview
    /// picks up a change it otherwise has no way to learn about: `NativeContentOperations` commits
    /// straight to the host repo without going through this runtime at all. Best-effort — a failed
    /// sync just leaves the preview stale a while longer, which is the pre-existing behavior this
    /// call is meant to improve on, not a reason to surface an error for a content operation that
    /// already succeeded. No-op for runtimes with no container capability (`RemoteSandboxSiteRuntime`,
    /// `UnavailableSiteRuntime`) and before the container has finished booting.
    func syncContentFromHost() async {
        guard let capability = runtime.containerCapability else { return }
        try? await capability.syncFromHost()
    }

    /// `syncContentFromHost()` for a caller that must know the sync landed — the source push
    /// gate (#1959) scans the guest's clone, so a failed fast-forward has to refuse the push
    /// rather than scan stale content. Throws when there is no container to sync.
    func syncContentFromHostOrThrow() async throws {
        guard let capability = runtime.containerCapability else {
            throw SiteRuntimePersistenceError.runtimeNotRunning
        }
        try await capability.syncFromHost()
    }

    /// True when this window's runtime has no container capability *at all* (#823) —
    /// `RemoteSandboxSiteRuntime`/`UnavailableSiteRuntime` — as opposed to a container runtime
    /// that simply hasn't finished booting yet. `activeContainerControl()` returns `nil` for both
    /// cases; this distinguishes them for a caller (the source publish gate, #1959) that must
    /// tell "this runtime kind will never support this" from "wait for the preview to start."
    var hasNoContainerCapability: Bool {
        runtime.containerCapability == nil
    }

    /// Builds the provider `SiteWindowModel.loadAndStart()` registers into
    /// `SourcePublishGateRegistry` for this window's site (#1959) — resolved at check time, not
    /// at registration time, since the container is often still booting when the site opens (a
    /// check before it's ready must refuse rather than skip).
    ///
    /// A runtime with no container capability at all can never satisfy this gate no matter how
    /// long the caller waits — there is no in-container copy of the site to scan
    /// (`RemoteSandboxSiteRuntime`'s LAN/Cloudflare-sandbox path, `UnavailableSiteRuntime`).
    /// Returning `nil` for that case too (as an earlier version of this code did) reads to
    /// `SourcePublishGate.check` as "no runtime registered," producing the same "open the site…
    /// wait for its preview to start" refusal it gives a site that isn't open at all — misleading
    /// here, since the site *is* open and its (gate-unsupported) runtime *is* running fine. This
    /// distinguishes the two: still `nil` (retry-worthy) while a container-capable runtime is
    /// booting, but an explicit `.error` scan outcome for a runtime kind the gate doesn't support
    /// (PR #1981 review).
    static func sourcePublishGateProvider(for preview: PreviewModel) -> SourcePublishGateRegistry.Provider {
        { [preview] in
            guard let cc = await preview.activeContainerControl() else {
                guard await preview.hasNoContainerCapability else { return nil }
                return SourcePublishGate.Runtime(
                    scriptsCopy: nil,
                    scan: { _ in
                        .error(
                            reason: "this site's preview is running on a remote or LAN host, which doesn't "
                                + "support Anglesite's safety scan yet — Publish and Backup need the local "
                                + "container preview")
                    })
            }
            guard let siteDirectory = await preview.openSiteDirectory else { return nil }
            let configDirectory = siteDirectory.deletingLastPathComponent()
                .appendingPathComponent("Config", isDirectory: true)
            return SourcePublishGate.containerRuntime(
                control: cc.control, siteID: cc.siteID, configDirectory: configDirectory,
                syncFromHost: { try await preview.syncContentFromHostOrThrow() })
        }
    }

    /// Forwards a Workers-tab toggle (#710) to the running runtime so a live local `cf dev`
    /// session restarts with the new active set. No-op for non-container runtimes — the local
    /// workers dev server is a local-container-only capability (#708).
    func activeWorkersChanged(_ settings: SiteSettings) async {
        await runtime.containerCapability?.updateActiveWorkers(settings)
    }

    /// True when the preview runtime is ready — used to gate the Deploy button so a user
    /// deploying before the container (or dev server) is up sees a coherent error rather than
    /// a silent `ContainerDeployExecutor` "container isn't running" failure.
    ///
    /// On the host path the runtime becomes `.ready` almost immediately (the dev server
    /// starts in the background), so this gate is mostly relevant for the container path.
    var canDeploy: Bool {
        if case .ready = state { return true }
        return false
    }
}
