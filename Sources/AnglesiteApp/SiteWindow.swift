import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit
import AnglesiteBridgeCore
import AnglesiteCore
import AnglesiteIntents

/// Root view for a single per-site window. Per-site orchestration lives in
/// `SiteWindowModel`; this type owns only SwiftUI layout and scene-scoped UI state.
///
/// Multi-window invariant: every site window stands alone. Closing one does not
/// affect the others, and SwiftUI dedupes `openWindow(value: id)` calls — opening
/// the same site twice just focuses the existing window.
struct SiteWindow: View {
    /// Optional because SwiftUI may restore a `WindowGroup(for: String.self)` with a
    /// nil payload — see `SiteWindowModel.loadAndStart` for how that's handled.
    let siteID: String?

    @State private var model: SiteWindowModel

    /// Sidebar visibility persisted per scene (window), per the design spec. Column WIDTH is restored
    /// automatically by `NavigationSplitView`'s own scene state, so only explicit visibility is wired.
    @SceneStorage("siteNavigator.sidebarVisible") private var sidebarVisible = true
    /// Inspector visibility, persisted per window. Defaults to shown (auto-open); the toolbar toggle
    /// flips it and the choice persists across selections.
    @SceneStorage("siteInspector.shown") private var inspectorShown = true
    /// WYSIWYG block palette visibility (#1588 Task 20). Unlike `inspectorShown`, this isn't
    /// persisted across launches — the palette is only meaningful while Site ▸ Edit Page is on
    /// (see the toolbar item's `.disabled`), so there's no stable state to restore between runs.
    @State private var showWYSIWYGPalette = false
    /// The content-action alert's Show Details text (#2292), opened after the alert closes.
    @State private var shownContentActionDetail: FailureDetailsItem?
    /// `NSMenuItem.target` for the AppKit shell's Insert menu (#1699 slice 2) and the lazy home
    /// of its search field. Both are per-window and outlive any single `body` evaluation; see
    /// `ShellInsertMenuActions` / `ShellSearchItemStore` below for why each has to be an object
    /// rather than something `SiteWindow` (a `struct View`) can hold directly. Unused while
    /// `SiteShellFlag.isEnabled` is false — the store stays empty, so the legacy chrome never
    /// builds a search item at all.
    @State private var shellInsertActions: ShellInsertMenuActions
    @State private var shellSearchItemStore: ShellSearchItemStore
    /// Which inspector occupies the trailing panel while `inspectorShown` is true (#714 v2 slice
    /// 1): the existing per-selection inspector, or the new Website inspector. Mutually exclusive
    /// — switching one on switches the other off. Persisted per window like `inspectorShown`.
    @SceneStorage("siteInspector.active") private var activeInspector: ActiveSiteInspector = .selection
    /// Hoisted from `SiteInspectorView`/`WebsiteInspectorView` (#1699 slice 1): scene storage
    /// must live in the scene-owning window once those views are hosted inside the AppKit
    /// shell's `NSHostingController` columns. Keys unchanged, so existing scenes restore.
    @SceneStorage("siteInspector.tab") private var siteInspectorTab: SiteInspectorTab = .metadata
    @SceneStorage("websiteInspector.tab") private var websiteInspectorTab: SiteInspectorTab = .metadata
    /// Suppresses exactly one stale `inspectorPresented` write-back scheduled under the inspector
    /// kind active BEFORE a switch (#714 v2 slice 1 fix round 1, Important 1 — reopens #968/#969
    /// through the new activation seam). SwiftUI's automatic `isPresented = false` collapse
    /// write-back on a transient-nil selection is asynchronous (see the #968/#969 comment at
    /// `SiteWindowModel.applyNavigatorSelection`): if the user switches `activeInspector` between
    /// the moment that write-back is queued and the moment it lands, the binding setter's guard
    /// would re-read under the NEW activation and wrongly persist `inspectorShown = false` on the
    /// panel the user just opened. `toggleSelectionInspector()`/`toggleWebsiteInspector()` set
    /// this synchronously in the same transaction that switches `activeInspector`, and clear it
    /// one run-loop turn later — same "defer a turn" idiom as `MarkdownFindBar`'s focus
    /// workaround — long enough for an already-queued stale write-back to land and be swallowed,
    /// short enough that a later, genuine write-back for the NEW activation isn't suppressed too.
    @State private var suppressNextInspectorWriteBack = false
    /// Temporarily withholds the website inspector from the panel across a main-pane swap (#714 v2
    /// slice 1 fix round 6) — the state behind `SiteWindowModel.setWebsiteInspectorSuspended`.
    ///
    /// Deliberately `@State`, not `@SceneStorage`: this is a transient, app-initiated *withholding*
    /// of a panel the user still wants, not a change of their mind about it. Fix round 5 implemented
    /// the same dismissal by routing through `activateInspector(.website)`, which wrote
    /// `inspectorShown = false` into scene storage — so Metadata ▸ More Settings… (a button *inside*
    /// the panel, whose `openFile` goes through `clearInspectorThenSwitchPane`) permanently closed
    /// the panel and the closure survived relaunch, with no way back except ⌥⌘J. Suspension keeps
    /// `inspectorShown`/`activeInspector` untouched, so the preference is preserved and the panel
    /// returns on its own once the swap has settled.
    ///
    /// Set true by `suspendWebsiteInspector(_:)` before the pane swap and false by the same seam
    /// after it — `SiteWindowModel.clearInspectorThenSwitchPane` owns both edges, because it is the
    /// only place that knows when the swap actually completed. A `.onChange(of: model.mainPaneMode)`
    /// here would have been the alternative signal, but it silently never fires when the swap
    /// target equals the current mode (re-opening the already-open `Info.plist` editor is exactly
    /// that case), which would strand the panel suspended until the next ⌥⌘J.
    @State private var websiteInspectorSuspended = false
    /// The title shown in the content-delete confirmation dialog. Held separately from
    /// `model.contentActions.deleteConfirmation` so the title stays stable through the dismiss animation —
    /// mirrors `SiteNavigatorView`'s `candidateToDeleteTitle` for the same reason.
    @State private var contentDeleteTitle: String = ""
    @State private var unsavedEditsTerminationLease: SuddenTerminationController.Lease?
    /// The component harness canvas's live webview, bubbled up through
    /// `MainPaneEditorView`/`ComponentEditorView` so the window inspector's Style pane can drive
    /// the ColorPicker scrub preview (#714 slice 3). A UI resource handle — view state, not model
    /// state.
    @State private var componentCanvasWebView: WKWebView?
    /// The last `ComponentEditorActivationKey` this window's activation `.task(id:)` actually ran
    /// for — lets that task tell a genuine key change (new component/dev-server URL) apart from a
    /// same-key re-appearance (e.g. a Preview↔Editor toggle), since `.task(id:)` restarts on every
    /// reappearance of its host view even when `id` is unchanged. See the task body for why that
    /// distinction matters (#714 final review, Important 1).
    @State private var lastComponentActivationKey: ComponentEditorActivationKey?

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    /// Reduce Motion → fade the chat panel and deploy drawer in/out instead of sliding them.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The window's undo manager, published into the model so structural content operations and
    /// block-canvas edits register with Edit ▸ Undo (⌘Z) — see `SiteWindowModel.windowUndoManager`.
    @Environment(\.undoManager) private var undoManager
    /// Where a site without a copy yet would keep one (Settings ▸ Hosting, #1266).
    @AppStorage(AppSettings.Key.siteCopyHost) private var siteCopyHost: RepoHost = .cloudflareArtifacts
    /// `AnglesiteApp.debugPaneMenuVisible`, which also gates the 3D DOM exploder's page channel.
    @Environment(\.debugPaneEnabled) private var debugPaneEnabled

    init(
        siteID: String?,
        contentGraph: SiteContentGraph,
        knowledgeIndex: SiteKnowledgeIndex,
        semanticRanker: SemanticRanker?,
        conventionsEngine: ProjectConventionsEngine,
        runtimeFactory: any SiteRuntimeFactory,
        contentIndexerStore: ContentIndexerStore
    ) {
        self.siteID = siteID
        _model = State(initialValue: SiteWindowModel(
            contentGraph: contentGraph,
            knowledgeIndex: knowledgeIndex,
            semanticRanker: semanticRanker,
            conventionsEngine: conventionsEngine,
            runtimeFactory: runtimeFactory,
            contentIndexerStore: contentIndexerStore
        ))
        _shellInsertActions = State(initialValue: ShellInsertMenuActions())
        _shellSearchItemStore = State(initialValue: ShellSearchItemStore())
    }

    var body: some View {
        focusedValues(for: coreBody)
            // Invisible responder-chain seam for File ▸ Share…'s in-app Quick Look (#1617,
            // #1621). Deliberately attached HERE, outside `focusedValues(for:)`'s wrapping and
            // outside `coreBody`'s `Group { if let site ... } else { ... } }` branch switch —
            // NOT alongside it as originally shipped in #1619. A manual smoke test (#1621) found
            // the File ▸ Share… menu item staying permanently disabled even once
            // `SiteWindowModel.canShareSite` genuinely evaluated `true` (confirmed by
            // instrumenting the getter directly). Instrumenting `QuickLookPreviewController`'s
            // lifecycle in the same pass showed `QuickLookPreviewHost.makeNSViewController`
            // firing more than once per window and the underlying controller identity churning
            // while `model.site` transitioned from nil (the loading placeholder) to loaded — this
            // controller sitting inside the exact subtree `focusedValues(for:)` wraps with
            // `.focusedSceneValue(...)` is the most likely interference with AppKit's
            // `NSMenuItem` validation/sync for Commands scoped to that focused value, though the
            // precise SwiftUI-internal mechanism isn't confirmed beyond the repro. Moving the
            // attachment to `body`'s own top-level modifier chain (unaffected by both of those)
            // fixed it, re-verified with the same manual smoke test that first caught it — same
            // "outlives any single `body` evaluation" placement reasoning `onAppear`/`onDisappear`
            // below already rely on for `setWebsiteInspectorSuspended`.
            .background(QuickLookPreviewHost(model: model).frame(width: 0, height: 0))
            .onAppear {
                // Also stash the launcher-opener here (see SitesWindowRoot): window restoration can
                // relaunch the app with only site windows, so relying on the launcher's onAppear
                // alone would leave Dock ▸ New Site a silent no-op on such launches (#522 review).
                let openWindow = openWindow
                WindowRouter.shared.openSitesWindow = { openWindow(id: "sites") }
                WindowRouter.shared.openSiteWindow = { openWindow(value: $0) }
                // A request from before the app had a window, when it relaunched with only this one.
                WindowRouter.shared.openRequestedSite()
                // The model's seam back into this view's presentation state — see
                // `SiteWindowModel.setWebsiteInspectorSuspended`. Stored once, like the router
                // closure above: `@State`/`@SceneStorage` read and write through storage that
                // outlives any single `body` evaluation, so a closure captured here stays bound to
                // this window's live state for its whole lifetime.
                model.setWebsiteInspectorSuspended = { suspendWebsiteInspector($0) }
            }
            .onDisappear {
                // Break the seam before teardown: the closure captures this view value, which
                // holds `_model`'s storage, so leaving it installed would keep the whole
                // `SiteWindowModel` (and its preview/runtime graph) alive past window close.
                model.setWebsiteInspectorSuspended = nil
                let terminationLease = unsavedEditsTerminationLease
                unsavedEditsTerminationLease = nil
                model.close(suddenTerminationLease: terminationLease)
            }
    }

    /// The Group + lifecycle-task/onChange chain, factored out of `body` as its own type-checking
    /// unit — see `focusedValues(for:)` for why.
    @ViewBuilder
    private var coreBody: some View {
        Group {
            if let site = model.site {
                siteUI(for: site)
            } else {
                ProgressView("Loading site…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: siteID) {
            await model.loadAndStart(
                siteID: siteID,
                openSitesWindow: { openWindow(id: "sites") },
                dismissSiteWindow: { dismissWindow() }
            )
        }
        .task(id: model.site?.id) { await model.observeStoreChanges() }
        // Warm path: an already-open window reacts to a new `PreviewSiteIntent` request, or to a
        // page or post from Spotlight (#2758). The cold path is `applyPendingNavigation` in
        // `SiteWindowModel.loadAndStart`.
        .onChange(of: model.router.pendingNavigation) { _, _ in
            if let id = model.site?.id { model.applyPendingNavigation(for: id) }
        }
        // Same warm/cold split as above, for `StartDesignInterviewIntent` requests (#631).
        .onChange(of: model.router.pendingDesignInterview) { _, _ in
            if let id = model.site?.id { model.applyPendingDesignInterviewRequest(for: id) }
        }
        // Same warm/cold split, for a click on a blocked-publish notification (#2288).
        .onChange(of: model.router.pendingBlockedPublishDetails) { _, _ in
            if let id = model.site?.id { model.applyPendingBlockedPublishRequest(for: id) }
        }
        .onChange(of: model.site?.id) { _, _ in model.handleSiteChanged() }
        // `initial: true` covers the common case where the environment value is already set on
        // first render; the change handler covers SwiftUI delivering/replacing it later.
        .onChange(of: undoManager, initial: true) { _, newValue in
            model.windowUndoManager = newValue
        }
        // Catch-all sync of `model.websiteInspectorPresented` (#714 v2 slice 1 fix round 1,
        // Important 3) — the toggle funcs already sync it in their own transaction, but other
        // paths can flip `inspectorShown`/`activeInspector` outside them (e.g.
        // `SiteSearchFieldModifier`'s programmatic dismiss, scene restoration on first appearance),
        // so this scene-level pair of `onChange`s covers those too. `initial: true` handles scene
        // restoration landing `activeInspector == .website` before either toggle func ever runs.
        .onChange(of: inspectorShown, initial: true) { _, _ in syncWebsiteInspectorPresented() }
        .onChange(of: activeInspector, initial: true) { _, _ in syncWebsiteInspectorPresented() }
        // The third input to `websiteInspectorVisible`. `suspendWebsiteInspector(_:)` already syncs
        // in its own transaction; this is the same catch-all backstop as the two above.
        .onChange(of: websiteInspectorSuspended) { _, _ in syncWebsiteInspectorPresented() }
        .onChange(of: model.preview.wysiwygCanvas?.selectedBlockId) { _, blockID in
            inspectSelectedElement(blockID)
        }
        .onChange(of: model.preview.state) { _, newState in
            model.previewStateChanged(newState)
        }
        // Restores a first responder when a main-pane takeover is dismissed (#1748) — see
        // `SiteWindowModel.focusNavigatorIfTakeoverDismissed`'s doc comment. Kept as a single call
        // (rather than the condition inline) so this closure stays trivial for the type checker —
        // `coreBody` is already a long modifier chain (see `focusedValues(for:)`'s doc comment on
        // why that chain is split out at all).
        .onChange(of: model.mainPaneMode) { oldValue, newValue in
            model.focusNavigatorIfTakeoverDismissed(from: oldValue, to: newValue)
        }
        .onChange(of: model.hasUnsavedEdits, initial: true) { _, hasUnsavedEdits in
            if hasUnsavedEdits {
                if unsavedEditsTerminationLease == nil {
                    unsavedEditsTerminationLease = SuddenTerminationController.shared.acquire()
                }
            } else {
                unsavedEditsTerminationLease?.release()
                unsavedEditsTerminationLease = nil
            }
        }
    }

    /// The Page-menu / toolbar `+` menu's shared new-content action set — `nil` until a site
    /// loads, then cached for the window's lifetime (`model.site` is only ever assigned, never
    /// reset to nil). `@State`-backed rather than a computed property so the five wrapped
    /// closures are built once, not re-allocated on every `body` evaluation; `refreshNewContentActions()`
    /// populates it via `.onChange` below the moment a site becomes available. Both call sites
    /// read this instead of building their own closures, so a future action that grows beyond a
    /// one-liner (like `newLinkPost` already is) can't drift between the two (#714 v2 slice 3
    /// follow-up).
    @State private var newContentActions: NewContentActions?

    private func refreshNewContentActions() {
        guard model.site != nil, newContentActions == nil else { return }
        // Built once per window; the typed-content gate (#2050) doesn't rely on that ordering —
        // `onChange(of: model.editingSurfaces)` below rebuilds these if the surfaces change after
        // the first build.
        // Explicitly typed optionals rather than `cond ? { … } : nil` inline: the ternary form
        // is more than the type checker can solve in one expression (it crashed the Xcode 27
        // compile with "failed to produce diagnostic").
        var newCollection: (@MainActor () -> Void)?
        var newItem: (@MainActor () -> Void)?
        var newPost: (@MainActor () -> Void)?
        var newLinkPost: (@MainActor () -> Void)?
        if model.editingSurfaces.typedContent {
            newCollection = { Task { await model.contentActions.presentNewCollectionEntry() } }
            newItem = { Task { await model.contentActions.presentNewItem() } }
            newPost = { Task { await model.contentActions.presentNewPost() } }
            newLinkPost = {
                model.contentActions.presentQuickCapture(url: QuickCapture.clipboardURLString())
            }
        }
        newContentActions = NewContentActions(
            newPage: { model.contentActions.newPagePresented = true },
            newCollection: newCollection,
            newItem: newItem,
            newPost: newPost,
            newComponent: { model.contentActions.newComponentPresented = true },
            newLinkPost: newLinkPost
        )
    }

    /// The sheet of Page ▸ New Item… or, for every other type and on a site with no items, of
    /// Collections ▸ New Collection….
    @ViewBuilder
    private var newEntrySheet: some View {
        if let item = model.contentActions.newItemType {
            NewItemSheet { name, fieldValues in
                await model.contentActions.createCollectionEntry(
                    title: name, slug: nil, descriptor: item, fieldValues: fieldValues)
            }
        } else {
            NewCollectionEntrySheet(
                descriptors: model.contentActions.newEntryTypes
            ) { title, slug, descriptor, fieldValues in
                await model.contentActions.createCollectionEntry(
                    title: title, slug: slug, descriptor: descriptor, fieldValues: fieldValues)
            }
        }
    }

    /// Publishes all `focusedSceneValue`s onto `content`. Factored out of `body` as its own
    /// function (rather than inlined into one long modifier chain) so the type checker solves it
    /// as an independent unit — `navigatorSelectionActions(for:)` pushed the combined `body`
    /// expression over Swift's type-check-in-reasonable-time budget once added inline (#516).
    ///
    /// One exception to "every focused value is published here": `siteSearchActions` is published
    /// by `SiteSearchFieldModifier` (`SiteSearchField.swift`, #520), because it hands out a
    /// closure over that modifier's own `@FocusState` — scene-local state this function has no
    /// access to. Look there too when auditing the full set.
    @ViewBuilder
    private func focusedValues<Content: View>(for content: Content) -> some View {
        content
            // `focusedSceneValue`, not `focusedValue`: keyboard focus often sits in an AppKit
            // responder (the WKWebView preview) where nothing in SwiftUI's focus system is
            // focused, so a plain focusedValue resolves to nil and File ▸ Export To ▸ Astro Website…
            // stays disabled even with the site window frontmost (same trap documented for
            // `\.preview` below).
            .focusedSceneValue(\.siteID, model.site?.id ?? siteID)
            .focusedSceneValue(\.newContentActions, newContentActions)
            .focusedSceneValue(\.navigatorSelectionActions, navigatorSelectionActions(for: model))
            .focusedSceneValue(\.canvasBlockMoveActions, canvasBlockMoveActions(for: model))
            // `focusedSceneValue` (not `focusedValue`): publishes while this site window is the
            // active scene, regardless of where keyboard focus sits. The preview pane is a
            // WKWebView (an AppKit responder), so nothing in SwiftUI's focus system is focused and
            // a plain `focusedValue` would resolve to nil — leaving the preview navigation commands
            // (Reload, Back/Forward, zoom) perpetually disabled.
            .focusedSceneValue(\.preview, model.preview)
            // Publishes the whole window model so menu commands (File ▸ Save/Revert today, the
            // Site menu in #511) can reach the focused window's editing surfaces and site
            // operations.
            .focusedSceneValue(\.siteWindowModel, model)
            // Inspector visibility is scene state (@SceneStorage), so the View menu's Show/Hide
            // Inspector reaches it through its own focused value rather than the window model
            // (#512).
            .focusedSceneValue(\.inspectorPanel, InspectorPanelActions(
                isShown: inspectorShown && activeInspector == .selection && model.inspectorSelection != nil,
                isAvailable: model.inspectorSelection != nil,
                toggle: { toggleSelectionInspector() },
                isWebsiteShown: inspectorShown && activeInspector == .website,
                toggleWebsite: { toggleWebsiteInspector() },
                isSetupShown: inspectorShown && activeInspector == .setup,
                toggleSetup: { activateInspector(.setup) }
            ))
            .onChange(of: model.site?.id, initial: true) { _, _ in refreshNewContentActions() }
            .onChange(of: model.editingSurfaces) { _, _ in
                newContentActions = nil
                refreshNewContentActions()
            }
    }

    /// Shows the selection inspector, switching away from the website inspector if that's active;
    /// hides it if it's already the active, shown inspector. Shared by the toolbar item and the
    /// View menu's Show/Hide Inspector command.
    @MainActor
    private func toggleSelectionInspector() { activateInspector(.selection) }

    /// The website inspector's mirror of `toggleSelectionInspector()`, behind the View menu's
    /// Show/Hide Website Inspector (⌥⌘J).
    @MainActor
    private func toggleWebsiteInspector() { activateInspector(.website) }

    /// Applies one inspector-toggle request. The decision itself lives in
    /// `InspectorActivationPolicy` — a pure function, so the toolbar item, both menu commands, and
    /// the unit tests all agree on one mutually-exclusive-activation policy (#714 v2 slice 1).
    ///
    /// Applied as a single synchronous MainActor transaction with no `await` anywhere between
    /// reading the current activation and writing the new one, per the #968/#969 presentation-gate
    /// discipline. Field order matters:
    ///
    /// 1. `armSuppress` before the flip, so a write-back queued under the outgoing activation is
    ///    already being swallowed by the time it lands.
    /// 2. `needsWebsiteModel` before the flip, so `model.websiteInspector` is non-nil the very
    ///    first time SwiftUI builds `inspectorContent`'s `.website` branch for this activation —
    ///    the panel renders from whatever the model holds at build time (fix round 3/4, #714 v2
    ///    slice 1; see `SiteWindowModel.ensureWebsiteInspectorLoaded()` for the other paths that
    ///    have to guarantee the same thing).
    /// 3. The activation flip, then the presented-state mirror the #1126 settle predicate reads.
    @MainActor
    private func activateInspector(_ target: ActiveSiteInspector) {
        let outcome = InspectorActivationPolicy.apply(
            current: activeInspector,
            shown: inspectorShown,
            target: target
        )
        if outcome.armSuppress { armSuppressNextInspectorWriteBack() }
        if outcome.needsWebsiteModel { model.ensureWebsiteInspectorLoaded() }
        activeInspector = outcome.active
        inspectorShown = outcome.shown
        syncWebsiteInspectorPresented()
        // The website is now what the panel is about, so nothing on the page stays selected.
        if websiteInspectorVisible { model.preview.wysiwygCanvas?.clearSelection() }
    }

    /// The owner selected an element on the page: Metadata shows that element, also when it showed the
    /// website until now.
    @MainActor
    private func inspectSelectedElement(_ blockID: BlockId?) {
        guard model.mainPaneMode == .preview, !websiteInspectorSuspended,
              InspectorActivationPolicy.followsSelection(
                current: activeInspector, shown: inspectorShown, hasSelectedElement: blockID != nil)
        else { return }
        // A field of the website saves when it loses the focus. Here it goes away instead.
        if let website = model.websiteInspector { Task { await website.saveAll() } }
        siteInspectorTab = .metadata
        activateInspector(.selection)
    }

    /// Withholds the website inspector across a main-pane swap, then puts it back — the
    /// implementation behind `SiteWindowModel.setWebsiteInspectorSuspended` (#714 v2 slice 1 fix
    /// round 6, replacing round 5's hide).
    ///
    /// Writes only `websiteInspectorSuspended`, never `inspectorShown`/`activeInspector`: the
    /// user's persisted choice to have this panel open is not what the pane swap is trying to
    /// change (see `websiteInspectorSuspended`'s doc comment for the regression that motivated
    /// the distinction). Because the preference is untouched, resuming is the whole restore — the
    /// panel returns to exactly the state it was in, which is also why the answer to "does it come
    /// back?" is *yes, automatically*: More Settings… and ⌘3 should not silently close a panel the
    /// user opened, and re-opening it by hand every time would be worse UX than the brief blink.
    ///
    /// Suspending is idempotent and only meaningful while the panel is actually up; resuming is
    /// unconditional, so a stray resume can never leave the flag stuck true.
    ///
    /// Deliberately does *not* arm `suppressNextInspectorWriteBack`. That flag swallows a
    /// write-back queued under an activation the user has since switched *away* from, and this is
    /// not a kind switch. The collapse SwiftUI posts here is handled instead by the
    /// `websiteInspectorSuspended` guard in `inspectorPresented`'s setter, which covers the whole
    /// suspension window rather than a single run-loop turn — the suspension outlives one turn by
    /// design (it spans the pane swap plus a settle).
    @MainActor
    private func suspendWebsiteInspector(_ suspended: Bool) {
        if suspended {
            guard inspectorShown, activeInspector == .website else { return }
        }
        websiteInspectorSuspended = suspended
        syncWebsiteInspectorPresented()
    }

    /// Sets `suppressNextInspectorWriteBack` for one run-loop turn — see its doc comment. Called
    /// synchronously, in the same transaction as the `activeInspector` switch, by both toggle
    /// funcs above.
    @MainActor
    private func armSuppressNextInspectorWriteBack() {
        suppressNextInspectorWriteBack = true
        DispatchQueue.main.async { suppressNextInspectorWriteBack = false }
    }

    /// Whether the website inspector is on screen right now: the user's persisted activation, minus
    /// any transient pane-swap suspension. The single source the `.inspector(isPresented:)`
    /// binding, the model mirror, and `inspectorContent`'s panel gate all read, so those three
    /// can't drift apart (they must agree, or the panel renders content into a collapsing column —
    /// the #1126-class abort the gate exists to prevent).
    ///
    /// Not what the View menu's Show/Hide Website Inspector state reads: that reflects the
    /// *preference* (`inspectorShown && activeInspector == .website`), which a sub-second
    /// suspension shouldn't flicker.
    private var websiteInspectorVisible: Bool {
        inspectorShown && activeInspector == .website && !websiteInspectorSuspended
    }

    /// Mirrors the website inspector's actual presented state onto the model — see
    /// `SiteWindowModel.websiteInspectorPresented`'s doc comment. Called synchronously by both
    /// toggle funcs above, by `suspendWebsiteInspector(_:)`, and by `coreBody`'s `.onChange` (for
    /// the other paths that can flip `inspectorShown`/`activeInspector`:
    /// `SiteSearchFieldModifier`'s programmatic dismiss, scene restoration).
    @MainActor
    private func syncWebsiteInspectorPresented() {
        model.websiteInspectorPresented = websiteInspectorVisible
    }

    /// `NSMenuItem.target` for the shell's Insert menu (#1699 slice 2) — exists only because
    /// `SiteWindow` (a `struct View`) can't itself be an `NSMenuItem` target, which AppKit
    /// requires to be an `NSObject`. Closures are re-pointed on every `body` evaluation
    /// (`shellChrome`, below) rather than the instance being recreated, so a menu that's open
    /// across a re-render keeps working and `NSMenuItem.target`'s weak reference can't dangle.
    @MainActor
    private final class ShellInsertMenuActions: NSObject {
        var onNewPage: () -> Void = {}
        var onNewPost: () -> Void = {}
        var onNewCollection: () -> Void = {}
        var onInsertBlock: (WYSIWYGBlockPaletteEntry) -> Void = { _ in }

        @objc func newPage() { onNewPage() }
        @objc func newPost() { onNewPost() }
        @objc func newCollection() { onNewCollection() }
        @objc func insertBlock(_ sender: NSMenuItem) {
            guard let entry = sender.representedObject as? WYSIWYGBlockPaletteEntry else { return }
            onInsertBlock(entry)
        }
    }

    /// Per-window home for the shell's one `SiteShellSearchToolbarItem` (#1699 slice 2).
    ///
    /// A reference box rather than a plain `@State private var shellSearchItem:
    /// SiteShellSearchToolbarItem?`: the item can only be built lazily, from inside
    /// `shellChrome` — and assigning to `@State` there would be a write during a view update.
    /// Mutating a reference type SwiftUI already holds is not, so this keeps the design intent
    /// (exactly one search item per window, never one per `body` evaluation — a fresh
    /// `NSSearchToolbarItem` each time would drop the field's text and first-responder state)
    /// without the update-phase write.
    ///
    /// Lazy rather than built in `init` on purpose: `SiteShellSearchToolbarItem` starts an
    /// `Observation` loop over `model.hits` that pops a suggestions menu, and that must never run
    /// for the legacy chrome, whose search field is `.searchable`'s and whose shell field would
    /// belong to no window at all.
    @MainActor
    private final class ShellSearchItemStore {
        private var item: SiteShellSearchToolbarItem?

        func item(
            model: SiteSearchModel, activate: @escaping @MainActor (SiteSearchIndex.Hit) -> Void
        ) -> SiteShellSearchToolbarItem {
            if let item { return item }
            let created = SiteShellSearchToolbarItem(model: model, activate: activate)
            item = created
            return created
        }
    }

    /// This window's shell search field, built on first use. Safe to call from anywhere in `body`
    /// — the store makes every call after the first return the same instance.
    private var shellSearchItem: SiteShellSearchToolbarItem {
        shellSearchItemStore.item(
            model: model.search, activate: { hit in model.openSearchHit(hit) })
    }

    /// The shell Insert menu's items, rebuilt on every menu open by
    /// `SiteShellToolbarDelegate.menuNeedsUpdate(_:)` because the blocks depend on live
    /// WYSIWYG canvas state. Mirrors `toolbarItemContent(.insert, site:)`'s SwiftUI `Menu` item
    /// for item — same three commands, same sections over the same
    /// `WYSIWYGCanvasController.blockPalette`. `static` so it stays out of `shellChrome`'s
    /// type-checking budget.
    @MainActor
    private static func shellInsertMenuItems(
        actions: ShellInsertMenuActions, blockPalette: [WYSIWYGBlockPaletteEntry], typedContent: Bool
    ) -> [NSMenuItem] {
        // `String(localized:)` throughout: an `NSMenuItem` title is an AppKit property, invisible
        // to Xcode's SwiftUI string extraction, so a bare literal here would ship untranslated
        // even though the SwiftUI `Menu` above uses the very same source strings (the pattern
        // `SiteSearchScope.menuItemTitle` established).
        var items = [
            NSMenuItem(
                title: String(localized: "New Page…"),
                action: #selector(ShellInsertMenuActions.newPage),
                keyEquivalent: ""),
        ]
        // An EmDash site's posts are written in EmDash (#2050), so its Insert menu offers pages
        // and blocks only — the same items the SwiftUI toolbar menu hides.
        if typedContent {
            items.append(NSMenuItem(
                title: String(localized: "New Post…"),
                action: #selector(ShellInsertMenuActions.newPost),
                keyEquivalent: ""))
            items.append(NSMenuItem(
                title: String(localized: "New Collection Entry…"),
                action: #selector(ShellInsertMenuActions.newCollection),
                keyEquivalent: ""))
        }
        for item in items { item.target = actions }
        for group in WYSIWYGBlockPaletteEntry.Group.allCases {
            let entries = blockPalette.filter { $0.group == group }
            guard !entries.isEmpty else { continue }
            items.append(NSMenuItem.sectionHeader(title: group.title))
            for entry in entries {
                let blockItem = NSMenuItem(
                    title: entry.displayName,
                    action: #selector(ShellInsertMenuActions.insertBlock(_:)),
                    keyEquivalent: "")
                blockItem.target = actions
                blockItem.toolTip = entry.details.isEmpty ? nil : entry.details
                blockItem.representedObject = entry
                items.append(blockItem)
            }
        }
        return items
    }

    /// The SwiftUI content for one toolbar item — everything inside its `ToolbarItem` closure
    /// (label, help, disabled state, accessibility id), extracted verbatim from the legacy
    /// `.toolbar(id: "site")` block (#1699 slice 2) so the AppKit shell's `NSHostingView`-backed
    /// items and the legacy SwiftUI toolbar render the exact same view. `ToolbarItem`'s own
    /// wrapper (id, placement, `.defaultCustomization`, `.customizationBehavior`) is NOT part of
    /// this function — those apply to the `ToolbarItem`/`NSToolbarItem`, not its content, and
    /// each caller (legacy toolbar, `SiteShellToolbarDelegate`) supplies its own.
    @ViewBuilder
    private func toolbarItemContent(_ id: SiteToolbarItemID, site: SiteStore.Site) -> some View {
        switch id {
        case .insert:
            Menu {
                Button("New Page…") { newContentActions?.newPage() }
                if let newPost = newContentActions?.newPost {
                    Button("New Post…") { newPost() }
                }
                if let newCollection = newContentActions?.newCollection {
                    Button("New Collection Entry…") { newCollection() }
                }
                if let canvas = model.preview.wysiwygCanvas {
                    WYSIWYGBlockMenuItems(canvas: canvas)
                }
            } label: {
                Label("Insert", systemImage: "plus")
            }
            .help("Add a new page, post, collection entry, or block")
            .accessibilityIdentifier(AXID.toolbar(.insert))

        case .sync:
            // A site has a team or iCloud sync, never both.
            if let status = model.team.status {
                SharedSiteStatusView(status: status) { model.team.checkNow() }
                    .accessibilityIdentifier(AXID.toolbar(.sync))
            } else {
                SyncStatusView(model: model.sync)
                    .accessibilityIdentifier(AXID.toolbar(.sync))
            }

        case .saveStatus:
            SaveStatusView(status: model.saveStatus) {
                Task { await model.saveAllEdits() }
            }
            .accessibilityIdentifier(AXID.toolbar(.saveStatus))

        case .publishStatus where model.team.status != nil:
            let publish = model.team.publish
            SharedSitePublishStatusView(
                hasChanges: !publish.review.isEmpty, live: publish.live,
                onPublish: { model.publishing.deploySite() }, onShowFailure: { publish.liveFailurePresented = true })
                .accessibilityIdentifier(AXID.toolbar(.publishStatus))

        case .publishStatus:
            PublishStatusView(
                status: model.publishing.publishStatus,
                lastPublished: model.deploy.lastPublished,
                canShowBlockedDetails: model.deploy.hasBlockedDetails,
                onShowBlockedDetails: { model.deploy.presentBlocked() },
                onResume: { model.publishing.resumePublishing() },
                liveVersionDate: model.publishing.liveVersionDate,
                onShowEarlierVersions: model.publishing.canShowEarlierVersions ? { model.publishing.showEarlierVersions() } : nil
            )
            .accessibilityIdentifier(AXID.toolbar(.publishStatus))

        case .pageWeight:
            PageWeightChipView(
                // The chip is about the page in the preview, so it steps aside for the other panes.
                page: model.mainPaneMode == .preview ? model.pageWeight.page : nil,
                measurement: model.pageWeight.measurement,
                auditHasFinding: model.auditHasPageWeightFinding,
                canRunAudit: model.canRunAudit,
                onShowAudit: { model.audit.sheetPresented = true },
                onRunAudit: { model.auditSite() }
            )
            .accessibilityIdentifier(AXID.toolbar(.pageWeight))

        case .securityReports:
            SecurityReportsBadgeView(
                model: model.securityReports,
                onRecheck: { model.recheckSecurityReports() },
                onViewAll: { model.openWebsiteSettings(landOn: .securityReports) }
            )
            .accessibilityIdentifier(AXID.toolbar(.securityReports))

        case .openInBrowser:
            Button {
                model.openPreviewInBrowser()
            } label: {
                Label("Open in Browser", systemImage: "arrow.up.forward.app")
            }
            .disabled(!model.canOpenPreviewInBrowser)
            .help("Open the live preview in your default browser")
            .accessibilityIdentifier(AXID.toolbar(.openInBrowser))

        case .previewAppearance:
            PreviewAppearanceMenu(preview: model.preview)
                .accessibilityIdentifier(AXID.toolbar(.previewAppearance))

        case .graph:
            Button {
                Task { await model.showGraph() }
            } label: {
                Label("Site Graph", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .help("Explore pages, layouts, components, collections, and assets")
            .accessibilityIdentifier(AXID.toolbar(.graph))

        case .backup:
            Button {
                model.backupSite()
            } label: {
                Label("Backup", systemImage: "externaldrive.fill.badge.icloud")
            }
            .disabled(!model.canRunBackup)
            .help(site.isValid
                  ? "Save this site's latest changes to its online backup"
                  : "Site is missing required files")
            .accessibilityIdentifier(AXID.toolbar(.backup))

        case .audit:
            Button {
                model.auditSite()
            } label: {
                if model.audit.isRunning {
                    Label("Auditing…", systemImage: "magnifyingglass")
                } else {
                    Label("Audit", systemImage: "checkmark.shield.fill")
                }
            }
            .disabled(!model.canRunAudit)
            .help(site.isValid && model.preview.canDeploy
                  ? "Run the structured accessibility audit against this site"
                  : site.isValid
                    ? "Open the preview first to start the runtime before auditing"
                    : "Site is missing required files")
            .accessibilityIdentifier(AXID.toolbar(.audit))

        case .harden:
            Button {
                model.domainTools.harden.openSheet()
            } label: {
                if model.domainTools.harden.isRunning {
                    Label("Hardening…", systemImage: "shield.lefthalf.filled")
                } else {
                    Label("Harden", systemImage: "shield.lefthalf.filled")
                }
            }
            .disabled(!model.domainTools.canRunHarden)
            .help(site.isValid
                  ? "Preview and apply Cloudflare security hardening for this site"
                  : "Site is missing required files")
            .accessibilityIdentifier(AXID.toolbar(.harden))

        case .aiSearch:
            Button {
                model.domainTools.aiSearch.openSheet()
            } label: {
                if model.domainTools.aiSearch.isRunning {
                    Label("Setting Up AI Search…", systemImage: "text.magnifyingglass")
                } else {
                    Label("AI Search", systemImage: "text.magnifyingglass")
                }
            }
            .disabled(!model.domainTools.canRunAISearch)
            .help(site.isValid
                  ? "Provision Cloudflare AI Search for this site"
                  : "Site is missing required files")
            .accessibilityIdentifier(AXID.toolbar(.aiSearch))

        case .domainConfigAudit:
            Button {
                model.domainTools.domainConfigAudit.openSheet()
            } label: {
                if model.domainTools.domainConfigAudit.isRunning {
                    Label("Checking Domain Config…", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    Label("Domain Config", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(!model.domainTools.canRunDomainConfigAudit)
            .help(site.isValid
                  ? "Check that this site's domain settings match what's live on Cloudflare"
                  : "Site is missing required files")
            .accessibilityIdentifier(AXID.toolbar(.domainConfigAudit))

        case .agentReadiness:
            Button {
                model.domainTools.agentReadiness.openSheet()
            } label: {
                if model.domainTools.agentReadiness.isRunning {
                    Label("Checking Agent Readiness…", systemImage: "sparkle.magnifyingglass")
                } else {
                    Label("Agent Readiness", systemImage: "sparkle.magnifyingglass")
                }
            }
            .disabled(!model.domainTools.canRunAgentReadiness)
            .help(site.isValid
                  ? "Check Cloudflare's Agent Readiness score for this site's published URL"
                  : "Site is missing required files")
            .accessibilityIdentifier(AXID.toolbar(.agentReadiness))

        case .onionRouting:
            Button {
                model.domainTools.onionRouting.openSheet()
            } label: {
                Label("Onion Routing", systemImage: "network")
            }
            .disabled(!model.domainTools.canRunOnionRouting)
            .help(site.isValid
                  ? "Let visitors reach this site from Tor Browser"
                  : "Site is missing required files")
            .accessibilityIdentifier(AXID.toolbar(.onionRouting))

        case .domain:
            Button {
                model.domainTools.domain.openSheet()
            } label: {
                Label("Domain", systemImage: "globe")
            }
            .disabled(!model.domainTools.canOpenDomain)
            .help("View and manage your address's settings")
            .accessibilityIdentifier(AXID.toolbar(.domain))

        case .integration:
            Button {
                model.assistants.openIntegrationWizard()
            } label: {
                Label("Add Integration…", systemImage: "puzzlepiece.extension")
            }
            .disabled(!model.assistants.hasSite)
            .help("Set up a third-party integration for this site")
            .accessibilityIdentifier(AXID.toolbar(.integration))

        case .siriReadiness:
            Button {
                model.assistants.openSiriReadiness()
            } label: {
                Label("Siri AI Readiness", systemImage: "waveform")
            }
            .disabled(!model.assistants.canOpenSiriReadiness)
            .help("Check whether Siri workflows are ready for this site")
            .accessibilityIdentifier(AXID.toolbar(.siriReadiness))

        case .relatedPages:
            Button {
                model.relatedPagesPresented.toggle()
            } label: {
                Label("Related Pages", systemImage: model.relatedPagesPresented
                      ? "link.badge.plus" : "link")
            }
            .help(model.relatedPagesPresented ? "Hide related pages" : "Show related pages")
            .accessibilityIdentifier(AXID.toolbar(.relatedPages))

        case .styleGuide:
            Button {
                model.assistants.openStyleGuide()
            } label: {
                Label("Style Guide", systemImage: "textformat.abc")
            }
            .help("See and edit this site's learned writing, image, and naming conventions")
            .accessibilityIdentifier(AXID.toolbar(.styleGuide))

        case .github:
            if let remote = model.publish.existingRemote {
                let onGitHub = remote.host == .github
                Button {
                    NSWorkspace.shared.open(remote.url)
                } label: {
                    Label(onGitHub ? "View on GitHub" : "View on Cloudflare", systemImage: "arrow.up.forward.square")
                }
                .help(onGitHub ? "Open this site's GitHub repository" : "Open the Cloudflare account that has this site's copy")
                .accessibilityIdentifier(AXID.toolbar(.github))
            } else {
                let toGitHub = siteCopyHost == .github
                let help: LocalizedStringKey = toGitHub
                    ? "Publish a private copy of this site to your GitHub account"
                    : "Keep a private copy of this site in your Cloudflare account"
                Button {
                    model.publish.publish(siteID: site.id, source: site.sourceDirectory, repoName: site.name, to: siteCopyHost)
                } label: {
                    Label(toGitHub ? "Publish to GitHub" : "Keep a Copy on Cloudflare", systemImage: "square.and.arrow.up.on.square")
                }
                .disabled(!model.canKeepCopy)
                .help(site.isValid ? help : "Site is missing required files")
                .accessibilityIdentifier(AXID.toolbar(.github))
            }

        case .deploy:
            HStack(spacing: 8) {
                HealthBadgeView(
                    model: model.health,
                    onRecheck: { model.recheckHealth() },
                    onAskAssistant: {
                        guard let chat = model.chat else { return }
                        model.chatPresented = true
                        chat.send(SiteWindowModel.healthAssistantPrompt, includesSelection: false)
                    },
                    onFixPunctuation: { await model.fixFindingPunctuation($0) }
                )
                Button {
                    model.publishing.deploySite()
                } label: {
                    Label("Publish Site", systemImage: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canRunDeploy)
                .help(site.isValid && model.preview.canDeploy
                      ? "Build, scan, and publish this site to Cloudflare"
                      : site.isValid
                        ? "Open the preview first to start the runtime before publishing"
                        : "Site is missing required files")
                .accessibilityIdentifier(AXID.toolbar(.deploy))
            }

        case .chat:
            // #2318: a dot while assistant proposals wait and the chat panel (where their cards
            // live) is hidden — e.g. a description for an image dropped on the live page.
            let proposalsWaiting = !model.chatPresented && !model.assistantProposals.pending.isEmpty
            Button {
                model.toggleChat()
            } label: {
                Label {
                    Text("Chat")
                } icon: {
                    Image(systemName: model.chatPresented
                        ? "bubble.left.and.bubble.right.fill"
                        : "bubble.left.and.bubble.right")
                        .overlay(alignment: .topTrailing) {
                            if proposalsWaiting {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 3, y: -3)
                            }
                        }
                }
            }
            .help(proposalsWaiting ? Text("Show chat to review a suggestion")
                  : (model.chatPresented ? Text("Hide chat panel") : Text("Show chat panel")))
            .accessibilityValue(proposalsWaiting ? Text("Suggestion waiting") : Text(""))
            .accessibilityIdentifier(AXID.toolbar(.chat))

        case .wysiwygPalette:
            Button {
                showWYSIWYGPalette.toggle()
            } label: {
                Label("Block Palette", systemImage: "square.grid.2x2")
            }
            .disabled(!model.preview.isEditModeEnabled)
            .help("Show or hide the block palette")
            .accessibilityIdentifier(AXID.toolbar(.wysiwygPalette))

        case .setupTasks:
            // Same toggle as View ▸ Show/Hide Setup Tasks (⌥⌘K); the shortcut lives on the menu
            // item only, so it isn't registered twice.
            Button {
                activateInspector(.setup)
            } label: {
                Label("Setup Tasks", systemImage: "checklist")
            }
            .help("Show or hide setup tasks")
            .accessibilityIdentifier(AXID.toolbar(.setupTasks))

        case .websiteInspector:
            Button {
                toggleWebsiteInspector()
            } label: {
                Label("Website Inspector", systemImage: "globe")
            }
            .help("Show or hide the website inspector")
            .accessibilityIdentifier(AXID.toolbar(.websiteInspector))

        case .inspector:
            // #2318: a dot on the icon while an assistant suggestion waits for the selected block
            // and the selection inspector is closed — the card lives in the inspector, so without
            // this a sighted owner with the panel hidden would never learn it exists.
            let suggestionWaiting = model.preview.wysiwygCanvas?.selectedBlockHasPendingSuggestion == true
                && !(inspectorShown && activeInspector == .selection)
            Button {
                toggleSelectionInspector()
            } label: {
                Label {
                    Text("Inspector")
                } icon: {
                    Image(systemName: "sidebar.right")
                        .overlay(alignment: .topTrailing) {
                            if suggestionWaiting {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 3, y: -3)
                            }
                        }
                }
            }
            .disabled(model.inspectorSelection == nil)
            .help(suggestionWaiting ? Text("Show the inspector to review a suggestion") : Text("Show or hide the inspector"))
            .accessibilityValue(suggestionWaiting ? Text("Suggestion waiting") : Text(""))
            .accessibilityIdentifier(AXID.toolbar(.inspector))
        }
    }

    @ViewBuilder
    private func siteUI(for site: SiteStore.Site) -> some View {
        // Shared with `SiteSearchFieldModifier` below (#1126): search-field activation is
        // another "substantial toolbar re-layout while the inspector is presented" trigger for
        // the same macOS 27 beta AppKit constraint-update storm as the pane-switch case, so it
        // needs the same presented-state read the `.inspector(isPresented:)` modifier itself
        // uses, not a copy that could drift out of sync.
        let inspectorPresented = Binding(
            get: {
                websiteInspectorVisible
                    || (inspectorShown && activeInspector == .setup)
                    || (inspectorShown && activeInspector == .selection && model.inspectorSelection != nil)
            },
            set: { newValue in
                // Swallow a write-back scheduled under an activation that's since been switched
                // away from — see `suppressNextInspectorWriteBack`'s doc comment (#714 v2 slice 1
                // fix round 1, Important 1).
                guard !suppressNextInspectorWriteBack else { return }
                // Same idea, for the collapse that a pane-swap suspension triggers: the panel goes
                // away because the app withheld it for one transaction, not because the user closed
                // it, so persisting the resulting `isPresented = false` would turn a temporary
                // suspension into a permanent preference change — precisely the regression fix
                // round 5 shipped by routing the dismissal through `activateInspector` (#714 v2
                // slice 1 fix round 6, Important 1).
                guard !websiteInspectorSuspended else { return }
                // The website inspector always has content, so while it's the active panel a
                // write-back really is the user's own show/hide. Selection keeps the #968 guard:
                // never persist an auto-hide caused by a transient-nil selection.
                // The setup task list (#2312) always has content too.
                if activeInspector == .website || activeInspector == .setup || model.inspectorSelection != nil {
                    inspectorShown = newValue
                }
            }
        )

        windowModifiers(
            over: Group {
                if SiteShellFlag.isEnabled {
                    shellChrome(for: site, inspectorPresented: inspectorPresented)
                } else {
                    legacyChrome(for: site, inspectorPresented: inspectorPresented)
                }
            },
            for: site,
            inspectorPresented: inspectorPresented
        )
    }

    /// Sidebar column content, shared verbatim by the legacy `NavigationSplitView` and the
    /// AppKit shell (#1699 slice 1). `navigationSplitViewColumnWidth` stays at the legacy
    /// call site — the shell expresses the same limits as `NSSplitViewItem` thicknesses.
    @ViewBuilder
    private func sidebarColumn(for site: SiteStore.Site) -> some View {
        if let navigator = model.navigator {
            SiteNavigatorView(
                model: navigator,
                previewHasKeyboardFocus: model.preview.hasKeyboardFocus,
                onDeleteRequested: { item in
                    contentDeleteTitle = "Delete “\(item.title)”?"
                    model.contentActions.deleteConfirmation = item
                },
                onDuplicateRequested: { item in
                    Task { await model.contentActions.duplicate(id: item.id) }
                },
                onRepurposeRequested: { item in
                    Task { await model.assistants.presentRepurpose(postRowID: item.id) }
                },
                onPublishRequested: { item in
                    Task { await model.contentActions.publish(id: item.id) }
                },
                onUnpublishRequested: { item in
                    Task { await model.contentActions.unpublish(id: item.id) }
                }
            )
                .onChange(of: navigator.selection) { _, newID in
                    model.applyNavigatorSelection(newID)
                }
                .onChange(of: navigator.routeIDs) { _, _ in model.navigatorRowsDidChange() }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The legacy SwiftUI chrome — exactly the pre-#1699 structure, now fed by the shared
    /// column builders. Removed in slice 3.
    private func legacyChrome(for site: SiteStore.Site, inspectorPresented: Binding<Bool>) -> some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { sidebarVisible ? .all : .detailOnly },
            set: { sidebarVisible = ($0 != .detailOnly) }
        )) {
            sidebarColumn(for: site)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
        } detail: {
            detailColumn(for: site)
        }
        .inspector(isPresented: inspectorPresented) {
            inspectorContent
                .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
        }
    }

    /// The AppKit shell chrome (#1699 Stage 3 slice 1) — same columns, negotiation-free by
    /// construction; see `SiteShellSplitController`'s doc comment. Since slice 2 it also carries
    /// this window's toolbar wiring: the same `toolbarItemContent(_:site:)` the legacy toolbar
    /// renders, a native Insert menu, and the shell's own search field.
    private func shellChrome(for site: SiteStore.Site, inspectorPresented: Binding<Bool>) -> some View {
        // Re-point the shim's closures at this evaluation's `self` rather than rebuilding it —
        // see `ShellInsertMenuActions`' doc comment.
        let actions = shellInsertActions
        actions.onNewPage = { newContentActions?.newPage() }
        actions.onNewPost = { newContentActions?.newPost?() }
        actions.onNewCollection = { newContentActions?.newCollection?() }
        actions.onInsertBlock = { entry in
            guard let canvas = model.preview.wysiwygCanvas else { return }
            Task { await canvas.insertBlock(entry.item) }
        }

        return SiteShellView(
            sidebarVisible: $sidebarVisible,
            inspectorPresented: inspectorPresented,
            // Captured once, in `makeNSViewController`, and read for the window's lifetime: both
            // closures reach live state through `@State` storage that outlives any single `body`
            // evaluation — the same property `body`'s own `onAppear` seam relies on. `model.site`
            // rather than the captured `site` for the same reason: the capture is frozen at the
            // first evaluation, so a site that is later renamed or invalidated would keep
            // rendering the old value in `toolbarItemContent`'s `site.isValid` help strings. The
            // parameter is the fallback for the window's pre-load moment.
            //
            // What makes that re-read actually happen is `HostedToolbarItemContent`: the delegate
            // calls this closure from *its* `body`, not at item-construction time, so each
            // evaluation reads today's `model.site` and every `model.*` read inside
            // `toolbarItemContent` registers as an `@Observable` dependency (#1699 slice 2,
            // final-review fix — before it, each item rendered one frozen snapshot forever).
            itemView: { id in AnyView(self.toolbarItemContent(id, site: self.model.site ?? site)) },
            insertMenuItems: {
                Self.shellInsertMenuItems(
                    actions: actions,
                    blockPalette: self.model.preview.wysiwygCanvas?.blockPalette ?? [],
                    typedContent: self.model.editingSurfaces.typedContent)
            },
            searchItem: shellSearchItem
        ) {
            sidebarColumn(for: site)
        } content: {
            detailColumn(for: site)
        } inspector: {
            inspectorContent
        }
    }

    /// Detail column content — banner, palette │ main pane │ chat │ related-pages, drawers —
    /// shared verbatim by both chromes (#1699 slice 1).
    @ViewBuilder
    private func detailColumn(for site: SiteStore.Site) -> some View {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    // Non-blocking conflict banner (#881): docked above the content, never a
                    // sheet/alert, so the site stays fully editable while it's showing.
                    if model.sync.bannerPresented {
                        SyncConflictBannerView(
                            fileCount: (model.sync.conflict?.conflictedPaths.count ?? 0) + model.sync.quarantinedFiles.count,
                            onResolve: { model.sync.openResolutionSheet() },
                            onDismiss: { model.sync.dismissBanner() }
                        )
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                    // Non-blocking site-update notice (#1962): what Anglesite applied at open —
                    // scripts it maintains, dependency bumps — phrased about the site, with the
                    // file/package detail behind a Details popover. Replaces the two blocking
                    // sheets that used to ask the owner to adjudicate these.
                    if let notice = model.siteUpdateNotice {
                        SiteUpdateNoticeBannerView(
                            notice: notice,
                            asksToPublish: model.siteUpdateAsksToPublish,
                            canPublish: model.canRunDeploy,
                            onPublish: { model.publishing.deploySite() },
                            onDismiss: { model.dismissSiteUpdateNotice() }
                        )
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                    // EmDash sites (#2097): pages the render backstop is holding back from readers.
                    if model.showsWithheldPagesNotice {
                        WithheldPagesBannerView(
                            pages: model.withheldPages,
                            canOpenEmDash: model.canOpenEmDash,
                            onOpenEmDash: { model.openEmDash() },
                            onDismiss: { model.dismissWithheldPagesNotice() }
                        )
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                    HStack(spacing: 0) {
                        // Leading tool panel (#1588 Task 20): same Divider + fixed-width +
                        // transition convention the trailing chat/related-pages panels below use,
                        // just anchored on the leading edge since this is a palette next to the
                        // canvas rather than an auxiliary content panel.
                        if showWYSIWYGPalette, model.preview.isEditModeEnabled {
                            WYSIWYGPaletteView(entries: model.preview.wysiwygCanvas?.blockPalette ?? []) { entry in
                                Task { await model.preview.wysiwygCanvas?.insertBlock(entry.item) }
                            }
                            .frame(width: 220)
                            .transition(reduceMotion
                                ? .opacity
                                : .move(edge: .leading).combined(with: .opacity))
                            Divider()
                        }
                        mainPane(for: site)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if model.chatPresented, let chat = model.chat {
                            Divider()
                            ChatView(model: chat, revealCitation: { path in model.revealCitationInGraph(path) })
                                .frame(width: 420)
                                .transition(reduceMotion
                                    ? .opacity
                                    : .move(edge: .trailing).combined(with: .opacity))
                        }
                        if model.relatedPagesPresented {
                            Divider()
                            RelatedPagesPanel(model: model.relatedPages)
                                .frame(width: 320)
                                .transition(reduceMotion
                                    ? .opacity
                                    : .move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(.easeInOut(duration: 0.18), value: model.chatPresented)
                    .animation(.easeInOut(duration: 0.18), value: model.relatedPagesPresented)
                    .animation(.easeInOut(duration: 0.18), value: showWYSIWYGPalette)
                }
                if model.deploy.drawerPresented {
                    DeployDrawerView(
                        model: model.deploy, siteName: site.name,
                        onConnectDomain: { model.domainTools.connectDomain.openSheet() },
                        onOpenSocialSettings: { model.openWebsiteSettings(landOn: .social) }
                    )
                        .transition(reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity))
                        .shadow(radius: 8, y: -2)
                } else if model.backup.drawerPresented {
                    // Backup and deploy can't both run at once (each disables the other's
                    // button while running), but a stale completed-deploy drawer might still
                    // be on screen when a backup finishes. Deploy wins the z-order — its
                    // drawer carries the more critical "your deploy URL" payload.
                    BackupDrawerView(model: model.backup, siteName: site.name)
                        .transition(reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity))
                        .shadow(radius: 8, y: -2)
                }
            }
            // Moved inside the column (#1699 slice 1): `.animation(value:)` on an ancestor
            // does not cross an `NSHostingController` boundary, so on a shell ancestor the
            // drawer transitions would stop animating. Inside the column it serves both
            // chromes.
            .animation(.easeInOut(duration: 0.18), value: model.deploy.drawerPresented)
            .animation(.easeInOut(duration: 0.18), value: model.backup.drawerPresented)
    }

    /// Everything the window attaches after the chrome — titles, toolbar, search, sheets,
    /// drop targets, overlays — shared by both chromes (#1699 slice 1). Split out of
    /// `siteUI(for:)` so the chrome branch stays inside the type-checking budget.
    private func windowModifiers(
        over chrome: some View, for site: SiteStore.Site, inspectorPresented: Binding<Bool>
    ) -> some View {
        @Bindable var bindableModel = model
        // Title/document/role chrome — identical for both chromes, so it's held as its own value
        // and the flag branch below slots in at exactly the position the previously unbranched
        // chain put the toolbar and search modifiers. Keeping that position byte-for-byte is the
        // point: with the flag off, `titledChrome` + the `else` branch reproduce the old chain
        // modifier for modifier, in order.
        let titledChrome = chrome
        .navigationTitle(model.preview.editingPageTitle ?? site.name)
        .navigationSubtitle(model.preview.readyURL?.absoluteString ?? "")
        // Titlebar proxy icon (#521): ⌘-click shows the package's path, and the icon drags as the
        // `.anglesite` package itself. The window's security-scoped grant already covers the URL.
        // While WYSIWYG edit mode is active (#1588 Task 18), both title and proxy icon instead
        // point at the specific page being edited inside `Source/`.
        .navigationDocument(model.preview.editingPageSourceURL ?? site.packageURL)
        // Titlebar edited-dot (#1588 Task 17): reflects uncommitted in-memory WYSIWYG ops against
        // the stub backend, not a real git-dirty state — see `WindowEditedStateBridge`'s doc comment.
        .background(WindowEditedStateBridge(isEdited: model.preview.wysiwygCanvas?.hasUncommittedOps ?? false))
        .background(WindowSheetBridge(model: model))
        .modifier(SetupWizardSheet(model: model))
        // Leading title, free center — the document-style layout (Pages/Freeform). No `.principal`
        // item occupies that center anymore: Editor/Graph/Cleanup are drill-in takeovers reached
        // by opening a file or a Website-menu command, not a toolbar-centered mode switch.
        .toolbarRole(.editor)

        return Group {
            if SiteShellFlag.isEnabled {
                // `SiteShellSplitController` owns this window's real `NSToolbar` (#1699 slice 2),
                // so the SwiftUI toolbar/search chain below must not also run: a second,
                // SwiftUI-owned toolbar would either be silently dropped or fight the shell for
                // `window.toolbar`. What `.searchable` does *besides* minting a toolbar item
                // still has to happen, though — it's what makes any search field work at all —
                // so `SiteSearchFieldModifier`'s two non-toolbar jobs are restated here against
                // the shell's own `NSSearchToolbarItem`: the debounced search driver (whose
                // results `SiteShellSearchToolbarItem` observes to raise its suggestions menu),
                // and the ⇧⌘F focus action the Find command reads.
                //
                // The focus action deliberately drops `SiteSearchFieldModifier`'s
                // `AppKitConstraintStormMitigation` inspector-dismiss dance. That mitigation is
                // for #1126: activating a SwiftUI `.searchable` field inserts its scope bar, and
                // that toolbar re-layout, coalesced with a presented SwiftUI inspector, is what
                // storms. Neither half exists here — the shell's scopes live in the field's own
                // `searchMenuTemplate` (no bar to insert), and the inspector is an
                // `NSSplitViewItem`, not a SwiftUI `.inspector`. Dismissing the panel to focus a
                // search field would be a gratuitous, visible side effect under this chrome.
                titledChrome
                    .task(id: model.search.request) { await model.search.search(siteID: site.id) }
                    .focusedSceneValue(\.siteSearchActions, SiteSearchActions(
                        focusSearchField: { shellSearchItem.beginSearchInteraction() }
                    ))
            } else {
                titledChrome
                // Customizable toolbar (#519): every item has a STABLE id — saved customizations key off
                // these strings, so renaming one silently discards users' layouts (the id set is frozen
                // by SiteToolbarItemIDTests in AnglesiteCoreTests). Items must also be
                // unconditional (no `if let` wrappers): identity-swapping or appearing/vanishing items
                // fight the customization palette, so state-dependent items render disabled instead.
                // Curated default ≈9 items (sync/securityReports often render empty); episodic
                // setup/maintenance actions ship hidden and live in the palette (View ▸ Customize
                // Toolbar…, added in #510).
                .toolbar(id: "site") {
                    // Leading, per Pages/Freeform convention for the content-creation `+` menu (#714 v2
                    // slice 3). The Blocks section (#714 v2 slice 4) reuses the exact same
                    // `WYSIWYGCanvasController.blockPalette`/`insertBlock(_:)` pair the block palette
                    // panel and Insert ▸ Component already call — see `InsertCommands.swift`'s identical
                    // `if let canvas = wysiwygCanvas { ... }` shape, the shared action layer spec §4 asks
                    // for. Present only in WYSIWYG edit mode (unlike the Block Palette toggle, this
                    // doesn't also depend on the palette panel's own visibility).
                    ToolbarItem(id: SiteToolbarItemID.insert.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.insert, site: site)
                    }

                    // iCloud sync status (#881): renders nothing for a package that isn't in iCloud
                    // Drive (`SyncStatusView` is an `EmptyView` when `!model.sync.isEligible`), so this
                    // item never widens a local-only site's toolbar.
                    ToolbarItem(id: SiteToolbarItemID.sync.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.sync, site: site)
                    }

                    // Whether the owner's work is saved (#2289): Saved / Edited / Saving… /
                    // Couldn't save. Kept beside, and separate from, the publish status.
                    ToolbarItem(id: SiteToolbarItemID.saveStatus.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.saveStatus, site: site)
                    }

                    // What visitors see right now (#2212): Live / Changes waiting / Publishing… /
                    // Waiting for connection / Not published / Couldn't publish.
                    ToolbarItem(id: SiteToolbarItemID.publishStatus.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.publishStatus, site: site)
                    }

                    // What a first visit to the page in the preview downloads (#2170). Renders
                    // nothing (an EmptyView) for a page that hasn't been measured.
                    ToolbarItem(id: SiteToolbarItemID.pageWeight.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.pageWeight, site: site)
                    }

                    // Open GitHub security advisories/Dependabot alerts (#975). Renders nothing (an
                    // EmptyView) for a clean site — see SecurityReportsBadgeView's doc comment.
                    ToolbarItem(id: SiteToolbarItemID.securityReports.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.securityReports, site: site)
                    }

                    ToolbarItem(id: SiteToolbarItemID.openInBrowser.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.openInBrowser, site: site)
                    }

                    // System / Light / Dark for the preview only; the site has no switch by default.
                    ToolbarItem(id: SiteToolbarItemID.previewAppearance.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.previewAppearance, site: site)
                    }

                    // — Palette-only items (View ▸ Customize Toolbar…) —

                    ToolbarItem(id: SiteToolbarItemID.graph.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.graph, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.graph.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.backup.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.backup, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.backup.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.audit.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.audit, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.audit.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.harden.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.harden, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.harden.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.aiSearch.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.aiSearch, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.aiSearch.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.domainConfigAudit.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.domainConfigAudit, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.domainConfigAudit.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.agentReadiness.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.agentReadiness, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.agentReadiness.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.onionRouting.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.onionRouting, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.onionRouting.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.domain.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.domain, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.domain.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.integration.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.integration, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.integration.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.siriReadiness.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.siriReadiness, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.siriReadiness.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.relatedPages.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.relatedPages, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.relatedPages.isDefaultVisible ? .visible : .hidden)

                    ToolbarItem(id: SiteToolbarItemID.styleGuide.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.styleGuide, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.styleGuide.isDefaultVisible ? .visible : .hidden)

                    // One stable item whose label/action reflects publish state — two swapping items
                    // would break saved customizations.
                    ToolbarItem(id: SiteToolbarItemID.github.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.github, site: site)
                    }
                    .defaultCustomization(SiteToolbarItemID.github.isDefaultVisible ? .visible : .hidden)

                    // — Default trailing cluster —

                    // Health badge and Deploy are one item: the badge is the readiness signal for the
                    // button it gates, so customization can never separate them.
                    ToolbarItem(id: SiteToolbarItemID.deploy.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.deploy, site: site)
                    }
                    .customizationBehavior(.reorderable)

                    ToolbarItem(id: SiteToolbarItemID.chat.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.chat, site: site)
                    }
                    // The shortcut (⌃⌘K, re-keyed from ⌘K per menu-bar spec §3) lives on View ▸
                    // Show/Hide Chat (#512) — a second registration here would recreate the
                    // duplicate-shortcut ambiguity #509 removed for ⌘S.

                    // Moved ahead of the two inspector toggles (#714 v2 slice 3 final review) so
                    // websiteInspector/inspector are genuinely last, per spec §4.
                    // Unconditional per the file's own toolbar-customization rule above: disabled (not
                    // hidden) outside Site ▸ Edit Page, so Customize Toolbar always shows it (#1588 Task 20).
                    ToolbarItem(id: SiteToolbarItemID.wysiwygPalette.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.wysiwygPalette, site: site)
                    }

                    // Setup tasks share the inspector panel, so the toggle sits with the other two.
                    ToolbarItem(id: SiteToolbarItemID.setupTasks.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.setupTasks, site: site)
                    }

                    // Far trailing, immediately before the selection inspector toggle (#714 v2 slice 3) —
                    // the Website inspector (Document analog) is always available, unlike `inspector`
                    // (Format analog) which disables with no selection, so this item never disables.
                    ToolbarItem(id: SiteToolbarItemID.websiteInspector.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.websiteInspector, site: site)
                    }

                    // Far trailing, adjacent to the inspector panel it controls (Pages/Freeform convention).
                    ToolbarItem(id: SiteToolbarItemID.inspector.rawValue, placement: .primaryAction) {
                        toolbarItemContent(.inspector, site: site)
                    }
                }
                // Trailing search field (#520). Not a `.toolbar(id:)` item: `.searchable` mints its own
                // toolbar item id, so it stays out of the frozen `SiteToolbarItemID` set and out of
                // users' saved customizations.
                .modifier(SiteSearchFieldModifier(
                    model: model.search,
                    siteID: site.id,
                    inspectorPresented: inspectorPresented,
                    activate: { hit in model.openSearchHit(hit) }
                ))
            }
        }
        .sheet(isPresented: $bindableModel.deploy.blockedPresented,
               onDismiss: { model.showPendingBlockedFindingPage() }) {
            if let findings = model.deploy.blockedFindings {
                BlockedDeploySheetView(
                    failures: findings.failures, warnings: findings.warnings,
                    onShowPage: { target in
                        model.pendingBlockedFinding = target
                        model.deploy.dismissBlocked()
                    },
                    onRemoveFile: { await model.removeFindingFile($0) },
                    onFixPunctuation: { await model.fixFindingPunctuation($0) },
                    phoneNumbers: model.phoneNumberActions
                ) {
                    model.deploy.dismissBlocked()
                }
            }
        }
        .sheet(isPresented: $bindableModel.deploy.tokenPromptPresented) {
            CloudflareOAuthSignInView(
                reason: model.deploy.replacesRefusedSignIn
                    ? String(localized: "The Cloudflare sign-in saved on this Mac doesn't work any more. Sign in again, and Anglesite publishes your site.")
                    : String(localized: "Publishing needs a one-time sign-in to your Cloudflare account."),
                tokenVerification: model.deploy.tokenVerification,
                signInHint: model.deploy.signInHint,
                onSignIn: { model.deploy.beginSignInWithCloudflare() },
                onCancel: { model.deploy.cancelTokenPrompt() })
        }
        .sheet(isPresented: $bindableModel.deploy.workerNameConflictPresented) {
            if case .workerNameConflict(let name) = model.deploy.phase {
                WorkerNameConflictSheetView(model: model.deploy, takenName: name) {
                    model.deploy.cancelWorkerNameConflictPrompt()
                }
            }
        }
        .sheet(isPresented: $bindableModel.deploy.workerTakeoverPresented) {
            if let question = model.deploy.workerTakeover {
                WorkerTakeoverSheetView(model: model.deploy, question: question)
            }
        }
        .sheet(isPresented: $bindableModel.deploy.domainConflictPresented) {
            if case .conflict(let hostname, let ownedBy) = model.deploy.domainAttachStatus {
                DomainConflictSheetView(hostname: hostname, ownedBy: ownedBy) {
                    model.deploy.dismissDomainConflict()
                }
            }
        }
        .sheet(isPresented: $bindableModel.deploy.activityPubHandleRenameConfirmationPresented) {
            if let change = model.deploy.activityPubHandleRenameChange {
                ActivityPubHandleRenameSheetView(model: model.deploy, change: change) {
                    model.deploy.cancelActivityPubHandleRenameConfirmation()
                }
            }
        }
        .sheet(isPresented: $bindableModel.deploy.domainConfigDriftPresented) {
            if case .domainConfigDrift(let findings) = model.deploy.phase {
                DomainConfigDriftSheetView(
                    findings: findings,
                    onReview: {
                        model.deploy.dismissDomainConfigDrift()
                        model.domainTools.domainConfigAudit.openSheet()
                    },
                    onDismiss: { model.deploy.dismissDomainConfigDrift() }
                )
            }
        }
        .sheet(isPresented: $bindableModel.deploy.licenseGatePresented) {
            LicenseGateSheetView(model: model.deploy)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: Bindable(model.deploy.websiteProof).isPresented) {
            WebsiteProofSheetView(model: model.deploy.websiteProof)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $bindableModel.deploy.workersPlanQuestionPresented) {
            EmDashWorkersPlanSheetView(model: model.deploy)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $bindableModel.audit.sheetPresented,
               onDismiss: { model.showPendingBlockedFindingPage() }) {
            AuditSheetView(
                model: model.audit,
                siteName: site.name,
                onRunAgain: { model.auditSite() },
                onShowElement: { model.pendingBlockedFinding = BlockedFindingTarget(element: $0) }
            )
        }
        .sheet(isPresented: $bindableModel.sync.resolutionSheetPresented) {
            SyncConflictResolutionSheetView(model: model.sync, siteName: site.name)
        }
        .sheet(isPresented: Bindable(model.domainTools).domainConfigAudit.sheetPresented) {
            DomainConfigAuditSheetView(model: model.domainTools.domainConfigAudit)
        }
        .sheet(isPresented: Bindable(model.domainTools).harden.sheetPresented) {
            HardenSheetView(model: model.domainTools.harden)
        }
        .sheet(isPresented: $bindableModel.qrCodes.sheetPresented) {
            QRCodeSheetView(model: model.qrCodes)
        }
        .sheet(item: Bindable(model.translations).adding) { page in
            AddTranslationSheet(model: model.translations, page: page)
        }
        .sheet(item: Bindable(model.translations.drafts).subject) { subject in
            TranslationDraftSheet(model: model.translations.drafts, subject: subject)
        }
        .sheet(isPresented: Bindable(model.domainTools).aiSearch.sheetPresented) {
            AISearchSheetView(model: model.domainTools.aiSearch, sourceDirectory: site.sourceDirectory)
        }
        .sheet(isPresented: Bindable(model.publishing).earlierVersions.sheetPresented, onDismiss: { model.publishing.earlierVersions.close() }) {
            EarlierVersionsSheetView(
                model: model.publishing.earlierVersions,
                siteURL: model.deploy.lastPublished?.url,
                isEmDashSite: model.showsOpenEmDash,
                onSignIn: { model.deploy.beginSignInWithCloudflare() })
        }
        .sheet(isPresented: Bindable(model.publishing).shareDraft.sheetPresented) {
            ShareDraftSheetView(
                model: model.publishing.shareDraft,
                isPublishingAutomatically: model.publishing.canPauseAutomaticPublishing,
                onPausePublishing: { model.publishing.pauseAutomaticPublishing() })
        }
        .sheet(isPresented: Bindable(model.domainTools).agentReadiness.sheetPresented) {
            AgentReadinessSheetView(model: model.domainTools.agentReadiness)
        }
        .sheet(isPresented: Bindable(model.domainTools).onionRouting.sheetPresented) {
            OnionRoutingSheetView(model: model.domainTools.onionRouting)
        }
        .sheet(isPresented: $bindableModel.kindPicker.isPresented) {
            SiteKindSheetView(model: model.kindPicker)
        }
        .sheet(isPresented: $bindableModel.safariVerification.sheetPresented) {
            SafariVerificationSheetView(
                model: model.safariVerification,
                onRun: { model.runSafariVerification() }
            )
        }
        .sheet(isPresented: Binding(
            get: { model.assistants.styleGuide?.sheetPresented ?? false },
            set: { model.assistants.styleGuide?.sheetPresented = $0 }
        )) {
            if let styleGuide = model.assistants.styleGuide {
                ProjectStyleGuideView(model: styleGuide, siteName: site.name)
            }
        }
        .sheet(isPresented: Bindable(model.domainTools).domain.sheetPresented, onDismiss: { model.domainTools.domainSheetDidClose() }) {
            DomainSheetView(model: model.domainTools.domain)
        }
        .sheet(isPresented: Bindable(model.domainTools).connectDomain.sheetPresented, onDismiss: { model.connectDomainSheetDidClose() }) {
            ConnectDomainSheetView(model: model.domainTools.connectDomain)
        }
        .sheet(isPresented: Bindable(model.social).mastodonMove.isPresented) {
            MastodonMoveSheetView(model: model.social.mastodonMove)
        }
        .sheet(isPresented: Bindable(model.social).oldPosts.isPresented) {
            OldPostsSheetView(model: model.social.oldPosts)
        }
        .sheet(isPresented: Bindable(model.domainTools).buyDomain.sheetPresented, onDismiss: { model.setupStepDidFinish(.connectDomain) }) {
            BuyDomainSheetView(model: model.domainTools.buyDomain)
        }
        .sheet(isPresented: $bindableModel.publish.sheetPresented) {
            PublishSheet(model: model.publish, siteName: site.name)
        }
        // #1959: a publish or backup the source push gate refused shows the same no-override
        // sheet a blocked deploy does — one presentation for every "this can't leave your Mac
        // yet" outcome.
        .sheet(isPresented: $bindableModel.publish.blockedPresented,
               onDismiss: { model.showPendingBlockedFindingPage() }) {
            if case .blocked(let failures, let warnings) = model.publish.phase {
                BlockedDeploySheetView(
                    failures: failures, warnings: warnings,
                    onShowPage: { target in
                        model.pendingBlockedFinding = target
                        model.publish.dismissBlocked()
                    },
                    onRemoveFile: { await model.removeFindingFile($0) },
                    onSnapshot: { model.publish.publishCurrentFilesOnly() },
                    onFixPunctuation: { await model.fixFindingPunctuation($0) },
                    phoneNumbers: model.phoneNumberActions
                ) {
                    model.publish.dismissBlocked()
                }
            }
        }
        .sheet(isPresented: $bindableModel.backup.blockedPresented,
               onDismiss: { model.showPendingBlockedFindingPage() }) {
            if case .blocked(let failures, let warnings) = model.backup.phase {
                BlockedDeploySheetView(
                    context: .backup, failures: failures, warnings: warnings,
                    onShowPage: { target in
                        model.pendingBlockedFinding = target
                        model.backup.dismissBlocked()
                    },
                    onRemoveFile: { await model.removeFindingFile($0) },
                    onSnapshot: { model.backup.backupCurrentFilesOnly() },
                    onFixPunctuation: { await model.fixFindingPunctuation($0) },
                    phoneNumbers: model.phoneNumberActions
                ) {
                    model.backup.dismissBlocked()
                }
            }
        }
        .modifier(SharedSitePublishSheets(model: model))
        .sheet(isPresented: $bindableModel.publish.tokenPromptPresented) {
            GitHubTokenPromptView(model: model.publish) {
                model.publish.cancelTokenPrompt()
            }
        }
        .sheet(isPresented: $bindableModel.publish.cloudflareSignInPresented, onDismiss: {
            model.publish.cloudflareSignInSheetClosed()
        }) {
            CloudflareOAuthSignInView(
                reason: model.publish.cloudflareSignInReason,
                tokenVerification: model.publish.cloudflareVerification,
                signInHint: model.publish.cloudflareSignInHint,
                onSignIn: { model.publish.beginCloudflareSignIn() },
                onCancel: { model.publish.cancelCloudflareSignIn() },
                onUseGitHub: { model.publish.useGitHubInstead() })
        }
        // Every way the sheet closes (Cancel, Escape, the window closing) clears the parked
        // publish and stops the sign-in together.
        .sheet(isPresented: $bindableModel.publish.signInPresented, onDismiss: {
            model.publish.cancelSignIn()
        }) {
            if let signIn = model.publish.gitHubSignIn {
                GitHubSignInView(model: signIn) {
                    model.publish.cancelSignIn()
                }
            }
        }
        .sheet(item: Bindable(model.assistants).siriReadinessModel) { readinessModel in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Siri AI readiness for “\(site.name)”.")
                            .font(.caption).foregroundStyle(.secondary)
                        SiriReadinessList(model: readinessModel)
                    }
                    .padding()
                }
                .frame(minWidth: 420, minHeight: 260)
                .navigationTitle("Siri AI Readiness")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { model.assistants.siriReadinessModel = nil }
                    }
                }
            }
        }
        .sheet(item: $bindableModel.dependencyUpdateModel) { updateModel in
            NavigationStack {
                List {
                    if !updateModel.offers.updates.isEmpty {
                        Section("Dependency Updates") {
                            ForEach(updateModel.offers.updates, id: \.name) { offer in
                                LabeledContent(offer.name) {
                                    Text("\(offer.currentRange) → \(offer.offeredRange)")
                                        .font(.system(.body, design: .monospaced))
                                }
                            }
                        }
                    }
                    if !updateModel.offers.additions.isEmpty {
                        Section("New Dependencies") {
                            ForEach(updateModel.offers.additions, id: \.name) { offer in
                                LabeledContent {
                                    Text(offer.offeredRange)
                                        .font(.system(.body, design: .monospaced))
                                } label: {
                                    Label(offer.name, systemImage: "plus.circle")
                                }
                            }
                        }
                    }
                    // #1440: bumps held back because one of the site's own packages (one the
                    // template doesn't manage) can't work with the newer version yet. Shown as
                    // information, not a choice — applying one would leave the site unable to
                    // install its dependencies at all, and the app doesn't delegate decisions
                    // it already knows the answer to.
                    if !updateModel.offers.heldUpdates.isEmpty {
                        Section("Not Updated") {
                            ForEach(updateModel.offers.heldUpdates, id: \.offer.name) { held in
                                VStack(alignment: .leading, spacing: 4) {
                                    LabeledContent(held.offer.name) {
                                        Text("stays at \(held.offer.currentRange)")
                                            .font(.system(.body, design: .monospaced))
                                    }
                                    Text(DependencyUpdateModel.heldCopy(for: held))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .navigationTitle("Dependency Updates Available")
                .toolbar {
                    if updateModel.isHeldBackOnly {
                        // Nothing to apply — a lone acknowledge still routes through
                        // `update()` so the version stamp lands and the sheet doesn't
                        // re-nag on every site open.
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { updateModel.update() }
                        }
                    } else {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Skip") { updateModel.skip() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Update") { updateModel.update() }
                        }
                    }
                }
            }
            .frame(minWidth: 420, minHeight: 260)
            // Presented only by the Security Reports "Update available" action (#975) since #1962
            // — the site-open dependency check applies its offers directly and reports through the
            // non-blocking `SiteUpdateNoticeBannerView` instead. Nothing suspends on this sheet, so
            // an outside-tap dismissal is simply a Skip.
        }
        .sheet(item: $bindableModel.securityTxtMigrationModel) { migrationModel in
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Hand-Authored security.txt Found")
                        .font(.headline)
                    Text("This site publishes a security.txt Anglesite didn't generate. Adopt it so Anglesite keeps it current going forward, or leave it as yours to maintain.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Preserve as Hand-Authored") { migrationModel.preserve() }
                        Spacer()
                        Button("Adopt as Generated") { migrationModel.adopt() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding()
                .navigationTitle("security.txt")
            }
            .frame(minWidth: 420, minHeight: 220)
            // The one site-open sheet that still suspends `loadAndStart()` (#1962): it awaits a
            // `CheckedContinuation` that only Adopt/Preserve resume. Block outside-tap/swipe
            // dismissal so those two buttons are structurally the only way out.
            .interactiveDismissDisabled()
        }
        .sheet(item: Bindable(model.assistants).copyEditModel) { reportModel in
            CopyEditReportView(model: reportModel)
        }
        .sheet(item: Bindable(model.assistants).socialPlanModel) { planModel in
            SocialPlanView(model: planModel)
        }
        .sheet(item: Bindable(model.assistants).repurposeModel) { repurposeModel in
            RepurposeView(model: repurposeModel)
        }
        .sheet(item: Bindable(model.domainTools).emailSetupModel, onDismiss: { model.setupStepDidFinish(.email) }) { setupModel in
            EmailSetupSheetView(model: setupModel, onDone: { model.domainTools.emailSetupModel = nil })
        }
        .sheet(item: Bindable(model.assistants).experimentStatsModel) { statsModel in
            ExperimentStatsSheetView(
                model: statsModel,
                deployModel: model.deploy,
                deploySite: { model.publishing.deploySite() },
                deployUnavailableReason: {
                    model.publishing.experimentPublishUnavailableReason(sourceDirectory: statsModel.sourceDirectory)
                },
                onDone: { model.assistants.experimentStatsModel = nil },
                enterGoalPickMode: {
                    model.preview.webView?.evaluateJavaScript("window.anglesite?._enterGoalPickMode?.()")
                },
                exitGoalPickMode: {
                    model.preview.webView?.evaluateJavaScript("window.anglesite?._exitGoalPickMode?.()")
                }
            )
        }
        .sheet(item: Bindable(model.assistants).designInterviewModel) { interviewModel in
            NavigationStack {
                DesignInterviewPanel(model: interviewModel)
                    .navigationTitle("Design Interview")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.assistants.designInterviewModel = nil }
                        }
                    }
            }
            .frame(minWidth: 640, minHeight: 420)
        }
        .sheet(item: Bindable(model.assistants).integrationWizardModel) { wizardModel in
            NavigationStack {
                IntegrationWizard(model: wizardModel, onClose: { model.assistants.integrationWizardModel = nil })
                    .navigationTitle("Add Integration")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { model.assistants.integrationWizardModel = nil }
                        }
                    }
            }
        }
        .sheet(item: Bindable(model.assistants).themeApplyWizardModel) { wizardModel in
            NavigationStack {
                ThemeApplyWizard(model: wizardModel, onDone: { model.assistants.themeApplyWizardModel = nil })
                    .navigationTitle("Apply a Theme")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { model.assistants.themeApplyWizardModel = nil }
                        }
                    }
            }
        }
        .sheet(item: Bindable(model.assistants).designSettingsModel) { settingsModel in
            DesignSettingsSheet(model: settingsModel, onClose: { model.assistants.designSettingsModel = nil })
        }
        // Leaving an editor whose save failed (#2289). Unlike Revert below, Keep Editing is the
        // Return-key default: the owner didn't ask to discard anything, and the lost edits have no
        // in-app recovery — the Ban dialog's exception, with the dead Esc that comes with it. The
        // setter has no side effect; each button answers the prompt itself, the same rule as the
        // delete confirmation below.
        .alert(
            "Couldn't save your changes",
            isPresented: Binding(get: { model.failedSaveLeavePrompt != nil }, set: { _ in })
        ) {
            Button("Keep Editing", role: .cancel) { model.resolveFailedSaveLeave(discard: false) }
                .keyboardShortcut(.defaultAction)
            Button("Discard Changes", role: .destructive) { model.resolveFailedSaveLeave(discard: true) }
        } message: {
            if let prompt = model.failedSaveLeavePrompt {
                Text("If you leave, the changes that couldn't be saved are lost. \(prompt.message)")
            }
        }
        // Revert is the Return-key default (#1736), the same shape as the delete sheet below (#1733):
        // SwiftUI gives a `.destructive` button no key equivalent, so without it the alert had no
        // default button at all — Return did nothing and only Esc worked. An NSAlert button holds a
        // single key equivalent, so Cancel can own Return *or* Esc, never both; putting the default
        // on Cancel silently kills Esc (verified with an isolated SwiftUI probe). Return-confirms is also
        // how the system's own Revert sheet (TextEdit) behaves. Cancel keeps Esc via its `.cancel`
        // role. The one deliberate exception is `ModerationView`'s Ban dialog, whose action has no
        // in-app recovery at all, so it takes Cancel-default and the dead Esc that comes with it.
        .alert("Revert to the last saved version?", isPresented: $bindableModel.revertConfirmationPresented) {
            Button("Revert", role: .destructive) { Task { await model.confirmRevertToSaved() } }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unsaved changes in the editor and inspector will be discarded.")
        }
        // The setter has NO side effect, and each button is solely responsible for clearing
        // `deleteConfirmation` — the same rule (and the same reason) as `MainPaneEditorView`'s
        // conflict alert. A clearing setter is what made every content delete a silent no-op
        // (#968/#969): SwiftUI runs it as the dialog dismisses, which lands *after* the Delete
        // button's synchronous action but *before* the `Task` it spawns gets to run, so
        // `confirmDelete()`'s `guard let item = deleteConfirmation` always saw nil and returned —
        // no delete, no commit, and no error to raise the alert below.
        //
        // Delete is the Return-key default (#1733). On macOS SwiftUI gives a `.destructive` button
        // no key equivalent, so without the explicit shortcut the sheet has *no* default button and
        // a keyboard user with Full Keyboard Access off can only Esc out of it. A destructive
        // default is acceptable here because the delete is fully reversible — the message says so,
        // and ⌘Z restores the file, the navigator row, and the auto-commit — which is the same
        // shape as Photos' recoverable "Delete Photo" alert. Cancel keeps Esc via its `.cancel` role.
        .confirmationDialog(
            contentDeleteTitle,
            isPresented: Binding(
                get: { model.contentActions.deleteConfirmation != nil },
                set: { _ in }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { Task { await model.contentActions.confirmDelete() } }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { model.contentActions.deleteConfirmation = nil }
        } message: {
            Text("This will remove the file from your site. You can bring it back with Edit ▸ Undo.")
        }
        // Resuming after going back (#2213 §4): one question, about the site, never about files.
        .alert(
            ResumeQuestionCopy.title(publishesSite: model.publishing.resumeQuestionPublishesSite),
            isPresented: Binding(
                get: { model.publishing.resumeQuestion != nil },
                set: { if !$0 { model.publishing.resumeQuestion = nil } }),
            presenting: model.publishing.resumeQuestion
        ) { question in
            Button("Publish My Newer Changes") { model.publishing.publishNewerChanges(question) }
            if question.restoring != nil {
                Button(ResumeQuestionCopy.keepTitle(question.liveVersionDate)) { model.publishing.keepLiveVersionAndEdit() }
            }
            Button("Cancel", role: .cancel) { model.publishing.resumeQuestion = nil }
        } message: { question in
            Text(ResumeQuestionCopy.message(question))
        }
        .alert(
            "Couldn't keep that version",
            isPresented: Binding(
                get: { model.publishing.resumeFailureMessage != nil },
                set: { if !$0 { model.publishing.resumeFailureMessage = nil } }),
            presenting: model.publishing.resumeFailureMessage
        ) { _ in
            Button("OK", role: .cancel) { model.publishing.resumeFailureMessage = nil }
        } message: { message in
            Text(message)
        }
        .alert(
            model.contentActions.failureKind.failureTitle,
            isPresented: Binding(
                get: { model.contentActions.failure != nil },
                set: { if !$0 { model.contentActions.failure = nil } }),
            presenting: model.contentActions.failure
        ) { failure in
            if let detail = failure.detail {
                Button("Show Details") {
                    model.contentActions.failure = nil
                    // Present on the next main-actor turn, after the alert has started closing:
                    // some macOS releases drop a sheet presented in the same action (#2324 review).
                    Task { @MainActor in shownContentActionDetail = FailureDetailsItem(detail: detail) }
                }
            }
            Button("OK", role: .cancel) { model.contentActions.failure = nil }
        } message: { failure in
            Text(failure.summary)
        }
        .sheet(item: $shownContentActionDetail) { item in
            FailureDetailsSheet(detail: item.detail)
        }
        .sheet(item: Binding(
            get: { model.contentActions.pendingRedirectOfferRoute.map { IdentifiableRoute($0) } },
            set: { model.contentActions.pendingRedirectOfferRoute = $0?.value }
        )) { route in
            if let navigator = model.navigator {
                AddRedirectSheet(source: route.value) { destination, code in
                    let saved = await navigator.saveRedirect(source: route.value, destination: destination, code: code)
                    return saved ? nil : navigator.redirectSaveError
                }
            }
        }
        .sheet(isPresented: Bindable(model.contentActions).newPagePresented) {
            NewPageSheet(site: site) { title, route, template in
                await model.contentActions.createPage(title: title, route: route, template: template)
            }
        }
        // One-time screening-model offer (#2068); Not Now is the cancel role so Escape and a
        // stray Return both decline — a 1 GB download is never the default action.
        .alert("Screen new comments for spam?", isPresented: $bindableModel.screeningModelOfferPresented) {
            Button("Download (1 GB)") { KevModelDownloadModel.shared.download() }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Anglesite can check new comments on this Mac before they appear on your site and hold anything that looks like spam for you to review. The screening model stays on your Mac and never sends your comments anywhere. Progress shows in Settings › General, where you can also download or remove it later.")
        }
        .sheet(isPresented: Bindable(model.contentActions).newCollectionPresented) { newEntrySheet }
        .sheet(isPresented: Bindable(model.contentActions).newPostPresented) {
            NewPostSheet(
                checkRestrictedAvailability: { await model.contentActions.canPublishRestrictedPosts() }
            ) { title, visibility, body in
                switch visibility {
                case .public:
                    switch await model.contentActions.createPost(title: title) {
                    case .created: return .success
                    case .siteNotFound: return .siteNotFound
                    case .failed(let reason, let kind):
                        return .contentFailed(ContentActionFailure.failure(.createPost, reason: reason, kind: kind))
                    }
                case .contacts:
                    return await model.contentActions.createRestrictedPost(title: title, body: body)
                }
            }
        }
        .sheet(isPresented: Bindable(model.contentActions).newComponentPresented) {
            NewComponentSheet { name in
                await model.contentActions.createComponent(name: name)
            }
        }
        .sheet(isPresented: Bindable(model.contentActions).quickCapturePresented) {
            QuickCaptureSheet(
                pickerSites: nil,
                defaultSiteID: nil,
                initialURLString: model.contentActions.quickCaptureURL ?? "",
                fetchMetadata: { try await LinkMetadataFetcher().fetch(url: $0) },
                onCreate: { _, title, urlString, commentary, imageURL, draft in
                    let result = await model.contentActions.createLinkPost(
                        title: title, urlString: urlString, commentary: commentary,
                        imageURL: imageURL, draft: draft)
                    // Publish = create + the normal deploy path. deploySite() no-ops via its
                    // canRunDeploy guard when the runtime isn't available — the entry is already
                    // written draft: false and goes live with the next deploy (spec §3.3).
                    if case .created = result, !draft { model.publishing.deploySite() }
                    return result
                }
            )
        }
        // Drag a link anywhere onto the site window → quick capture for this site (#531).
        // File URLs (image drops onto the preview, .anglesite packages) don't match and
        // fall through to their existing handlers.
        // Neither applies on an EmDash site, whose posts are written in EmDash (#2050).
        .dropDestination(for: URL.self) { urls, _ in
            guard model.editingSurfaces.typedContent,
                  let web = QuickCapture.webURL(from: urls) else { return false }
            model.contentActions.presentQuickCapture(url: web.absoluteString)
            return true
        }
        // Edit ▸ Paste with a URL on the clipboard, while focus sits in the navigator/preview
        // chrome (not a text field — those take their own paste). Scoped to the URL flavor so
        // pasting prose never hijacks (#531). Reads the pasteboard directly: the provider
        // payload and the pasteboard agree here, and clipboardURLString is the one gate.
        .onPasteCommand(of: [.url]) { _ in
            guard model.editingSurfaces.typedContent,
                  let urlString = QuickCapture.clipboardURLString() else { return }
            model.contentActions.presentQuickCapture(url: urlString)
        }
        // The click-to-place HUD lives here, on the site window itself — NOT inside the Effects
        // gallery sheet, which is window-modal and therefore blocks input to the very preview it
        // asks the owner to click (#768 final review, Finding 4). Bottom-aligned so it occupies
        // only the capsule's own bounds; idle, it renders as an `EmptyView`.
        .overlay(alignment: .bottom) {
            EffectPlacementHUD(controller: model.effectPlacementController)
        }
        .sheet(isPresented: $bindableModel.effectsPresented) {
            EffectsGalleryView(
                controller: model.effectPlacementController,
                enterOverlayMode: {
                    model.preview.webView?.evaluateJavaScript("window.anglesite?._enterPlacementMode?.()")
                },
                exitOverlayMode: {
                    model.preview.webView?.evaluateJavaScript("window.anglesite?._exitPlacementMode?.()")
                },
                closestMatcher: EffectClosestMatcher.onDevice(
                    siteID: site.id, siteDirectory: site.sourceDirectory,
                    log: { await LogCenter.shared.append(source: "effects", level: .warn, text: $0) })
            )
        }
        .sheet(isPresented: $bindableModel.micropubConnectPresented) {
            MicropubSiteConnectSheet(site: site)
        }
        .annotatedAsSite(site)
    }

    /// The window's trailing inspector panel content (#714 v2 slice 1) — the existing per-selection
    /// inspector, or the new Website inspector, chosen by `activeInspector`. Factored out of
    /// `siteUI(for:)`'s `.inspector` modifier as its own computed var rather than inlined, per the
    /// same type-checking-budget discipline as `mainPane(for:)`/`mainPaneContent(for:)` below.
    @ViewBuilder
    private var inspectorContent: some View {
        switch activeInspector {
        case .setup:
            // A plain stack in a scroll view — no `Form`, so no AppKit-hosted subtree to
            // invalidate layout inside a collapsing column (the #1126 class the website panel's
            // gate below guards against). Still rendered only while shown.
            if inspectorShown {
                SetupTasksPanel(model: model)
                    .id(model.site?.id)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        case .selection:
            if let selection = model.inspectorSelection {
                SiteInspectorView(
                    selection: selection,
                    canvasWebView: componentCanvasWebView,
                    previewBaseURL: model.preview.readyURL,
                    onRetrySave: { Task { await model.saveAllEdits() } },
                    translations: model.translations,
                    tab: $siteInspectorTab
                )
            }
        case .website:
            Group {
                if !websiteInspectorVisible {
                    // Render nothing while the panel is hidden, suspended, or collapsing — a leaf,
                    // not an empty branch, so the `.task(id:)` below still attaches (fix round 4,
                    // Important 3).
                    //
                    // The selection branch above gets this for free: its content is
                    // `inspectorContext`, which the dismissal path clears synchronously, so its
                    // column always animates closed over an empty subtree. The website panel's
                    // model deliberately outlives its presentation (it holds unsaved edits), so
                    // without this gate the whole `Form` stays mounted inside a column animating to
                    // zero width — and a `Form` on macOS is bridged through an
                    // `AppKitPlatformViewHost`, which invalidates layout from inside the display
                    // cycle's commit phase. `-[NSWindow _postWindowNeedsUpdateConstraints]` then
                    // raises, and the rethrown ObjC exception aborts the process (#1126 class).
                    //
                    // Verified live, both directions (#714 v2 slice 1 fix round 5): with the
                    // dismissal seam below but *without* this gate, six ⌘3/⌘1 pane switches
                    // survived but Metadata ▸ More Settings… still aborted — the heavier `.plist`
                    // editor rebuild lands while the collapse is still animating past the 300 ms
                    // settle (crash report Anglesite-2026-08-20-131656.ips, faulting frames
                    // `AppKitPlatformViewHost.invalidateLayout()` →
                    // `-[NSView setNeedsUpdateConstraints:]` → `_postWindowNeedsUpdateConstraints`).
                    // With the gate, the same sequence is clean.
                    //
                    // The gate cuts both ways in principle — leaving it *remounts* the `Form`, which
                    // is #1139's own crash shape (a fresh inspector subtree mounting into a column
                    // that's expanding) — but measurement says that half is not what bites here
                    // (#714 v2 slice 1 fix round 6, Important 2). Holding the content back behind
                    // its own settle was implemented and then reverted: with the mount deliberately
                    // delayed to 4 s, the app was already pinned at 92% CPU in AppKit's
                    // update-constraints cycle 0.5 s after the panel opened, i.e. the storm belongs
                    // to the *column opening* over a heavy main pane, and the mount is a bystander.
                    // See `SiteWindowModel.setWebsiteInspectorSuspended` for what that residual
                    // (⌥⌘J with the Graph pane up, reproduced identically on this branch's parent)
                    // does and does not have to do with this round.
                    //
                    // `clearInspectorThenSwitchPane` still resumes a suspension only after the pane
                    // rebuild has settled, so the remount never lands in the same transaction as
                    // the swap.
                    Color.clear.frame(width: 0, height: 0)
                } else if let websiteModel = model.websiteInspector {
                    WebsiteInspectorView(
                        model: websiteModel,
                        openStylesheet: { model.openFile($0) },
                        openMoreSettings: { model.openWebsiteSettings() },
                        tab: $websiteInspectorTab
                    )
                    // A site swap replaces the model instance (`handleSiteChanged()` tears the old
                    // one down and rebuilds against the new package). Keying on the package URL
                    // gives the panel a fresh view identity per site, so no view-local state
                    // (@FocusState, in-flight field editing) can carry across and write an edit
                    // into the previous site's Info.plist/.site-config (fix round 4, Critical 2).
                    .id(websiteModel.packageURL)
                } else {
                    // Deliberately NOT an empty branch: SwiftUI does not run `.task` for a subtree
                    // that renders nothing, so with `if let` alone the fallback below could never
                    // fire while the model was nil — exactly the state it exists to repair (fix
                    // round 4, Important 3). A spinner also replaces the blank column that used to
                    // flash while the site loaded.
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // Belt-and-braces, not the guarantee. `SiteWindowModel.ensureWebsiteInspectorLoaded()`
            // is called from the paths that *are* guaranteed to run — `activateInspector(.website)`
            // for a toggle, `handleSiteChanged()` for a site load/swap under a persisted or
            // pressed-while-loading `.website` activation. This re-fires it on the site's identity
            // for anything neither path anticipated; the guard inside makes it idempotent.
            .task(id: model.site?.id) {
                model.ensureWebsiteInspectorLoaded()
            }
        }
    }

    @ViewBuilder
    private func mainPane(for site: SiteStore.Site) -> some View {
        // Editor and Graph are drill-in takeovers (opening a file, or Website ▸ Graph…), each with
        // its own Done control back to the canvas via View ▸ Preview (⌘1) — no in-content picker
        // row (#519, #714 v2 slice 2).
        mainPaneContent(for: site)
    }

    @ViewBuilder
    private func mainPaneContent(for site: SiteStore.Site) -> some View {
        switch model.mainPaneMode {
        case .editor:
            if case .text(let editorModel) = model.activeEditor {
                let activationKey = ComponentEditorActivationKey(
                    baseURL: model.preview.readyURL?.absoluteString,
                    fileID: editorModel.file.id
                )
                MainPaneEditorView(
                    model: editorModel,
                    componentEditor: model.componentEditor,
                    onCanvasWebView: { componentCanvasWebView = $0 },
                    onDone: { model.returnToCanvas() }
                )
                    // The component canvas follows the same light/dark choice as the preview.
                    .environment(\.previewAppearance, model.preview.appearance)
                    // Re-fires on file change AND on the dev server becoming ready (nil→non-nil
                    // readyURL) — the same identity the old view-local LoadKey watched — so the
                    // hoisted model rebuilds exactly when the old @State model did. It ALSO
                    // restarts on every reappearance of this view (e.g. toggling Preview↔Editor
                    // back to the same component) even though `activationKey` didn't change —
                    // that's `.task(id:)`'s documented behavior, not a bug to work around here.
                    .task(id: activationKey) {
                        // Genuine key change (a new file, or the dev server just came up):
                        // any previously captured canvas webview belongs to the outgoing
                        // component — drop it until the new canvas reports in via
                        // `onCanvasWebView`, so the Style pane's ColorPicker scrub preview never
                        // pairs component B's model with component A's (possibly torn-down)
                        // webview during the rebuild (#714 review).
                        //
                        // A same-key re-appearance (the Preview↔Editor toggle case, #714 final
                        // review Important 1) must NOT clear it: `onCanvasWebView`/`makeNSView`
                        // reports the live webview synchronously during the render commit, which
                        // can land before this async task body even runs, and nil-ing it here
                        // unconditionally would then wipe out that just-reported webview and
                        // permanently break the scrub preview after every toggle.
                        if lastComponentActivationKey != activationKey {
                            componentCanvasWebView = nil
                        }
                        lastComponentActivationKey = activationKey
                        await model.ensureComponentEditorLoaded()
                    }
            } else if case .plist(let plistEditorModel) = model.activeEditor {
                PlistEditorView(
                    model: plistEditorModel, onDone: { model.returnToCanvas() },
                    onMoveFromMastodon: model.social.moveFromMastodonAction
                ) { title in
                    await model.saveWebsiteTitle(title)
                }
            } else {
                previewPane(for: site)
            }
        case .graph:
            SiteGraphExplorerView(
                model: model.graphExplorer,
                onOpenFile: { node in model.openGraphNode(node, site: site) },
                onDone: { model.returnToCanvas() }
            )
        case .cleanup:
            ProjectCleanupView(
                cleanup: model.cleanup,
                onOpen: { model.openCleanupCandidate($0) },
                onDelete: { await model.deleteCleanupCandidate($0) },
                onDone: { model.returnToCanvas() }
            )
        case .reader:
            MicrosubReaderView(reader: model.social.reader)
        case .followers:
            FollowersView(followers: model.social.followers)
        case .communities:
            CommunitiesView(communities: model.social.communities)
        case .moderation:
            ModerationView(moderation: model.social.moderation, showsCommunitySections: model.social.isHostedCommunity)
        case .contacts:
            ContactsView(
                contacts: model.social.contacts,
                candidateFollowerURLs: { await model.social.candidateFollowerURLsForContactsMatching() }
            )
        case .formMessages:
            FormMessagesView(model: model.social.formMessages)
        case .forms:
            FormsView(
                model: model.social.forms,
                onAddPage: { form in
                    await model.contentActions.createPage(title: form.name, route: nil, template: .form(form))
                },
                onDone: { model.returnToCanvas() }
            )
        case .preview:
            previewPane(for: site)
        }
    }

    /// Task identity for component-editor activation — see the `.task` above.
    private struct ComponentEditorActivationKey: Hashable {
        let baseURL: String?
        let fileID: String
    }

    @ViewBuilder
    private func previewPane(for site: SiteStore.Site) -> some View {
        switch model.preview.state {
        case .ready(_, let url, _) where !model.startup.isShowingCompletionHold:
            PreviewView(
                url: model.preview.displayURL ?? url,
                router: model.preview.editRouter,
                annotationProvider: model.annotationProvider,
                wysiwygTransport: model.preview.wysiwygCanvas,
                // #1227 PR 2: the writing-help toolbar's site context. `conventions` is a deferred
                // lookup (weak `model` capture) rather than a resolved value — see
                // `PreviewView.writingHelpSiteContext`'s doc comment for why a synchronous
                // `@ViewBuilder` can't snapshot an actor-backed value here. `site.id`/
                // `site.sourceDirectory` are this function's own parameter — already the correct,
                // non-optional site identity — rather than `model.preview.openSiteID`/
                // `openSiteDirectory`, whose `?? URL(fileURLWithPath: "/")` fallback could silently
                // point writing help at the filesystem root if that preview-model property were
                // ever nil (final review, Minor finding).
                writingHelpSiteContext: (
                    siteID: site.id,
                    siteDirectory: site.sourceDirectory,
                    conventions: { [weak model] in await model?.currentProjectConventions() }
                ),
                onPlacementPick: { message in
                    await model.effectPlacementController.handlePick(message)
                },
                onGoalElementPick: { message in
                    await model.assistants.experimentStatsModel?.goalPickController.handlePick(message)
                },
                // A finished navigation means the page's injected JS — including the overlay's
                // placement-pick listener — was just thrown away and came back inactive. Cancel
                // rather than silently re-arm: the page may be a different page entirely now, and
                // an armed HUD over a listener that no longer exists waits forever (#768 final
                // review, Finding 8). `cancel()` is a no-op unless a pick is actually in flight.
                // It's also the moment the block canvas follows the owner to the page they now
                // see (#1957 — the canvas is the window's default state, see
                // `SiteWindowModel.syncEditMode(afterNavigationTo:)`).
                onPreviewNavigated: { url in
                    model.effectPlacementController.cancel()
                    model.syncEditMode(afterNavigationTo: url)
                    model.pageWeight.showPage(at: url?.path ?? model.preview.activeRoute ?? "/")
                },
                onPreviewLoadFailed: { [preview = model.preview] error in preview.loadDidFail(error) },
                // The old page, with any open 3D DOM exploder, is gone once a navigation commits
                // (#1999). Commit rather than finish, so a navigation that fails after commit
                // still resets View ▸ Collapse DOM to Explode DOM.
                onPreviewCommitted: { [preview = model.preview, weak annotationProvider = model.annotationProvider] in
                    preview.previewDidCommitNavigation()
                    annotationProvider?.clear()
                },
                // Hidden with the Debug Pane menu: no handler, no exploder messages (#1999).
                domExploderEnabled: debugPaneEnabled,
                // The 3D DOM exploder's open/closed reports (#1999), which keep View ▸ Explode
                // DOM / Collapse DOM truthful when the exploder closes itself (Escape).
                onDomExploderStateChanged: { [preview = model.preview] open in
                    preview.domExploderStateChanged(open: open)
                },
                onWebView: { [preview = model.preview] webView in
                    preview.webView = webView
                    // #1225 Task 10: gives WYSIWYGCanvasController.applyFormat something to post
                    // the Format menu's Strong/Emphasis/Add Link commands into once edit mode is on.
                    preview.wysiwygCanvas?.webView = webView
                    // No `mountEngine()` call here (unlike the final-review fix wave's Finding 1
                    // fix): this closure fires synchronously right after `webView.load(...)` is
                    // dispatched in `PreviewView.makeNSView` — before the page (and the
                    // `WKUserScript` that defines `window.__anglesiteWysiwygMount`) has actually
                    // finished loading, so a call here was *always* a silent no-op (JS's own `?.`
                    // swallows it). `PreviewView`'s own `WKNavigationDelegate` now mounts reliably
                    // once the page really finishes loading, covering both this initial-load
                    // ordering and every later reload/navigation (#1225 final-review round 2,
                    // Finding B) — see `PreviewView.Coordinator.webView(_:didFinish:)`.
                },
                // Explicit detach: ARC zeroing the model's weak `webView` doesn't fire `didSet`,
                // so without this the Back/Forward menu enablement would freeze when the dev
                // server restarts or fails (see PreviewModel.detachWebView).
                onWebViewDismantled: { [preview = model.preview] webView in preview.detachWebView(webView) }
            )
            .previewFocusTracking(model.preview)
            // #1588 Task 11: a palette row dragged onto the canvas. Guarding on `wysiwygCanvas`
            // (nil except while Site ▸ Edit Page is on, per `PreviewModel.isEditModeEnabled`'s doc
            // comment) is what keeps this inert outside edit mode — no separate `active:` gate
            // needed the way `.onDeleteCommand` below requires one, since returning `false` here
            // both declines the drop and leaves nothing else attached that could conflict with it.
            .dropDestination(for: WYSIWYGPaletteDragPayload.self) { payloads, location in
                guard let payload = payloads.first, let canvas = model.preview.wysiwygCanvas, let webView = model.preview.webView else { return false }
                Task { await performWYSIWYGPaletteDrop(payload: payload, location: location, webView: webView, controller: canvas) }
                return true
            }
            // #1588 Task 13: a real Finder/Photos drag, stacked alongside Task 11's
            // `.dropDestination` above (a `Transferable`-based palette-row drag) rather than
            // replacing it — the two mechanisms serve different drag sources and SwiftUI allows
            // both attached to the same view. Same `wysiwygCanvas`-nil guard keeps this inert
            // outside edit mode. Reuses `resolveWYSIWYGDropTarget` (`PreviewView.swift`) for the
            // drop-target JS evaluate-and-decode step instead of duplicating it here.
            //
            // `UTType.fileURL` matches *any* Finder file drag, not only images (there's no
            // narrower UTI that still covers Photos' own promise), so a `.zip` dropped here is
            // accepted by the drag session and then refused by `classify` or by
            // `WYSIWYGImageAssetIngestor`'s magic-byte sniff. Each refusal along that path logs to
            // `LogCenter` and shows the owner a message on the canvas's drop-failure banner
            // (#2334, `WYSIWYGDropFailure`).
            .onDrop(of: [UTType.image.identifier, UTType.fileURL.identifier], isTargeted: nil) { providers, location in
                guard let canvas = model.preview.wysiwygCanvas, let webView = model.preview.webView,
                      let siteDirectory = model.preview.openSiteDirectory, let siteID = model.preview.openSiteID
                else { return false }
                let route = model.preview.activeRoute ?? "/"
                Task {
                    let logCenter = LogCenter.shared
                    // #2366: a dropped sound or video file starts an Audio Player or Video Player
                    // block with the file already copied into the site and set — the same
                    // one-gesture shape as a dropped picture below.
                    switch await WYSIWYGImageDropHandler.classify(providers, logCenter: logCenter) {
                    case .media(let url, let kind):
                        await insertDroppedMedia(
                            url, kind: kind, canvas: canvas, siteDirectory: siteDirectory, logCenter: logCenter
                        ) { await resolveWYSIWYGDropTarget(at: location, webView: webView, logCenter: logCenter) }
                        return
                    case .unsupported:
                        canvas.reportDropFailure(WYSIWYGDropFailure.unsupportedFile)
                        return
                    case .image:
                        break
                    }

                    // #1671: embed the last-used file license (mirroring `Insert ▸ Image…`) before
                    // the copy is written — never a picker at drop time, and never anything when
                    // no selection was persisted, per #999 §4's resolved defaults.
                    let policy = (try? LicensingStore(sourceDirectory: siteDirectory).load()) ?? LicensingPolicy()
                    let license = WYSIWYGDropLicenseResolver.resolve(
                        policy: policy, route: route, lastUsed: AppSettings.shared.lastUsedFileLicenseSelection)
                    // #2334: the target is resolved before the picture is read or copied, so a
                    // drop with nowhere to land writes nothing into the site.
                    guard let dropped = await insertDroppedImage(
                        canvas: canvas, siteDirectory: siteDirectory, license: license, logCenter: logCenter,
                        resolveTarget: { await resolveWYSIWYGDropTarget(at: location, webView: webView, logCenter: logCenter) },
                        loadBytes: { await WYSIWYGImageDropHandler.loadImageBytes(from: providers, logCenter: logCenter) }
                    ) else { return }
                    let newId = dropped.blockId
                    let assetPath = dropped.assetPath

                    // The model right after the insert is the suggestion's baseline: if the owner
                    // writes their own description while the model works, `offerSuggestion` sees
                    // the change and drops the suggestion instead of offering to overwrite it.
                    let insertedModel = dropped.model
                    // The model reads photos only, and a drawing can bring its own description.
                    guard !SiteDrawing.isDrawing(assetPath) else { return }
                    guard AssistantSwitch.isOn(), AppSettings.shared.autoGenerateAltText else { return }
                    let proposer = WYSIWYGAltTextProposer(
                        produce: { imageURL, context in
                            let conventions = await model.currentProjectConventions()
                            return try await FoundationModelAssistant(tier: .onDevice).generateStructured(
                                prompt: AltTextPromptBuilder.build(
                                    basePrompt: AltTextPromptBuilder.defaultBasePrompt,
                                    conventions: conventions
                                ),
                                imageURL: imageURL,
                                context: context,
                                resultType: GeneratedAltText.self
                            )
                        },
                        log: { text in
                            await logCenter.append(
                                source: WYSIWYGImageAssetIngestor.logSource, level: .warn, text: text)
                        }
                    )
                    guard let proposed = await proposer.propose(
                        imageURL: WYSIWYGImageAssetIngestor.fileURL(forAssetPath: assetPath, siteDirectory: siteDirectory),
                        context: AssistantContext(siteID: siteID, siteDirectory: siteDirectory, currentPageRoute: route)
                    ) else { return }
                    let suggestion = AssistantSuggestion.imageDescription(
                        blockId: newId, altText: proposed.altText, isDecorative: proposed.isDecorative,
                        in: insertedModel)
                    canvas.offerSuggestion(suggestion)
                    if AppSettings.shared.announcesLiveUpdates {
                        AccessibilityNotification.Announcement(
                            String(localized: "Suggested image description ready in the inspector.")).post()
                    }
                }
                return true
            }
            // #1225 Task 11 / #1423: the canvas's own Delete target — it has an action only while the
            // sentinel above reports real keyboard focus on the canvas (menu-bar IA spec's "one
            // focus-scoped command" rule; no second Commands-level Delete button). The `active:`
            // gate (not just a nil-selection guard inside the closure) is load-bearing: with an
            // action here and in `SiteNavigatorView` at once, AppKit's Edit ▸ Delete picked between
            // the two non-deterministically — see `onDeleteCommand(active:perform:)`
            // (`PreviewView.swift`), and there also why these four never come and go.
            .onDeleteCommand(active: model.preview.wysiwygCanvas.map { $0.hasKeyboardFocus && !$0.isEditingText } == true) {
                guard let canvas = model.preview.wysiwygCanvas else { return }
                Task { await canvas.deleteSelectedBlock() }
            }
            // #1588 Task 16 (reviewed): the canvas's own Copy target, same `active:`-gated shape
            // as `.onDeleteCommand` immediately above and for the same reason — a Commands-level
            // "Copy" button would duplicate AppKit's default Edit ▸ Copy item. `copySelectedBlock()`
            // writes HTML + plain text directly onto `NSPasteboard.general` itself (see its doc
            // comment, `WYSIWYGCanvasController.swift`), so this closure returns `[]`: SwiftUI's
            // `onCopyCommand(perform:)` requires a non-optional `[NSItemProvider]` back, but there's
            // nothing left for its own pasteboard-placement plumbing to add on top of that.
            .onCopyCommand(active: model.preview.wysiwygCanvas.map { $0.hasKeyboardFocus && !$0.isEditingText } == true) {
                model.preview.wysiwygCanvas?.copySelectedBlock()
                return []
            }
            // #2316: block Cut and Paste, same `active:`-gated shape as Copy above. All four step
            // aside while the owner edits text in a block (`isEditingText`), so they then act
            // on the text (Delete and Copy since #2831: one click now starts an edit). Paste is
            // scoped to the block pasteboard type, so pasting anything else still reaches the
            // window's URL paste (#531) and the web view. The Cut and Paste closures read
            // and write `NSPasteboard.general` themselves, like Copy's.
            .onCutCommand(
                active: model.preview.wysiwygCanvas.map { $0.hasKeyboardFocus && !$0.isEditingText } == true,
                perform: model.preview.wysiwygCanvas?.canCutSelectedBlock == true ? {
                    guard let canvas = model.preview.wysiwygCanvas else { return [] }
                    Task { await canvas.cutSelectedBlock() }
                    return []
                } : nil)
            .onPasteCommand(
                active: model.preview.wysiwygCanvas.map { $0.hasKeyboardFocus && !$0.isEditingText } == true,
                of: [.anglesiteWYSIWYGBlockClipboard],
                validator: { model.preview.wysiwygCanvas?.canPasteBlock() == true }
            ) {
                guard let canvas = model.preview.wysiwygCanvas else { return }
                Task { await canvas.pasteBlock() }
            }
            // #1588 Task 19: Edit ▸ Find… over the WYSIWYG canvas. `WYSIWYGFindBar` itself checks
            // `isFindBarPresented`, so this overlay is inert (renders nothing) outside edit mode
            // and while the bar isn't showing.
            .overlay(alignment: .top) {
                if let canvas = model.preview.wysiwygCanvas {
                    WYSIWYGFindBar(controller: canvas)
                }
            }
            // #2334: the message for a drop that didn't work. Renders nothing unless the canvas
            // holds a `dropFailure`, so it is inert outside edit mode and after a good drop. Held
            // back while the effect placement HUD is up: that HUD uses the same bottom spot.
            .overlay(alignment: .bottom) {
                if let canvas = model.preview.wysiwygCanvas, model.effectPlacementController.state == .idle {
                    WYSIWYGDropFailureBanner(controller: canvas)
                }
            }
        case .starting, .ready:
            // `.ready` reaches here only while `isShowingCompletionHold` is true (see the guarded
            // case above) — a brief window so the fully-filled phase progress strip is actually
            // visible before swapping to the live preview.
            centeredStatus {
                StartupProgressView(
                    title: model.preview.isUpdatingDependencies
                        ? "Updating dependencies — this may take a minute…"
                        : "Starting the preview for \(site.name)…",
                    model: model.startup,
                    // Deliberately ungated (unlike the ⌥⌘D menu item): the point of #560 is
                    // letting non-developers look under the hood while they wait.
                    onOpenDebugger: { openWindow(id: "debug") }
                )
            }
        case .failed(_, let message):
            centeredStatus {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle).foregroundStyle(.orange)
                    Text("Can't preview \(site.name)").font(.headline)
                    // The runtime's message is technical: owner copy here, the message itself
                    // under Show Details (#2292).
                    let failure = OwnerFacingCopy.preview(message: message)
                    Text(failure.summary)
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).frame(maxWidth: 420)
                    if let detail = failure.detail {
                        FailureDetailsView(detail: detail).frame(maxWidth: 420)
                    }
                    // Only for the vmnet failures `VmnetFailureRecovery` recognizes — plain Retry
                    // alone would keep reusing the same wedged network object (#812).
                    if VmnetFailureRecovery.isRecoverable(failureMessage: message) {
                        Button("Restart Networking & Retry") {
                            model.restartNetworkingAndRetry()
                        }
                    }
                    Button("Retry") {
                        model.retryPreview()
                    }
                    // Same deliberately-ungated affordance as the .starting screen (#560/#562):
                    // the message above is a one-liner, but the *why* is in the subprocess log.
                    Button("Show Logs") { openWindow(id: "debug") }
                        .buttonStyle(.link)
                        .font(.callout)
                        .accessibilityHint("Opens the log of the failed preview launch.")
                }
            }
        case .idle:
            if model.preview.devServerStoppedByUser {
                // Site ▸ Stop Dev Server (#515) parks the runtime at `.idle` on purpose — show a
                // real stopped state with a restart affordance, not the pre-boot spinner.
                centeredStatus {
                    VStack(spacing: 12) {
                        Image(systemName: "stop.circle")
                            .font(.largeTitle).foregroundStyle(.secondary)
                        Text("Preview stopped").font(.headline)
                        Text("The preview is paused for \(site.name). Start it again to resume.")
                            .font(.callout).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: 420)
                        Button("Start Preview") {
                            model.startDevServer()
                        }
                    }
                }
            } else {
                centeredStatus { ProgressView() }
            }
        }
    }

    private func centeredStatus<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(NSColor.windowBackgroundColor))
    }

    /// Edit ▸ Move Up / Move Down for the canvas's selected block (#2293), published only while
    /// the canvas holds real keyboard focus — the same gate `navigatorSelectionActions(for:)`
    /// uses for ⌘D, so ⌥⌘↑/↓ never act on a block the owner isn't working in. Each action is
    /// `nil` at the first/last place, which disables its menu item.
    private func canvasBlockMoveActions(for model: SiteWindowModel) -> BlockMoveActions? {
        guard let canvas = model.preview.wysiwygCanvas, canvas.hasKeyboardFocus, canvas.selectedBlockId != nil else {
            return nil
        }
        func action(_ direction: SiblingMove.Direction) -> (@MainActor () -> Void)? {
            guard canvas.canMoveSelectedBlock(direction) else { return nil }
            return { Task { await canvas.moveSelectedBlock(direction) } }
        }
        return BlockMoveActions(moveUp: action(.up), moveDown: action(.down))
    }

    /// Builds the Edit-menu Duplicate/Publish/Unpublish actions for whichever selection currently
    /// owns keyboard focus — the WYSIWYG canvas's block selection (#1225 Task 11) if it holds
    /// real focus, otherwise the Navigator's row selection — or nil when neither applies. This is
    /// the "one focus-scoped command" rule from the menu-bar IA spec: ⌘D Duplicate has exactly one
    /// live target at a time, decided by which surface has focus, not two competing menu items.
    /// Publish/Unpublish have no canvas equivalent, so the canvas branch always reports them nil;
    /// each Navigator action is individually nil when the selected row doesn't support that verb
    /// (`canDuplicate`/`canPublish`/`canUnpublish`), which is what disables the individual menu
    /// items rather than hiding the whole group. Delete has no action built here (#989) — see
    /// `NavigatorSelectionActions`; the canvas's own Delete is wired directly onto `PreviewView`
    /// via `.onDeleteCommand` in `previewPane(for:)`, same reasoning.
    private func navigatorSelectionActions(for model: SiteWindowModel) -> NavigatorSelectionActions? {
        if let canvas = model.preview.wysiwygCanvas, canvas.hasKeyboardFocus, canvas.selectedBlockId != nil {
            return NavigatorSelectionActions(
                duplicate: { Task { await canvas.duplicateSelectedBlock() } },
                publish: nil, unpublish: nil)
        }
        guard model.site != nil, let navigator = model.navigator, let id = navigator.selection else {
            return nil
        }
        let duplicateAction: (@MainActor () -> Void)?
        if navigator.canDuplicate(id) {
            duplicateAction = {
                Task { await model.contentActions.duplicate(id: id) }
            }
        } else {
            duplicateAction = nil
        }
        let publishAction: (@MainActor () -> Void)?
        if navigator.canPublish(id) {
            publishAction = {
                Task { await model.contentActions.publish(id: id) }
            }
        } else {
            publishAction = nil
        }
        let unpublishAction: (@MainActor () -> Void)?
        if navigator.canUnpublish(id) {
            unpublishAction = {
                Task { await model.contentActions.unpublish(id: id) }
            }
        } else {
            unpublishAction = nil
        }
        return NavigatorSelectionActions(
            duplicate: duplicateAction, publish: publishAction, unpublish: unpublishAction)
    }
}
