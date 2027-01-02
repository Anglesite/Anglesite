import Foundation
import Observation
import AnglesiteCore

/// App-side orchestrator for one mounted WYSIWYG canvas (#1225). Owns the transport and current
/// block selection; menu commands (`FormatCommands`, Edit-menu Duplicate/Delete) and
/// `WYSIWYGUndoCoordinator` talk to this, not to the transport directly.
///
/// The same on each system (#569). The web view is a ``WYSIWYGPage``, and words, sounds, the screen reader
/// and the native panels come from the app's ``WYSIWYGShell``; on the Mac, that is `MacWYSIWYGShell`.
@MainActor @Observable
public final class WYSIWYGCanvasController {
    public private(set) var model: BlockModel
    public var selectedBlockId: BlockId?
    private let transport: any WYSIWYGHostTransport
    public let shell: any WYSIWYGShell

    /// True while the canvas holds real AppKit keyboard focus — distinct from `selectedBlockId
    /// != nil`, which persists even after focus moves to the Navigator or an inspector field.
    /// Set by `PreviewFocusSentinel` (`PreviewView.swift`), the `NSWindow.firstResponder`
    /// KVO watcher `previewPane(for:)` layers under the mounted `PreviewView` — mirrors
    /// `MarkdownTextView.swift`'s `SentinelView`, reused directly rather than re-implemented,
    /// since a plain `.focused($binding)` can't reach through `PreviewView`'s raw-`WKWebView`
    /// `NSViewRepresentable` (`MarkdownTextView.swift`'s header comment documents why an
    /// `NSHostingView`/SwiftUI-native indirection was tried and dropped for the same reason).
    /// Read by `SiteWindow.navigatorSelectionActions(for:)` to decide whether ⌘D's Duplicate acts
    /// on this canvas's block selection or the Navigator's row selection (menu-bar IA spec: "⌘D
    /// Duplicate is one focus-scoped command").
    public var hasKeyboardFocus = false

    /// Set by `PreviewView`'s `WYSIWYGScriptHandler` wiring when `KeyboardNavigation` posts a
    /// `focus-inspector` bridge message (Tab/Shift-Tab with a block selected, #1616) —
    /// `WYSIWYGInspectorView` observes this to move real `@FocusState` onto its first
    /// (`.forward`) or last (`.backward`) prop field, then clears it back to `nil` once it has.
    /// The reverse direction (inspector → canvas) is `focusCanvas()` below, driven by Escape
    /// inside the inspector.
    public var inspectorFocusRequest: WYSIWYGOpsDispatcher.FocusDirection?

    /// Returns real AppKit keyboard focus to the canvas — the inspector's Escape-from-a-prop-field
    /// counterpart to `inspectorFocusRequest` above (#1616). `selectedBlockId` was never cleared
    /// while the inspector held focus (see `hasKeyboardFocus`'s doc comment), so the block stays
    /// selected across the round-trip without any extra action here. A `nil` `page` (no canvas
    /// mounted, or a unit test with no real web view) no-ops harmlessly, same as
    /// `applyFormat(_:href:)`/`mountEngine()` elsewhere in this type.
    public func focusCanvas() {
        page?.focus()
    }

    /// Selects nothing, here and on the page, and ends an edit in a text, which saves it. A later
    /// click on the same block then selects it again.
    public func clearSelection() {
        guard selectedBlockId != nil || isEditingText else { return }
        selectedBlockId = nil
        page?.run(
            "window.__anglesiteWysiwygRichTextEditor?.exit(); window.__anglesiteWysiwygEngine?.selection.clear()")
    }

    /// Assistant suggestions waiting for the owner's decision (#2287) — today, image descriptions
    /// the on-device model wrote for a dropped image. `WYSIWYGInspectorView` shows the one for the
    /// selected block as a `SuggestionCard`; nothing reaches the page until `acceptSuggestion`.
    public private(set) var suggestions = AssistantSuggestionQueue()

    /// The suggestion waiting for `blockId`, if it still applies to the current page.
    public func pendingSuggestion(for blockId: BlockId) -> AssistantSuggestion? {
        suggestions.suggestion(for: blockId, in: model)
    }

    /// Whether the selected block has a suggestion waiting — drives the Inspector toolbar button's
    /// dot (#2318), so an owner with the inspector closed still sees that a suggestion exists.
    public var selectedBlockHasPendingSuggestion: Bool {
        guard let selectedBlockId else { return false }
        return pendingSuggestion(for: selectedBlockId) != nil
    }

    /// Queues `suggestion` for the owner to review. Does not change the page.
    public func offerSuggestion(_ suggestion: AssistantSuggestion) {
        guard suggestion.isCurrent(in: model) else { return }
        suggestions.offer(suggestion)
    }

    /// Suggestions whose accept is in flight. A second click (or Return then a click) while the
    /// first `submit` is out must not build a second op against the same version.
    public private(set) var acceptingSuggestionIds: Set<UUID> = []

    /// Writes `text` (the suggestion, or the owner's edit of it) as one op, so the accept is one
    /// ⌘Z step in the window's undo history (registered through `submit(_:)` like any other op).
    /// Returns `false` if the page refused the change (the suggestion then stays for another try),
    /// or if an accept for this suggestion is already in flight.
    @discardableResult
    public func acceptSuggestion(_ suggestion: AssistantSuggestion, text: String) async -> Bool {
        guard !acceptingSuggestionIds.contains(suggestion.id) else { return false }
        acceptingSuggestionIds.insert(suggestion.id)
        defer { acceptingSuggestionIds.remove(suggestion.id) }
        guard let op = suggestion.acceptOp(text: text, in: model) else {
            // Out of date, or nothing to change (a decorative image that is already empty).
            suggestions.remove(id: suggestion.id)
            return true
        }
        guard case .applied = await submit(op) else { return false }
        suggestions.remove(id: suggestion.id)
        return true
    }

    public func dismissSuggestion(_ suggestion: AssistantSuggestion) {
        suggestions.remove(id: suggestion.id)
    }

    /// The message for the last drop onto this canvas that didn't work (#2334) — a palette block,
    /// a picture, a sound or a video file that found no place, couldn't be read or saved, or
    /// whose insert was refused. `WYSIWYGDropFailureBanner` shows it over the preview until the
    /// owner dismisses it or any later edit applies (`absorb(_:)`: a drop, a palette click,
    /// typing, Undo; `adoptOutsideModel`: Insert ▸ Image…), so it never describes a page that has
    /// since changed. A new
    /// canvas (another page) starts with none.
    /// Set through `reportDropFailure(_:)` and `dismissDropFailure()`.
    public private(set) var dropFailure: OwnerFailure?

    /// Shows `failure` on the canvas's drop-failure banner and has the screen reader read it out
    /// (#2334). The banner is not a modal alert: a drag that didn't land shouldn't stop the
    /// owner's work (`docs/mac-assed-app-spec.md`).
    public func reportDropFailure(_ failure: OwnerFailure) {
        dropFailure = failure
        shell.announce(.failure(failure.summary))
    }

    /// Clears the drop-failure banner: the owner dismissed it, or a later drop worked. Any other
    /// edit that applies clears it too (`absorb(_:)`).
    public func dismissDropFailure() {
        dropFailure = nil
    }

    /// Whether the WYSIWYG find bar is showing (#1588 Task 19) — `EditMenuSkeletonCommands`'s
    /// Edit ▸ Find dispatch flips this on; `WYSIWYGFindBar` flips it off.
    public var isFindBarPresented = false

    /// The words in the find bar. Find Next and Find Previous also look for them when the bar is closed.
    public var findQuery = "" {
        didSet { if findQuery != oldValue { findFoundNothing = false } }
    }

    /// Whether the page doesn't have the words.
    public private(set) var findFoundNothing = false

    /// Performs a native in-page find — no custom highlighting/DOM
    /// manipulation needed, the web view handles scroll-to-match and highlight itself. With no words yet, it
    /// opens the find bar.
    public func find(backwards: Bool = false) {
        let query = findQuery
        guard !query.isEmpty else {
            isFindBarPresented = true
            return
        }
        page?.find(query, backwards: backwards) { [weak self] in self?.didFind(query, found: $0) }
    }

    /// VoiceOver is in the find bar or in the page, and the words "Not found" are in neither.
    public func didFind(_ query: String, found: Bool) {
        guard query == findQuery else { return }
        findFoundNothing = !found
        guard !found else { return }
        // With the bar closed, nothing on the screen says it.
        if !isFindBarPresented { shell.beep() }
        shell.announce(.notFound(query: query))
    }

    /// Bridges this canvas's applied ops into the window's `UndoManager` for real ⌘Z/⇧⌘Z (#1225,
    /// Task 9). Wired via `addOpAppliedListener` below at `init` time, so callers (`PreviewModel`)
    /// don't need to know about undo at all — they only set `undoCoordinator.undoManager`. `lazy`,
    /// same reason as `SiteContentActions.undoCoordinator`: its `perform` closure captures
    /// `self`, which isn't available yet inside `init` before all stored properties are set.
    /// `@ObservationIgnored`: not view-relevant state, same as `SiteWindowModel`'s coordinators.
    ///
    /// Awaits `apply(_:)` — not `submit(_:)` — to completion and reports a `WYSIWYGPerformOutcome`
    /// describing whether the op actually landed. Using `apply(_:)` (which skips `fireOpApplied`)
    /// is load-bearing, not a style choice: `WYSIWYGUndoCoordinator.register` already re-registers
    /// the opposite undo/redo direction itself once this `Performer` returns `.applied`. If this
    /// replayed through `submit(_:)` instead, `submit`'s own `fireOpApplied` call would *also*
    /// reach `registerApplied`, double-registering the same step and corrupting `UndoManager`'s
    /// undo/redo stacks. `.applied(freshInverse:)` carries the transport's more accurate reversal
    /// of what was just performed (or `nil` when it has no better answer than the already-
    /// registered guess), while `.rejected` (e.g. a version-mismatch conflict) means the document
    /// didn't change, so a rejection never re-registers a (now-wrong) next step either.
    @ObservationIgnored
    public lazy var undoCoordinator = WYSIWYGUndoCoordinator { [weak self] step in
        guard let self else { return .rejected }
        let (result, freshInverse) = await self.apply(step)
        switch result {
        case .applied:
            // #2366: an undone Choose… or drop leaves its file unused (moved out of the published
            // site); a redo uses it again (moved back). Part of the same undo step, not a new one.
            await self.reconcileMedia()
            return .applied(freshInverse: freshInverse)
        case .rejected:
            return .rejected
        }
    }

    // MARK: - Embeds (#2944)

    // Kept here and not in the inspector's model, which is made again when the block's address changes
    // and when the owner selects another block.

    /// Addresses whose service said that other sites can't show the page.
    public var refusedEmbedAddresses: Set<String> = []
    /// What the owner pasted in a block and the page doesn't have yet.
    public var pendingEmbeds: [BlockId: PendingEmbed] = [:]

    // MARK: - Media files (#2366)

    /// The open site's `Source/` directory, for `reconcileMedia()` and `commitMedia(_:)`. Set by
    /// `PreviewModel`; `nil` (no site, or a test that doesn't need it) makes both a no-op.
    @ObservationIgnored public var mediaSiteDirectory: URL?

    /// Site paths this canvas's **Choose…** and drops added, and sound or video files a
    /// **Choose…** replaced — the only files `reconcileMedia()` will ever move.
    @ObservationIgnored private(set) var trackedMediaPaths: Set<String> = []

    /// Injectable so tests observe the commits `commitMedia(_:)` makes; `nil` commits to the
    /// site's repository.
    @ObservationIgnored public var mediaCommit: SettingsCommitter.Commit?

    /// Commits pictures, sound and video files that were added to `public/`, changed or taken out
    /// of it, named by the site path a block's `src` holds. A publish leaves out what isn't
    /// committed, so the page would point to a file that isn't on the live site (#2679).
    ///
    /// Call it after the page edit has applied: that edit is committed by then, so the two don't
    /// use the repository at once.
    public func commitMedia(_ paths: [String]) async {
        guard let siteDirectory = mediaSiteDirectory else { return }
        let files = paths.compactMap { WYSIWYGAssetLocator.sourceRelativePath(src: $0, siteDirectory: siteDirectory) }
        await SettingsCommitter.commitChanged(
            files, in: siteDirectory, message: "anglesite: update media files", commit: mediaCommit).value
    }

    public func trackMedia(_ paths: [String]) {
        trackedMediaPaths.formUnion(paths)
    }

    /// Moves each tracked file out of the published site when no page uses it any more, and back
    /// when one does (`WYSIWYGMediaHolding`). The open page's live model counts as a use, since
    /// it can be ahead of the page file on disk.
    public func reconcileMedia() async {
        guard let siteDirectory = mediaSiteDirectory, !trackedMediaPaths.isEmpty else { return }
        let paths = trackedMediaPaths
        var live = Set<String>()
        for node in model.blocks.values {
            for value in node.props.values {
                if case .string(let string) = value { live.insert(string) }
            }
        }
        let inUse = live
        let changes = await Task.detached(priority: .utility) {
            WYSIWYGMediaHolding.reconcile(paths: paths, siteDirectory: siteDirectory, alsoReferenced: inUse)
        }.value
        await commitMedia(changes.map(\.path))
    }

    /// Fires after every **newly submitted** op, with its inverse — deliberately *not* after an
    /// undo/redo replay, which reaches the model through `apply(_:)` and must not re-register
    /// itself as a new undo step (see `undoCoordinator`'s doc comment). A list rather than a single
    /// closure so future subscribers can coexist without silently overwriting each other, the
    /// failure mode a single-closure property would have.
    ///
    /// Quality-gate re-analysis is **not** wired here: it has to fire on every model change,
    /// including undo/redo, so it hangs off `absorb(_:)` instead — the shared "model changed"
    /// funnel both `sendAndApply(_:)` and `sendAndApplyServerInverse(_:)` return through — see
    /// `runQualityGates`.
    private var opAppliedListeners: [(Op, WYSIWYGReversal, BlockModel) -> Void] = []

    public func addOpAppliedListener(_ listener: @escaping (Op, WYSIWYGReversal, BlockModel) -> Void) {
        opAppliedListeners.append(listener)
    }

    private func fireOpApplied(_ op: Op, _ inverse: WYSIWYGReversal, _ model: BlockModel) {
        for listener in opAppliedListeners { listener(op, inverse, model) }
    }

    /// Test-only seam: overrides the `targetVersion` a submitted envelope carries, so a test can
    /// force a version-mismatch rejection without needing two controllers racing a real one.
    public var forceTargetVersion: String?

    /// Whether any op has applied since this canvas mounted — the interim "uncommitted ops"
    /// signal `WindowEditedStateBridge` (#1588 Task 17) drives the titlebar edited-dot from.
    /// Explicitly *not* a real git-dirty flag: against `StubWYSIWYGHostTransport` every applied op
    /// is only ever in-memory, so this stays true for the rest of the editing session once set —
    /// the design doc flags this as a stand-in until #1222's real backend lands.
    public private(set) var hasUncommittedOps = false

    /// Set by `PreviewView`'s `onWebView` callback (`SiteWindow.previewPane(for:)`) once the
    /// underlying web view exists, so `applyFormat(_:href:)` (#1225 Task 10) has something to
    /// call into. Weak: the view owns the web view's lifetime, matching `PreviewModel.webView`'s
    /// own pattern.
    public weak var page: (any WYSIWYGPage)?

    /// Set by `PreviewModel.enterEditMode` once the open site's `Source/` directory is known — `nil`
    /// until then, in which case `runQualityGates` below simply has nothing to analyze against yet.
    public var qualityGateContext: GateContext?

    /// The most recent quality-gate analysis result, or `nil` before the first applied op (or if
    /// `qualityGateContext` was never set). Exposed for testability without a real web view — same
    /// reasoning as `mountScript(for:)`'s split from `mountEngine()` below.
    public private(set) var lastQualityGateResult: QualityGateRunner.Result?

    /// The blocks that the owner can add: the one list for the `/` menu, the Insert menu, the toolbar's
    /// `+` menu and the block palette (#2831).
    public let blockPalette: [WYSIWYGBlockPaletteEntry]

    /// `blockPalette` is in the owner's language (`WYSIWYGBlockPalette.entries`).
    public init(
        initialModel: BlockModel, transport: any WYSIWYGHostTransport, blockPalette: [WYSIWYGBlockPaletteEntry],
        shell: any WYSIWYGShell
    ) {
        self.blockPalette = blockPalette
        self.shell = shell
        self.model = initialModel
        self.transport = transport
        addOpAppliedListener { [weak self] op, inverse, _ in
            guard let self else { return }
            self.undoCoordinator.registerApplied(
                op: op, inverse: inverse, actionName: self.undoActionNameForNextRegistration ?? "Edit")
        }
    }

    @discardableResult
    public func submit(_ op: Op) async -> OpResult {
        await submitReportingReversal(op).result
    }

    /// `submit(_:)` with the undo step named `undoActionName` ("Undo Choose File", #2366) rather
    /// than the default "Edit".
    @discardableResult
    public func submit(_ op: Op, undoActionName: String) async -> OpResult {
        await submitReportingReversal(op, undoActionName: undoActionName).result
    }

    /// `submit(_:)`, plus the transport's own reversal of the applied op, when it gave one. Cut
    /// (#2316) reads the block's source markup from the reversal of its delete. `undoActionName`
    /// names the undo step ("Undo Cut"); `nil` keeps the default "Edit".
    private func submitReportingReversal(
        _ op: Op, undoActionName: String? = nil
    ) async -> (result: OpResult, freshInverse: WYSIWYGReversal?) {
        beginChange()
        defer { endChange() }
        let (result, freshInverse) = await apply(.op(op))
        if case .applied(let newModel) = result {
            hasUncommittedOps = true
            // Set and cleared with no suspension between, so only this op's registration sees it,
            // even when an engine op applies while this one is in flight.
            undoActionNameForNextRegistration = undoActionName
            fireOpApplied(op, Self.registeredReversal(for: op, freshInverse: freshInverse), newModel)
            undoActionNameForNextRegistration = nil
        }
        return (result, freshInverse)
    }

    // MARK: - Changes that still run

    @ObservationIgnored private var runningChanges = 0
    @ObservationIgnored private var waitingForChanges: [CheckedContinuation<Void, Never>] = []

    /// Starts a change for ``finishChanges()``. Call ``endChange()`` once, when Undo has its step.
    func beginChange() { runningChanges += 1 }

    /// Ends a change that ``beginChange()`` started.
    func endChange() {
        runningChanges -= 1
        guard runningChanges == 0 else { return }
        let waiting = waitingForChanges
        waitingForChanges = []
        for one in waiting { one.resume() }
    }

    /// Waits until Undo has a step for each change that runs now. An Undo before that takes back the step
    /// before it.
    public func finishChanges() async {
        guard runningChanges > 0 else { return }
        await withCheckedContinuation { waitingForChanges.append($0) }
    }

    /// Read by the undo-registration listener in `init` — see `submitReportingReversal`.
    @ObservationIgnored private var undoActionNameForNextRegistration: String?

    /// Decides which reversal to register for an applied `op`. `editText` always uses the
    /// client-computed inverse, never a transport-supplied `freshInverse` — server-computed editText
    /// inverses drop `previousRuns` on the wire (`WYSIWYGOpTranslator`'s editText encoding carries
    /// only `runs`), so a `.wire` reversal would break `WYSIWYGUndoCoordinator`'s typing-coalescing
    /// invariant (a coalesced multi-tick undo session would restore to the wrong intermediate tick
    /// instead of the session's true baseline — #1225 Finding 5). editText also has no structural
    /// id-drift risk in the first place: editing a text node's content doesn't change the tree shape
    /// or renumber any node's id, unlike insert/delete/move, so there's no correctness reason to
    /// prefer the server inverse here.
    private static func registeredReversal(for op: Op, freshInverse: WYSIWYGReversal?) -> WYSIWYGReversal {
        if case .editText = op {
            return .op(WYSIWYGOpInverter.invert(op))
        }
        return freshInverse ?? .op(WYSIWYGOpInverter.invert(op))
    }

    /// Replays one reversal step against the transport and updates `model` — the shared core
    /// used by `submit(_:)` (wrapping a fresh user-issued `Op`) and `undoCoordinator`'s
    /// `Performer` (replaying whatever `WYSIWYGReversal` is registered for an undo/redo fire).
    /// Does not fire `fireOpApplied`; callers that need the notification do so themselves after
    /// inspecting the result, same division of responsibility `apply(_:)`/`submit(_:)` already
    /// had before #1602.
    private func apply(_ reversal: WYSIWYGReversal) async -> (result: OpResult, freshInverse: WYSIWYGReversal?) {
        switch reversal {
        case .op(let op):
            let envelope = OpEnvelope(id: UUID().uuidString, targetVersion: forceTargetVersion ?? model.version, op: op)
            return await sendAndApply(envelope)
        case .wire(let inverse):
            return await sendAndApplyServerInverse(inverse)
        case .steps(let steps):
            return await applyAll(steps)
        }
    }

    /// Applies `steps` one after the other, all or none: when one is refused, the ones before it are taken
    /// back. The reversal undoes them in the opposite order.
    private func applyAll(_ steps: [WYSIWYGReversal]) async -> (result: OpResult, freshInverse: WYSIWYGReversal?) {
        var result = OpResult.applied(model: model)
        var inverses: [WYSIWYGReversal] = []
        for step in steps {
            let applied = await apply(step)
            result = applied.result
            guard case .applied = result else {
                for inverse in inverses { _ = await apply(inverse) }
                return (result, nil)
            }
            if case .op(let op) = step, case .setProp = op {
                // The server's inverse fits only the page as it was right after this step. The inverse of the
                // step after it doesn't bring back each byte of that, such as the place of an attribute in the
                // tag. An attribute doesn't renumber the blocks, so this one fits the page at any time.
                inverses.insert(.op(WYSIWYGOpInverter.invert(op)), at: 0)
            } else if let inverse = applied.freshInverse {
                inverses.insert(inverse, at: 0)
            } else if case .op(let op) = step {
                inverses.insert(.op(WYSIWYGOpInverter.invert(op)), at: 0)
            }
        }
        return (result, .steps(inverses))
    }

    /// Changes the microdata of the element `blockId` to `microdata`, as one undo step. Returns whether it
    /// landed; when it didn't, the page is as it was.
    public func setMicrodata(_ microdata: Microdata, of blockId: BlockId) async -> Bool {
        guard let node = model.blocks[blockId], let source = await microdataSource(of: blockId),
              model.blocks[blockId] == node
        else { return false }
        let edits = microdata.edits(from: node)
        guard !edits.isEmpty else { return true }
        guard source.locked.isDisjoint(with: edits.map(\.attribute)) else { return false }
        let steps = edits.map { edit in
            WYSIWYGReversal.op(.setProp(
                blockId: blockId, propName: edit.attribute.rawValue, value: edit.value.map(PropValue.string) ?? .null,
                previousValue: node.props[edit.attribute.rawValue].map(Self.writable) ?? .null))
        }
        let (result, inverse) = await applyAll(steps)
        guard case .applied = result, let inverse else { return false }
        hasUncommittedOps = true
        undoCoordinator.registerApplied(
            steps: inverse, redo: .steps(steps), actionName: shell.words.changeMicrodata)
        return true
    }

    /// An attribute with no value, such as `itemscope`, as an edit can write it: `null` would remove it.
    private static func writable(_ value: PropValue) -> PropValue { value == .null ? .string("") : value }

    /// How the microdata of the element is written. `nil` when the page's source can't be read now.
    public func microdataSource(of blockId: BlockId) async -> MicrodataSource? {
        guard let markup = await openingMarkup(of: blockId) else { return nil }
        return AstroMarkup.microdataSource(onTagOf: markup)
    }

    /// Reads what the page says to search engines, as the browser shows it: the JSON-LD, the values of the
    /// elements that have a property, and what its layout and its blocks add.
    public func readPageFacts() async -> PageFacts {
        guard let page else { return PageFacts() }
        var attributes: [BlockId: String] = [:]
        var references: Set<String> = []
        for (id, block) in model.blocks {
            let microdata = Microdata(of: block)
            references.formUnion(microdata.references)
            guard !microdata.properties.isEmpty else { continue }
            if case .attribute(let name, _) = model.microdataValue(of: id) { attributes[id] = name } else { attributes[id] = "" }
        }
        let reply = try? await page.call(
            """
            const isHeld = (element) => {
              for (let at = element; at; at = at.parentElement) {
                if (at !== element && at.hasAttribute("itemscope")) return true;
                if (at.id && document.querySelector(`[itemscope][itemref~="${CSS.escape(at.id)}"]`)) return true;
              }
              return false;
            };
            const values = {};
            const held = [];
            for (const [id, attribute] of Object.entries(attributes)) {
              const found = Array.from(document.querySelectorAll(`[data-anglesite-block-id="${CSS.escape(id)}"]`));
              if (found.length === 1) values[id] = attribute ? found[0].getAttribute(attribute) : found[0].textContent;
              // An element that isn't there can't be said to be in no item.
              if (found.every(isHeld)) held.push(id);
            }
            const scripts = document.querySelectorAll('script[type="application/ld+json"]');
            return {
              values, held, ids: references.filter((id) => document.getElementById(id)),
              scripts: Array.from(scripts, (script) => script.textContent),
            };
            """,
            arguments: ["attributes": attributes, "references": Array(references)], in: .isolated) as? [String: Any]
        guard let reply else { return PageFacts() }
        return PageFacts(
            scripts: reply["scripts"] as? [String] ?? [],
            values: (reply["values"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String },
            ids: (reply["ids"] as? [String]).map(Set.init), held: Set(reply["held"] as? [String] ?? []))
    }

    /// Sends `envelope` to the transport verbatim and applies the result to `model` — the shared
    /// core of both `apply(_:)`'s `.op` case (which builds a fresh envelope from `model.version`)
    /// and `sendOp(_:)` (the `WYSIWYGHostTransport` conformance below, whose caller — the JS engine
    /// — already computed `targetVersion` and must not have it silently replaced). When `transport`
    /// conforms to `WYSIWYGServerInvertibleTransport` (true for `SidecarWYSIWYGHostTransport`,
    /// false for `StubWYSIWYGHostTransport`), also surfaces the server-computed reversal for the
    /// applied op (#1602 item 2) instead of leaving the caller to fall back to
    /// `WYSIWYGOpInverter.invert` unconditionally.
    private func sendAndApply(_ envelope: OpEnvelope) async -> (result: OpResult, freshInverse: WYSIWYGReversal?) {
        inFlightOps += 1
        defer { inFlightOps -= 1 }
        let before = model
        let mountsBefore = mountCount
        let result: OpResult
        var serverInverse: WireInverse?
        if let invertible = transport as? any WYSIWYGServerInvertibleTransport {
            (result, serverInverse) = await invertible.sendOpReportingServerInverse(envelope)
        } else {
            result = await transport.sendOp(envelope)
        }
        if case .rejected(let reason, let message, _) = result {
            await LogCenter.shared.append(
                source: "wysiwyg", level: .warn, text: "edit refused: \(reason.rawValue) — \(message ?? "no detail")")
        }
        if case .applied(let newModel) = result {
            // The page's engine renames its own selection when it gets the answer, but the dev server
            // can reload the page before that (#2831).
            if let selected = selectedBlockId, let placed = newModel.placedId(of: selected, by: envelope.op, on: before) {
                selectedBlockId = placed
            }
            if mountCount != mountsBefore { catchUpEngine(with: newModel) }
        }
        return (await absorb(result), serverInverse.map(WYSIWYGReversal.wire))
    }

    /// Gives `newModel` to an engine that was mounted while the op that made it was in flight. That
    /// engine started from the model before the op, and it never gets the op's answer.
    private func catchUpEngine(with newModel: BlockModel) {
        page?.run(Self.modelUpdateScript(for: newModel))
        if let selectedBlockId, newModel.blocks[selectedBlockId] != nil { pushSelectionToEngine(selectedBlockId) }
    }

    /// The `WireInverse` counterpart to `sendAndApply(_:)` — replays a server-computed reversal
    /// verbatim via `WYSIWYGServerInvertibleTransport.applyServerInverse(_:requestId:)`, bypassing
    /// `WYSIWYGOpTranslator` entirely. A `.wire` reversal is only ever constructed (Task 6's
    /// `WYSIWYGUndoCoordinator`) from a reply THIS SAME transport produced, and the transport
    /// doesn't change mid-session, so the `as?` cast failing here is defensive, not an expected
    /// path — there's no `Op` to fall back to for a raw wire payload if it somehow did.
    private func sendAndApplyServerInverse(_ inverse: WireInverse) async -> (result: OpResult, freshInverse: WYSIWYGReversal?) {
        guard let invertible = transport as? any WYSIWYGServerInvertibleTransport else {
            return (.rejected(reason: .hostError, message: "transport cannot replay a server-computed inverse", freshModel: nil), nil)
        }
        inFlightOps += 1
        defer { inFlightOps -= 1 }
        let mountsBefore = mountCount
        let (result, serverInverse) = await invertible.applyServerInverse(inverse, requestId: UUID().uuidString)
        if case .applied(let newModel) = result, mountCount != mountsBefore { catchUpEngine(with: newModel) }
        if case .rejected(let reason, let message, _) = result {
            await LogCenter.shared.append(
                source: "wysiwyg", level: .error,
                text: "undo/redo replay rejected: \(reason.rawValue) — \(message ?? "no detail")")
        }
        return (await absorb(result), serverInverse.map(WYSIWYGReversal.wire))
    }

    /// Applies `result` to `model` (on `.applied`, or on `.rejected` when a `freshModel` came
    /// along for the ride) and re-runs the quality gates — factored out of `sendAndApply(_:)`/
    /// `sendAndApplyServerInverse(_:)` so both share the exact same "model changed" handling
    /// `sendAndApply(_:)` always had (see its pre-#1602 doc comment for why the gates hang off
    /// this funnel rather than the applied-op listener list). Returns `result` unchanged, so
    /// callers can chain `await absorb(...)` directly into their own return expression.
    private func absorb(_ result: OpResult) async -> OpResult {
        switch result {
        case .applied(let newModel):
            model = newModel
            // #2334: the page changed, so an older drop-failure message may no longer be true.
            dropFailure = nil
            suggestions.prune(against: newModel)
            await runQualityGates(model: newModel)
        case .rejected(_, _, let freshModel):
            if let freshModel {
                model = freshModel
                suggestions.prune(against: freshModel)
                await runQualityGates(model: freshModel)
            }
        }
        return result
    }

    /// Ops sent to the transport whose result hasn't come back yet. While any is in flight,
    /// `refreshFromSource()` stands down: the op's own result carries the newest model, and a
    /// refresh fetched mid-write could be either side of it.
    @ObservationIgnored
    private var inFlightOps = 0

    /// Brings the canvas up to date with the page's source after a change made outside it (#2215)
    /// — a sidecar tool or a chat edit that wrote the page inside the site runtime. Called by
    /// `PreviewModel.syncEditMode(toPath:)` when the preview reloads the page this canvas is for:
    /// any such write makes the dev server reload the page, and the reload re-mounts the engine
    /// from this controller's `model`, which is the pre-change one. A no-op when the source is
    /// still `model.version`, which is the usual case (the reload followed one of this canvas's own
    /// ops, whose result already updated `model`).
    ///
    /// `stillCurrent` is checked once the fetch returns: `false` (the owner navigated to another
    /// page meanwhile) drops the result, so a model for this page never reaches another page's
    /// engine through the shared web view.
    ///
    /// Selection survives when its block still exists in the new model; otherwise it clears, on
    /// both sides. Undo steps registered against the old version stay registered and are rejected
    /// safely if replayed (`UndoBridge`'s version check), same as for any other conflict.
    public func refreshFromSource(stillCurrent: () -> Bool = { true }) async {
        guard inFlightOps == 0, let refreshable = transport as? any WYSIWYGRefreshableTransport else { return }
        let before = model.version
        guard let fresh = await refreshable.refreshModel(knownVersion: before) else { return }
        guard stillCurrent() else { return }
        // An op landed while the fetch was out: its result is at least as new, so keep it.
        guard inFlightOps == 0, model.version == before else { return }
        await adoptOutsideModel(fresh, replacing: before)
    }

    private func adoptOutsideModel(_ fresh: BlockModel, replacing previousVersion: String) async {
        model = fresh
        // #2334: the page changed outside the canvas (Insert ▸ Image…, another editor), so an
        // older drop-failure message may no longer be true.
        dropFailure = nil
        suggestions.prune(against: fresh)
        if let selectedBlockId, fresh.blocks[selectedBlockId] == nil {
            self.selectedBlockId = nil
        }
        // The engine applies it in place (`WysiwygEngine`'s `onModelUpdate` → `ModelSync.applyModel`)
        // and drops its own selection the same way if the block is gone.
        page?.run(Self.modelUpdateScript(for: fresh))
        await LogCenter.shared.append(
            source: "wysiwyg", level: .info,
            text: "page changed outside the editor (\(previousVersion) → \(fresh.version)); canvas updated")
        await runQualityGates(model: fresh)
    }

    /// The script that pushes `model` into the mounted engine through
    /// `NativeHostTransport`'s `_handleModelUpdate` (`JS/wysiwyg-engine/src/host/native-host-transport.ts`).
    /// Static and pure so it's testable without a web view, like `mountScript(for:displayNames:selectedBlockId:)`.
    /// A no-op script if the model fails to encode, or if no engine is mounted (`?.`).
    public static func modelUpdateScript(for model: BlockModel) -> String {
        guard let data = try? JSONEncoder().encode(model), let json = String(data: data, encoding: .utf8) else { return "" }
        return "window.__anglesiteWysiwygHost?._handleModelUpdate?.(\(json))"
    }

    /// The Edit-menu Duplicate button's canvas-focused target (#1225 Task 11, generalized #1588
    /// Task 3). Duplicates into the block's real parent/slot, immediately after it — `locate(_:)`
    /// is what makes that possible; PR1 could only insert at the page root because this lookup
    /// didn't exist yet.
    ///
    /// A block with child blocks is copied by id (`duplicateOf`, #2351), so the host copies the
    /// whole subtree. A leaf block (no child blocks) keeps the plain insert, which already restores
    /// its props and text, so it does not depend on a sidecar that has `duplicateBlock`.
    public func duplicateSelectedBlock() async {
        guard let id = selectedBlockId, let node = model.blocks[id], let location = locate(id) else { return }
        let newId = UUID().uuidString
        let hasChildBlocks = node.slots.values.contains { !$0.isEmpty }
        let content = BlockNodeContent(
            kind: node.kind, componentName: node.componentName, props: node.props,
            slots: node.slots, sourceSpan: node.sourceSpan, richText: node.richText, manifestName: node.manifestName,
            duplicateOf: hasChildBlocks ? id : nil)
        await submit(.insertBlock(parentId: location.parentId, slot: location.slot, index: location.index + 1, newId: newId, block: content))
    }

    /// The canvas's own `.onDeleteCommand` target (#1225 Task 11, generalized #1588 Task 3) —
    /// reachable only when the canvas holds real keyboard focus (`hasKeyboardFocus`). Now handles
    /// nested blocks via `locate(_:)`, same reasoning as `duplicateSelectedBlock()` above.
    public func deleteSelectedBlock() async {
        guard let id = selectedBlockId, let node = model.blocks[id], let location = locate(id) else { return }
        await submit(.deleteBlock(parentId: location.parentId, slot: location.slot, index: location.index, blockId: id, block: node))
        selectedBlockId = nil
    }

    /// Where Move Up / Move Down (#2293) would put the selected block among its siblings in the
    /// same parent slot, or `nil` when there's no selection or the block is already first/last.
    /// Drives the Edit-menu and context-menu items' enablement as well as the move itself.
    public func moveTarget(for blockId: BlockId?, direction: SiblingMove.Direction)
        -> (parentId: ParentRef, slot: String, fromIndex: Int, toIndex: Int, siblingCount: Int)? {
        guard let blockId, let location = locate(blockId) else { return nil }
        let siblings = location.parentId == rootParentID
            ? model.rootIds
            : model.blocks[location.parentId]?.slots[location.slot] ?? []
        guard let toIndex = SiblingMove.destinationIndex(
            from: location.index, siblingCount: siblings.count, direction: direction) else { return nil }
        return (location.parentId, location.slot, location.index, toIndex, siblings.count)
    }

    /// True while a Move Up / Move Down op is in flight — see `moveSelectedBlock(_:)`.
    public private(set) var isMovingBlock = false

    public func canMoveSelectedBlock(_ direction: SiblingMove.Direction) -> Bool {
        !isMovingBlock && moveTarget(for: selectedBlockId, direction: direction) != nil
    }

    /// Edit ▸ Move Up / Move Down (⌥⌘↑/↓) and the block context menu's items (#2293) — the
    /// non-drag alternative to `drag-drop.ts`'s reorder (WCAG 2.2 SC 2.5.7). Moves the selected
    /// block one place within its own parent slot, keeps it selected, and tells VoiceOver where
    /// it went. `moveBlock` is invertible, so Edit ▸ Undo reverses it like a drag.
    ///
    /// One move at a time: a press that arrives while a move is in flight (key repeat, a quick
    /// double press) is dropped. Its op would be computed from the pre-move model, so it would be
    /// rejected as a version mismatch, and the reselect-by-position below assumes no overlap.
    public func moveSelectedBlock(_ direction: SiblingMove.Direction) async {
        guard !isMovingBlock, let id = selectedBlockId, let target = moveTarget(for: id, direction: direction) else { return }
        isMovingBlock = true
        defer { isMovingBlock = false }
        let result = await submit(.moveBlock(
            blockId: id,
            fromParentId: target.parentId, fromSlot: target.slot, fromIndex: target.fromIndex,
            toParentId: target.parentId, toSlot: target.slot, toIndex: target.toIndex))
        if case .applied(let newModel) = result {
            // A sidecar reparse may give the moved block a new id (its inverse names a
            // `newNodeId`); its parent keeps its id, so reselect by new position.
            let siblings = target.parentId == rootParentID
                ? newModel.rootIds
                : newModel.blocks[target.parentId]?.slots[target.slot] ?? []
            if siblings.indices.contains(target.toIndex) {
                let movedId = siblings[target.toIndex]
                selectedBlockId = movedId
                pushSelectionToEngine(movedId)
            }
            shell.announce(.moved(direction, newIndex: target.toIndex, siblingCount: target.siblingCount))
        }
    }

    /// The Edit ▸ Copy target for the canvas's block selection (#1588 Task 16) — writes real HTML
    /// + plain text via `WYSIWYGBlockClipboardWriter`, not just a debug string. Wired via
    /// `.onCopyCommand(active:perform:)` on `previewPane(for:)` (`SiteWindow.swift`), gated on
    /// `hasKeyboardFocus` the same way `deleteSelectedBlock()` is wired via `.onDeleteCommand` —
    /// **not** a `Commands`-level menu button, which would duplicate the system's default Edit ▸
    /// Copy item (#989/#1423's already-solved shape). Self-guards on `selectedBlockId` like
    /// `deleteSelectedBlock()` does, so callers don't need to check first.
    ///
    /// Block Paste (#2316): the HTML and plain text go on the pasteboard at once, so Copy always
    /// gives other apps something. Then the block's own source markup and component imports are
    /// read from the sidecar (`get_node_source`, which changes nothing) and added to the same
    /// pasteboard item as a `WYSIWYGBlockClipboardPayload`, the one a Cut writes, so block Paste
    /// treats a copy and a cut the same — here, on another page, or in a component's outline. The
    /// payload is added only while the pasteboard still holds this Copy: if anything wrote to it
    /// meanwhile, that wins. If the read fails, Copy is still the HTML and text: block Paste stays
    /// disabled for it, and nothing else changes. Returns the read, for tests to await.
    @discardableResult
    public func copySelectedBlock(to pasteboard: any WYSIWYGPasteboard) -> Task<Void, Never>? {
        guard let id = selectedBlockId, let node = model.blocks[id] else { return nil }
        Self.write(node, payload: nil, to: pasteboard)
        guard let nodeSourceClient else { return nil }
        let changeCount = pasteboard.changeCount
        let path = model.path, version = model.version, siteID = siteID
        return Task { @MainActor in
            guard let source = try? await nodeSourceClient.fetchNodeSource(path: path, nodeId: id, baseVersion: version),
                  pasteboard.changeCount == changeCount,
                  let data = WYSIWYGBlockClipboardPayload.copied(
                    kind: node.kind, componentName: node.componentName, source: source, siteID: siteID).encoded()
            else { return }
            pasteboard.add(block: data)
        }
    }

    /// Reads a copied block's source for block Paste (#2316) — see `copySelectedBlock`. Set by
    /// `PreviewModel`; `nil` (the stub transport, tests) leaves Copy as HTML and text only.
    public var nodeSourceClient: ComponentModelClient?

    /// The site this canvas edits, set by `PreviewModel`. Block Paste refuses a block cut from
    /// another site (#2316) — see `WYSIWYGBlockClipboardPayload.siteID`.
    public var siteID: String?

    /// True while the owner edits text inside a block — mirrored from the engine's
    /// `text-editing-changed` bridge message (#2316). Then Edit ▸ Cut, Copy, Paste and
    /// Delete act on the text, so the block ones in `SiteWindow` have no action. The block context
    /// menu still offers them, as it offers Delete: a right-click on a block asks about the block.
    public var isEditingText = false

    @ObservationIgnored private var textEditingRevision = -Double.infinity

    /// Takes one `text-editing-changed` message. An arrow key that goes from one paragraph to the next
    /// ends one text session and starts another, and the two messages can be handled in either order
    /// (#2831): with the older one last, ⌘X in the text would cut the whole block.
    public func updateTextEditing(_ editing: Bool, revision: Double) {
        guard revision > textEditingRevision else { return }
        textEditingRevision = revision
        isEditingText = editing
    }

    /// True while a block Cut or Paste op is in flight. A second Cut or Paste (key repeat) is
    /// dropped: its op would be computed from the old model, and it would be rejected as a
    /// version mismatch.
    public private(set) var isTransferringBlock = false

    public var canCutSelectedBlock: Bool {
        !isTransferringBlock && selectedBlockId.flatMap { model.blocks[$0] } != nil
    }

    /// Edit ▸ Cut for the canvas's block selection (#2316). Deletes the block, then writes it to
    /// the pasteboard: HTML and plain text for other apps (as Copy does), and a
    /// `WYSIWYGBlockClipboardPayload` for block Paste. The payload's markup comes from the
    /// sidecar's own reversal of the delete, so Paste puts back the whole block, children and
    /// text included. Nothing goes on the pasteboard if the delete is rejected. Edit ▸ Undo
    /// reverses the delete like any other.
    public func cutSelectedBlock(to pasteboard: any WYSIWYGPasteboard) async {
        guard canCutSelectedBlock, let id = selectedBlockId, let node = model.blocks[id],
              let location = locate(id) else { return }
        isTransferringBlock = true
        defer { isTransferringBlock = false }
        let (result, reversal) = await submitReportingReversal(
            .deleteBlock(parentId: location.parentId, slot: location.slot, index: location.index, blockId: id, block: node),
            undoActionName: shell.words.cut)
        guard case .applied = result else { return }
        if selectedBlockId == id { selectedBlockId = nil }
        var serverInverse: WireInverse?
        if case .wire(let inverse)? = reversal { serverInverse = inverse }
        let payload = WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: serverInverse, siteID: siteID)
        Self.write(node, payload: payload, to: pasteboard)
    }

    public func canPasteBlock(from pasteboard: any WYSIWYGPasteboard) -> Bool {
        !isTransferringBlock && Self.pastedContent(from: pasteboard, siteID: siteID) != nil
    }

    /// Where block Paste puts the block: right after the selected block, in the same slot, or at
    /// the end of the page when nothing is selected.
    func pasteTarget() -> (parentId: ParentRef, slot: String, index: Int) {
        if let selectedBlockId, let location = locate(selectedBlockId) {
            return (location.parentId, location.slot, location.index + 1)
        }
        let place = model.placeForNewBlock(after: nil)
        return (place.parentId, place.slot, place.index)
    }

    /// Edit ▸ Paste for a block that Cut put on the pasteboard (#2316) — see `pasteTarget()` for
    /// where it goes. Selects the pasted block and tells VoiceOver its position. Does nothing for
    /// a pasteboard with no block of this site on it.
    public func pasteBlock(from pasteboard: any WYSIWYGPasteboard) async {
        guard !isTransferringBlock, let content = Self.pastedContent(from: pasteboard, siteID: siteID) else { return }
        let target = pasteTarget()
        isTransferringBlock = true
        defer { isTransferringBlock = false }
        let (result, _) = await submitReportingReversal(
            .insertBlock(parentId: target.parentId, slot: target.slot, index: target.index, newId: UUID().uuidString, block: content),
            undoActionName: shell.words.paste)
        guard case .applied(let newModel) = result else { return }
        // A sidecar reparse gives the pasted block an id of its own, not `newId`; its parent keeps
        // its id, so select by position, as Move Up / Move Down do.
        let siblings = target.parentId == rootParentID
            ? newModel.rootIds
            : newModel.blocks[target.parentId]?.slots[target.slot] ?? []
        guard siblings.indices.contains(target.index) else { return }
        let pastedId = siblings[target.index]
        selectedBlockId = pastedId
        pushSelectionToEngine(pastedId)
        shell.announce(.pasted(newIndex: target.index, siblingCount: siblings.count))
    }

    private static func pastedContent(from pasteboard: any WYSIWYGPasteboard, siteID: String?) -> BlockNodeContent? {
        guard let data = pasteboard.block(),
              let payload = WYSIWYGBlockClipboardPayload.decode(data) else { return nil }
        return payload.content(forPasteInto: siteID)
    }

    /// Writes `node` as HTML + plain text, and `payload` when given, as one pasteboard item.
    private static func write(_ node: BlockNode, payload: WYSIWYGBlockClipboardPayload?, to pasteboard: any WYSIWYGPasteboard) {
        let (html, plain) = WYSIWYGBlockClipboardWriter.render(node)
        pasteboard.write(html: html, plainText: plain, block: payload?.encoded())
    }

    /// Adds a new block, for the block palette, the Insert menu and the toolbar's `+` menu (#2831). With
    /// the caret in a text, it goes where `/` would put it, and an empty text becomes it. Otherwise it
    /// goes after the selected block, or at the end of the page (`BlockModel.placeForNewBlock`).
    ///
    /// A refused insert shows the same message on the canvas as a refused drop, and is logged. It
    /// can be a site whose `blocks.manifest.json` has no block with this name.
    public func insertBlock(_ item: WYSIWYGSlashMenuItem, logCenter: LogCenter = .shared) async {
        if item.id == WYSIWYGTextType.equation { return await editEquation(logCenter: logCenter) }
        if item.block.componentName == SiteDrawing.componentName { return await addDrawing(logCenter: logCenter) }
        await addBlock(item.block, logCenter: logCenter)
    }

    private func addBlock(_ block: WYSIWYGSlashMenuItem.Block, logCenter: LogCenter) async {
        if await insertAtCaret(block) {
            dismissDropFailure()
            return
        }
        let result = await insertBlock(block, at: model.placeForNewBlock(after: selectedBlockId))
        await reportInsert(of: block.componentName, result, logCenter: logCenter)
    }

    private func reportInsert(of name: String, _ result: OpResult, logCenter: LogCenter) async {
        switch result {
        case .applied:
            dismissDropFailure()
        case .rejected(let reason, let message, _):
            await logCenter.append(
                source: WYSIWYGImageAssetIngestor.logSource, level: .error,
                text: "insert of \(name) was refused: \(reason.rawValue) — \(message ?? "no detail")")
            reportDropFailure(shell.refusedBlock(reason: reason, message: message))
        }
    }

    /// Whether the Insert menu can add `element` at the selected block (`BlockModel.addition`). A search
    /// form sends the visitor to the site's search page, so a site without that page has no use for one.
    public func canAdd(_ element: WYSIWYGPageElement) -> Bool {
        if element == .search {
            guard let page = mediaSiteDirectory?.appending(path: WYSIWYGPageElement.searchPageSource),
                  FileManager.default.fileExists(atPath: page.path(percentEncoded: false)) else { return false }
        }
        return addition(of: element) != nil
    }

    private func addition(of element: WYSIWYGPageElement) -> BlockModel.Addition? {
        model.addition(of: element, selected: selectedBlockId, words: shell.words.elements)
    }

    /// Adds `element` from the Insert menu, with all that it needs. Most are new blocks, which go where
    /// every new block goes. A header, a footer, a figure and a heading group change what is there.
    public func add(_ element: WYSIWYGPageElement, logCenter: LogCenter = .shared) async {
        switch addition(of: element) {
        case nil: return
        case .block(let block)?: return await addBlock(block, logCenter: logCenter)
        case .change?: break
        }
        // What was typed is part of what the change goes around.
        if isEditingText { await saveText() }
        guard case .change(let op, let newId)? = addition(of: element) else { return }
        await reportInsert(of: element.rawValue, await submitAndSelectNew(op, selecting: newId), logCenter: logCenter)
    }

    /// Ends the edit of a text, and waits until what was typed is saved.
    public func saveText() async {
        _ = try? await page?.call(
            "await window.__anglesiteWysiwygBlockTyping?.save()", arguments: [:], in: .page)
    }

    /// Insert ▸ Line Break, which is ⇧Return in the text.
    public func insertLineBreak() {
        page?.run("window.__anglesiteWysiwygRichTextEditor?.insertLineBreak()")
    }

    /// Insert ▸ Line Break Opportunity.
    public func insertWordBreak() {
        page?.run("window.__anglesiteWysiwygRichTextEditor?.insertWordBreak()")
    }

    /// The page adds the block itself, so that the edit goes on in it. `false` with no caret in a text.
    private func insertAtCaret(_ block: WYSIWYGSlashMenuItem.Block) async -> Bool {
        guard isEditingText, let page, let data = try? JSONEncoder().encode(block),
              let json = String(data: data, encoding: .utf8) else { return false }
        let reply = try? await page.call(
            "return await window.__anglesiteWysiwygBlockTyping?.insertOrSave(JSON.parse(block)) ?? false",
            arguments: ["block": json], in: .page)
        return reply as? Bool == true
    }

    /// Adds a new block at `place`, with what is in it, and selects it.
    @discardableResult
    public func insertBlock(_ block: WYSIWYGSlashMenuItem.Block, at place: BlockModel.Place) async -> OpResult {
        await submitAndSelectNew(model.inserting(block, at: place))
    }

    /// Submits an `insertBlock` op and selects the newly-inserted block on success — originally
    /// the drop handler's own selection-on-drop entry point (#1672's resolved default 1: "a
    /// controller method rather than a direct field write, matching how `deleteSelectedBlock()`
    /// owns selection changes today"), and now also `insertBlock(_:)`'s shared path so every
    /// insert-from-palette surface gets the same selection feedback a drop already had. Leaves
    /// `selectedBlockId` untouched on rejection: there's no new block to select if the op never
    /// landed.
    /// `undoActionName` names the undo step (a media drop's "Undo Add Video", #2366); `nil` keeps
    /// the default "Edit".
    @discardableResult
    public func insertBlockAndSelect(
        parentId: ParentRef, slot: String, index: Int, newId: BlockId, block: BlockNodeContent,
        undoActionName: String? = nil
    ) async -> OpResult {
        await submitAndSelectNew(
            .insertBlock(parentId: parentId, slot: slot, index: index, newId: newId, block: block), undoActionName: undoActionName)
    }

    /// Selects the new block that `op` adds, or the one inside it with the id `selecting`.
    private func submitAndSelectNew(_ op: Op, selecting: BlockId? = nil, undoActionName: String? = nil) async -> OpResult {
        let before = model
        let result = await submitReportingReversal(op, undoActionName: undoActionName).result
        if case .applied(let newModel) = result {
            let added: BlockId? = switch op {
            case .insertBlock(_, _, _, let id, _): id
            case .replaceBlocks(_, _, _, let inserted): inserted.first { !$0.existing }?.node.id
            default: nil
            }
            // The sidecar gives the block an id of its own.
            if let id = (selecting ?? added).map({ newModel.placedId(of: $0, by: op, on: before) ?? $0 }) {
                selectedBlockId = id
                pushSelectionToEngine(id)
            }
        }
        return result
    }

    /// Pushes a native-initiated selection into the JS engine's own `selection` state (#1672
    /// final review, Finding 4). Every other place `selectedBlockId` changes today either mirrors
    /// a JS-originated event (`PreviewView`'s `selection-changed`/`focus-inspector` bridge
    /// messages) or is itself preceded by JS already updating its own selection first — the
    /// `contextmenu` handler in `mount.ts` calls `engine.selection.select(blockId)` *before*
    /// posting the `context-menu` message, so `WYSIWYGBlockContextMenu`'s own
    /// `selectedBlockId = context.blockId` writes just mirror what JS already did.
    /// `insertBlockAndSelect` above is the first native-initiated selection with no such
    /// JS-side counterpart to follow it — a Finder/Photos drop, or a palette/menu/toolbar insert,
    /// none of which are a click JS ever saw: without this, the inspector would show the newly
    /// inserted block selected while the canvas's own visual selection handles, and JS-side
    /// keyboard handling (`keyboard-nav.ts`, which reads `engine.selection.current` directly, not
    /// this native mirror), silently stayed on whatever was selected before — or nothing, most
    /// commonly, since none of these require an existing selection.
    ///
    /// Reuses `applyFormat(_:href:)`'s existing bridge shape rather than adding a new one:
    /// `SelectionState.select(_:)` (`JS/wysiwyg-engine/src/selection.ts`) already exists and is
    /// exposed on the global `window.__anglesiteWysiwygEngine` `mount.ts` sets up, so this needs
    /// no JS/TypeScript engine change. Calling it fires the engine's own `selection-changed`
    /// event, which round-trips back through the bridge to `selectedBlockId = newId` again — a
    /// harmless no-op since it's already that value. Fire-and-forget/best-effort like
    /// `applyFormat`: a `nil` `page` or an unmounted engine (`?.`) no-ops harmlessly.
    private func pushSelectionToEngine(_ blockId: BlockId) {
        page?.run("window.__anglesiteWysiwygEngine?.selection.select(\(Self.jsStringLiteral(blockId)))")
    }

    /// Selects `blockId` on the page and in the inspector.
    public func select(_ blockId: BlockId) {
        selectedBlockId = blockId
        pushSelectionToEngine(blockId)
    }

    /// The Format menu's entry point for each format and for Remove Link (#1225 Task 10, #2216) — posts into the
    /// mounted `RichTextEditor` (`JS/wysiwyg-engine/src/rich-text.ts`) via the same global the
    /// build's `mount.ts` exposes it under. `command` is a `WYSIWYGTextBar.Format` or `"unlink"`.
    /// Add Link… goes through `presentLinkEditor()` instead, which asks for the address first. Fire-and-forget, same as
    /// `ComponentStyleInspectorPane`'s canvas-command calls: the JS side no-ops silently if there's
    /// no active editing session (`RichTextEditor`'s own `#activeElement` guard) or the script
    /// hasn't mounted yet (`?.`), so there is nothing meaningful to await here.
    public func applyFormat(_ command: String, href: String? = nil) {
        var script = "window.__anglesiteWysiwygRichTextEditor?.applyFormat(\(Self.jsStringLiteral(command))"
        if let href {
            script += ", \(Self.jsStringLiteral(href))"
        }
        script += ")"
        page?.run(script)
    }

    /// Puts plain text at the caret in the page, for Paste and Match Style (`PasteHandler.pasteText`).
    public func pasteText(_ text: String) {
        guard let page else { return }
        Task {
            _ = try? await page.call(
                "window.__anglesiteWysiwygPaste?.pasteText(text)", arguments: ["text": text], in: .page)
        }
    }

    private static let turnableTags: Set = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "address", "li", "dt", "dd"]

    /// What `blockId` is now, as a text type of the Format menu (#2831): its tag, or that of its list or
    /// its quote. An item in a list that a component makes is only `li`. `nil` for all that isn't a text,
    /// or that can't be edited here.
    public func textType(of blockId: BlockId) -> String? {
        guard let block = model.blocks[blockId], block.kind == .text, block.textLocked != true,
              Self.turnableTags.contains(block.componentName) else { return nil }
        let outer = parent(of: blockId)?.componentName
        switch block.componentName {
        case "p": return outer == "blockquote" ? "blockquote" : "p"
        case "li": return outer == "ul" || outer == "ol" ? outer : "li"
        case "dt", "dd": return outer == "dl" ? "dl" : nil
        default: return block.componentName
        }
    }

    /// Whether the Format menu can make `tag` of the block. An item can leave its list, but not when that
    /// list is in another one, and its list can become the other kind. The engine has the same rules
    /// (`BlockTyping.turnInto`).
    public func canTurn(_ blockId: BlockId, into tag: String) -> Bool {
        guard let current = textType(of: blockId), let block = model.blocks[blockId] else { return false }
        let tag = WYSIWYGTextType.result(ofChoosing: tag, current: current)
        if tag == current { return true }
        let outer = parent(of: blockId)
        if tag == "blockquote", outer?.componentName == "blockquote" { return false }
        switch block.componentName {
        case "li":
            guard let outer, current != "li" else { return false }
            if tag == "p" { return parent(of: outer.id)?.componentName != "li" }
            return ["ul", "ol"].contains(tag) && children(of: outer).allSatisfy { !$0.componentName.isEmpty }
        case "dt", "dd":
            guard let outer else { return false }
            return tag == "p" && group(of: blockId, in: children(of: outer)).allSatisfy { $0.kind == .text && $0.textLocked != true }
        case "pre":
            // A link or a format in code would be lost.
            return (block.richText ?? []).allSatisfy { [.text, .code].contains($0.kind) && ($0.children ?? []).isEmpty }
        default:
            return true
        }
    }

    /// The term or the description with the rest of its group: the terms, and the descriptions after them.
    private func group(of blockId: BlockId, in items: [BlockNode]) -> ArraySlice<BlockNode> {
        guard let index = items.firstIndex(where: { $0.id == blockId }) else { return [] }
        var first = index
        while first > 0, items[first].componentName == "dd" { first -= 1 }
        while first > 0, items[first].componentName == "dt", items[first - 1].componentName == "dt" { first -= 1 }
        var end = first
        while end < items.count, items[end].componentName == "dt" { end += 1 }
        while end < items.count, items[end].componentName == "dd" { end += 1 }
        return items[first..<end]
    }

    private func children(of block: BlockNode) -> [BlockNode] {
        block.slots.values.joined().compactMap { model.blocks[$0] }
    }

    /// Whether the list item can go in a list in the item before it, or out of the list that it is in
    /// (`BlockTyping.nest` and `unnest`, #2831).
    public func canIndent(_ blockId: BlockId, outward: Bool) -> Bool {
        guard let type = textType(of: blockId), ["ul", "ol"].contains(type), let list = parent(of: blockId) else { return false }
        return outward ? parent(of: list.id)?.componentName == "li" : list.slots.values.contains { $0.contains(blockId) && $0.first != blockId }
    }

    /// Increase and Decrease List Level: what Tab and Shift-Tab do in the page. Beeps when it can't.
    @discardableResult
    public func indentBlock(_ blockId: BlockId, outward: Bool) -> Task<Void, Never>? {
        guard let page else { return nil }
        focusCanvas()
        return Task {
            let reply = try? await page.call(
                "return window.__anglesiteWysiwygBlockTyping?.indent(direction, id) ?? false",
                arguments: ["direction": outward ? "out" : "in", "id": blockId], in: .page)
            if reply as? Bool != true { shell.beep() }
        }
    }

    /// Edit ▸ Select Parent: the part of the page around the selected one, which ends an edit in its text.
    /// The page does it, because it knows which blocks it shows. Beeps when there is none.
    public func selectParent() {
        guard let page else { return }
        focusCanvas()
        Task {
            let reply = try? await page.call(
                "return window.__anglesiteWysiwygKeyboardNav?.selectParent() ?? false",
                arguments: [:], in: .page)
            if reply as? Bool != true { shell.beep() }
        }
    }

    private func parent(of blockId: BlockId) -> BlockNode? {
        locate(blockId).flatMap { model.blocks[$0.parentId] }
    }

    /// Makes `tag` of the text, in the page, where the owner can go on typing in it. The change comes
    /// back as an op of the engine, so it is one ⌘Z step like any other. Beeps when the page can't.
    @discardableResult
    public func turnBlock(_ blockId: BlockId, into tag: String) -> Task<Void, Never>? {
        let current = textType(of: blockId)
        let tag = WYSIWYGTextType.result(ofChoosing: tag, current: current)
        guard let page, tag != current else { return nil }
        focusCanvas()
        return Task {
            let reply = try? await page.call(
                "return window.__anglesiteWysiwygBlockTyping?.turnInto(tag, id) ?? false",
                arguments: ["tag": tag, "id": blockId], in: .page)
            if reply as? Bool != true { shell.beep() }
        }
    }

    /// The blocks that `/` offers (#2831), as sent to the engine when it is mounted.
    @ObservationIgnored
    private lazy var slashMenuItems = blockPalette.map(\.item)

    /// Shows, updates or closes the native `/` list. Called by `PreviewView` for each message.
    public func updateSlashMenu(_ update: WYSIWYGSlashMenu.Update) {
        guard let page else { return shell.closeSlashMenu() }
        shell.updateSlashMenu(update, allItems: slashMenuItems, on: page)
    }

    /// The formats that all of the selected text has, for the check marks in the Format menu.
    public private(set) var selectionFormats: Set<WYSIWYGTextBar.Format> = []

    /// How far a rewrite of the selected text is, for Edit ▸ Rewrite. `nil` when no text is selected.
    public private(set) var rewriteStage: RewriteStage?

    public enum RewriteStage {
        case ready, writing, suggested
    }

    /// The items of Edit ▸ Rewrite. They do what the bar over the text does, which the keyboard can't reach.
    public func rewrite(_ action: WYSIWYGTextBar.Action) {
        shell.performInTextBar(action)
    }

    /// Shows, updates or closes the bar. Called by `PreviewView` for each message.
    public func updateTextBar(_ update: WYSIWYGTextBar.Update) {
        guard let page else { return shell.closeTextBar() }
        guard shell.updateTextBar(update, on: page) else { return }
        let formats = update.state?.formats ?? []
        if formats != selectionFormats { selectionFormats = formats }
        let stage = update.state.map { RewriteStage($0.phase) }
        if stage != rewriteStage { rewriteStage = stage }
    }

    /// How the selected text looks, for the check marks in Format ▸ Text. `nil` when the selected block
    /// can't have an alignment, such as a picture.
    public private(set) var textLayout: WYSIWYGTextLayout.State?
    @ObservationIgnored private var textLayoutRevision = -Double.infinity
    /// The last change of the selected text's layout or style (`WYSIWYGTextStyle.swift`).
    @ObservationIgnored public internal(set) var layoutChange: Task<Void, Never>?

    /// Takes one `text-layout` message. An older one that comes last is ignored.
    public func updateTextLayout(_ update: WYSIWYGTextLayout.Update) {
        guard update.revision > textLayoutRevision else { return }
        textLayoutRevision = update.revision
        if update.state != textLayout { textLayout = update.state }
    }

    /// For when the page goes away with the list or the bar open, because then it can't say that it
    /// closed.
    public func closeFloatingPanels() {
        shell.closeSlashMenu()
        shell.closeTextBar()
        selectionFormats = []
        textLayout = nil
        rewriteStage = nil
    }

    /// Format ▸ Add Link… (⌘K) — opens the address popover over the selected text, or beeps when
    /// there's no text selected in a block being edited (#2216).
    public func presentLinkEditor() {
        guard let page else { return }
        // The page opens it again when the address field closes.
        shell.closeTextBar()
        shell.askForLink(on: page)
    }

    /// Format ▸ Phrase ▸ Date or Time… and Ruby Annotation… (#2831): asks for the value over the selected
    /// text. Beeps where no text is selected.
    public func presentValueEditor(_ kind: WYSIWYGValueEdit.Kind) {
        guard let page else { return }
        shell.closeTextBar()
        shell.askForValue(kind, on: page)
    }

    /// Whether the Equation sheet is open.
    @ObservationIgnored
    private var isEditingEquation = false

    /// Insert ▸ Equation…, and a double click or Return on a formula. The sheet changes the formula that is
    /// selected, or adds one: at the caret, or as a new paragraph where no text is being edited.
    /// - Parameters:
    ///   - blockId: The formula, when it is a block of its own.
    ///   - place: Where a new one goes, for a drop from the block palette.
    ///   - logCenter: Gets the reason when the page refuses the formula.
    public func editEquation(
        _ blockId: BlockId? = nil, at place: BlockModel.Place? = nil, logCenter: LogCenter = .shared
    ) async {
        guard !isEditingEquation, let page, let ask = shell.equationSheet(on: page) else { return }
        isEditingEquation = true
        defer { isEditingEquation = false }
        closeFloatingPanels()
        let block = place == nil ? blockId ?? (isEditingText ? nil : selectedBlockId) : nil
        if let block, let old = model.blocks[block]?.math {
            guard let new = await ask(old, true) else { return }
            guard let op = model.replacingFormula(model.blocks[block] == nil ? selectedBlockId ?? block : block, with: new) else { return shell.beep() }
            return await reportInsert(of: "math", await submitAndSelectNew(op), logCenter: logCenter)
        }
        var context: WYSIWYGFormulaEdit.Context?
        if place == nil {
            let reply = try? await page.call(
                WYSIWYGFormulaEdit.beginScript, arguments: [:], in: .page)
            context = WYSIWYGFormulaEdit.Context(jsReply: reply)
        }
        let new = await ask(context?.source, context?.isAlone ?? true)
        page.focus()
        let paragraph = WYSIWYGSlashMenuItem.Block(kind: .text, componentName: "p", math: new)
        guard let context else {
            guard new != nil else { return }
            guard let place else { return await addBlock(paragraph, logCenter: logCenter) }
            return await reportInsert(of: "math", await insertBlock(paragraph, at: place), logCenter: logCenter)
        }
        guard let new else {
            return page.run(WYSIWYGLinkEdit.cancelScript)
        }
        let result = try? await page.call(
            WYSIWYGFormulaEdit.commitScript, arguments: ["source": new], in: .page)
        if result as? String == WYSIWYGLinkEdit.CommitResult.applied.rawValue { return }
        // The text changed under the sheet, such as after a reload. A new formula isn't lost.
        if context.source == nil { await addBlock(paragraph, logCenter: logCenter) } else { shell.beep() }
    }

    /// Whether the Drawing sheet is open.
    @ObservationIgnored
    private var isEditingDrawing = false

    /// The block for drawings, and `nil` for a site that doesn't have it.
    private var drawingBlock: WYSIWYGBlockPaletteEntry? { blockPalette.first { $0.componentName == SiteDrawing.componentName } }

    /// Insert ▸ Drawing…: asks for a new drawing and adds it to the page.
    ///
    /// - Parameters:
    ///   - place: Where it goes, for a drop from the block palette. `nil` is where each new block goes.
    ///   - logCenter: Gets the reason when the page refuses the drawing.
    public func addDrawing(at place: BlockModel.Place? = nil, logCenter: LogCenter = .shared) async {
        guard let siteDirectory = mediaSiteDirectory, let result = await askForDrawing(nil, isDecorative: false) else { return }
        guard let drawing = await save(result, siteDirectory: siteDirectory) else { return }
        var block = drawing.block(in: blockPalette)
        if result.isDecorative { block.props[drawingBlock == nil ? "alt" : "decorative"] = .string(drawingBlock == nil ? "" : "true") }
        if let place {
            await reportInsert(of: block.componentName, await insertBlock(block, at: place), logCenter: logCenter)
        } else {
            await addBlock(block, logCenter: logCenter)
        }
        await reconcileMedia()
        await commitMedia([drawing.assetPath])
    }

    /// Opens the drawing of the block `blockId` in the Drawing sheet: a double click, Return, or the button in
    /// the inspector. A block that has no drawing yet gets a new one.
    ///
    /// The changed drawing is a new file, and the block points to it, so that Undo on the page takes the change
    /// back, and another page that shows the old file stays as it is. A file that no page shows any more is
    /// taken out of the published site (``reconcileMedia()``).
    public func editDrawing(_ blockId: BlockId) async {
        guard let siteDirectory = mediaSiteDirectory, let page,
              let node = model.blocks[blockId], node.componentName == SiteDrawing.componentName else { return }
        func text(_ name: String) -> String { if case .string(let value)? = node.props[name] { value } else { "" } }
        let source = text("src")
        var drawing: SVGDrawing?
        if !source.isEmpty {
            guard let opened = SiteDrawing.open(source, siteDirectory: siteDirectory) else { return await shell.sayDrawingCannotOpen(on: page) }
            drawing = opened
            // The page's own description is the one that visitors hear.
            if !text("description").isEmpty { drawing?.description = text("description") }
        }
        let isDecorative = node.props["decorative"].map { $0 != .string("") && $0 != .bool(false) } ?? false
        guard let result = await askForDrawing(drawing, isDecorative: isDecorative),
              let saved = await save(result, siteDirectory: siteDirectory) else { return }
        // The page can be another one after a reload, and its blocks have other numbers then.
        guard model.blocks[blockId]?.props == node.props else {
            await reconcileMedia()
            return shell.beep()
        }
        let change = await show(saved, as: result, in: node)
        await reportInsert(of: node.componentName, change, logCenter: .shared)
        if case .applied = change { await commitMedia([saved.assetPath]) }
    }

    /// Points a Drawing block to another file, with its description, as one undo step.
    private func show(_ drawing: SiteDrawing, as result: DrawingEditor.Result, in node: BlockNode) async -> OpResult {
        if case .string(let old)? = node.props["src"] { trackMedia([old]) }
        let values: [(name: String, value: PropValue)] = [
            ("src", .string(drawing.assetPath)), ("description", result.description.isEmpty ? .null : .string(result.description)),
            ("decorative", result.isDecorative ? .string("true") : .null),
        ]
        let steps: [WYSIWYGReversal] = values.compactMap { name, value in
            let old = node.props[name].map(Self.writable) ?? .null
            return old == value ? nil : .op(.setProp(blockId: node.id, propName: name, value: value, previousValue: old))
        }
        let (change, inverse) = await applyAll(steps)
        if case .applied = change, let inverse {
            hasUncommittedOps = true
            undoCoordinator.registerApplied(steps: inverse, redo: .steps(steps), actionName: shell.words.changeDrawing)
        }
        await reconcileMedia()
        return change
    }

    private func askForDrawing(_ drawing: SVGDrawing?, isDecorative: Bool) async -> DrawingEditor.Result? {
        guard !isEditingDrawing, let page, let ask = shell.drawingSheet(on: page) else { return nil }
        isEditingDrawing = true
        defer { isEditingDrawing = false }
        closeFloatingPanels()
        let css = mediaSiteDirectory.flatMap {
            try? String(contentsOf: $0.appendingPathComponent(DesignApplyService.globalCSSRelativePath), encoding: .utf8)
        }
        let result = await ask(drawing, isDecorative, css.map(DrawingTheme.init(css:)) ?? .standard)
        page.focus()
        return result
    }

    /// Writes a drawing into the site. When that fails, the owner sees why.
    private func save(_ result: DrawingEditor.Result, siteDirectory: URL) async -> SiteDrawing? {
        do {
            guard let drawing = try SiteDrawing.add(Data(result.drawing.svg.utf8), siteDirectory: siteDirectory) else {
                reportDropFailure(shell.unsavedDrawing(nil))
                return nil
            }
            trackMedia([drawing.assetPath])
            return drawing
        } catch {
            reportDropFailure(shell.unsavedDrawing(error))
            return nil
        }
    }

    /// Format ▸ Remove Link — unwraps the link under the caret or selection (#2216).
    public func removeLink() {
        applyFormat("unlink")
    }

    /// Mounts the JS engine (`JS/wysiwyg-engine/src/host/mount.ts`) against this controller's
    /// current `model` — without this call, `window.__anglesiteWysiwygMount.mount(...)` is never
    /// invoked, so `window.__anglesiteWysiwygEngine`/`__anglesiteWysiwygRichTextEditor` are never
    /// set: the right-click context menu never fires, `applyFormat(_:href:)` above is a permanent
    /// no-op, and no `submit-op` message is ever posted from JS (#1225 final-review fix wave,
    /// Finding 1 — the whole bridge was dead code at runtime before this). Called from
    /// `PreviewModel.enterEditMode(path:undoManager:)` (if the web view is already live) and from
    /// `PreviewView`'s `onWebView`/`updateNSView` (once the web view (re)appears while edit mode is
    /// already on) — see those call sites' doc comments for why both orderings need a call site.
    /// Best-effort: if the page hasn't finished loading yet, the script will report an
    /// error (surfaced nowhere today) or `window.__anglesiteWysiwygMount` won't exist yet, and the
    /// call silently does nothing (JS's own `?.`); the realistic path (the user toggles the Site ▸
    /// Edit Page menu item against an already-`.ready` preview) always has a loaded page.
    public func mountEngine() {
        guard let page else { return }
        closeFloatingPanels()
        isEditingText = false // the page that was edited can't say so any more
        mountCount += 1
        // A new block has a temporary id until its op is answered.
        let selected = selectedBlockId.flatMap { model.blocks[$0]?.id }
        page.run(Self.mountScript(for: model, displayNames: blockDisplayNames, selectedBlockId: selected, strings: shell.words.engine, slashMenuItems: slashMenuItems))
        if let watchedStylesBlock { watchStyles(of: watchedStylesBlock) }
    }

    /// The styles of `watchedStylesBlock`, as the page has them now. `nil` until the page says.
    public private(set) var matchedStyles: MatchedStylesReport?
    /// The block whose styles the page reports, and reports again when they change.
    @ObservationIgnored private(set) var watchedStylesBlock: BlockId?

    /// Asks the page for the styles of a block, now and at each change.
    public func watchStyles(of blockId: BlockId) {
        if blockId != watchedStylesBlock { matchedStyles = nil }
        watchedStylesBlock = blockId
        page?.run("window.__anglesiteWysiwygMount?.watchStyles(\(Self.jsStringLiteral(blockId)))")
    }

    /// Ends `watchStyles(of:)`. Does nothing when another block has taken its place.
    public func stopWatchingStyles(of blockId: BlockId) {
        guard blockId == watchedStylesBlock else { return }
        watchedStylesBlock = nil
        matchedStyles = nil
        page?.run("window.__anglesiteWysiwygMount?.watchStyles(null)")
    }

    public func receive(_ report: MatchedStylesReport) {
        // A message about the block before this one can come late.
        if report.block == watchedStylesBlock { matchedStyles = report }
    }

    /// Shows a value on a block without writing it. `nil` takes it off again.
    public func previewStyle(_ property: String, _ value: String?, on blockId: BlockId) {
        let arguments = [blockId, property].map(Self.jsStringLiteral) + [value.map(Self.jsStringLiteral) ?? "null"]
        page?.run(
            "window.__anglesiteWysiwygMount?.previewStyle(\(arguments.joined(separator: ", ")))")
    }

    /// Where the values of a block come from now. `nil` with no page to ask.
    private func styleCascade(of blockId: BlockId) async -> StyleCascade? {
        guard let catalog = shell.cssProperties, let page,
              var body = (try? await page.call(
                "return window.__anglesiteWysiwygMount?.styleReport(id)", arguments: ["id": blockId], in: .page)) as? [String: Any] else { return nil }
        body["type"] = MatchedStylesReport.messageType
        return (try? MatchedStylesReport.decode(from: body).get()).map { StyleCascade(report: $0, catalog: catalog) }
    }

    /// Lets an op see that the page was loaded again while it was in flight.
    public private(set) var mountCount = 0

    /// The `unmount()` counterpart — disposes the mounted engine/rich-text-editor and clears their
    /// globals so a stale reference can't answer a hit-test or accept an op after the native side
    /// considers edit mode off. Called from `PreviewModel.exitEditMode()` and from `PreviewView`'s
    /// `updateNSView` when it observes the mounted controller change out from under an
    /// already-loaded page (Finding 6's teardown gap — see that method's doc comment).
    public func unmountEngine() {
        closeFloatingPanels()
        isEditingText = false // the page that was edited can't say so any more
        guard let page else { return }
        page.run(Self.unmountScript)
    }

    /// Builds the `mount(...)` script for `model`, `displayNames`, and the
    /// native-tracked `selectedBlockId` — factored out of `mountEngine()` so it's testable without a
    /// real web view. `displayNames` maps `componentName` -> the owner-facing name VoiceOver
    /// announces for that block (`AccessibilityAnnotator`'s `displayName(_:)` on the JS side falls
    /// back to the raw `componentName` for anything not in this map — see `blockPalette`'s own doc
    /// comment for why the map is still a small interim stand-in).
    ///
    /// `selectedBlockId` closes the gap that left `insertBlockAndSelect`'s `pushSelectionToEngine`
    /// call (#1697/#1698) silently lost on any page longer than the viewport: a real navigation
    /// (`PreviewView.Coordinator.webView(_:didFinish:)`'s doc comment — an HMR reload the astro dev
    /// server triggers after the op's file write, a route change, ⌘R) discards all page-injected JS
    /// state and re-mounts a *brand new* engine with a fresh, empty `SelectionState`, independently of
    /// whether native pushed a selection into the *previous* engine instance moments earlier. Without
    /// this, the newly-inserted block's DOM element usually doesn't even exist yet at the moment
    /// `pushSelectionToEngine` fires (the dev-server rebuild+reload race), and even on the rare beat
    /// it does, that selection is wiped the instant the reload's `mountEngine()` call replaces the
    /// engine. Passing the *current* `model` and `selectedBlockId` together here is what makes this
    /// reliable instead of racy: by the time a reload's `didFinish` calls `mountEngine()`, native's
    /// `model` already reflects the op (`sendAndApply` updates it synchronously on `.applied`, well
    /// before any dev-server reload lands), so the freshly-mounted engine's `initialModel` is
    /// guaranteed to contain `selectedBlockId` — `mount.ts`'s `mount()` can safely call
    /// `engine.selection.select(selectedBlockId)` immediately, and `wireScrollIntoView`
    /// (`host/mount.ts`) reacts to that exactly like any other selection change.
    ///
    /// Returns a no-op script if any part fails to encode (unreachable in practice — `model` and
    /// `displayNames` are plain `Codable`/`Encodable` values, and `selectedBlockId` is a plain
    /// `String?`).
    /// `strings` is the engine's translated text (`WYSIWYGEngineStrings.table`, #2408). Empty, it
    /// is left out of the call, and the engine shows its English defaults. `slashMenuItems` are the
    /// blocks that `/` offers (#2831); with none, `/` is only a character.
    public static func mountScript(for model: BlockModel, displayNames: [String: String], selectedBlockId: BlockId? = nil, strings: [String: String] = [:], slashMenuItems: [WYSIWYGSlashMenuItem] = []) -> String {
        guard let modelData = try? JSONEncoder().encode(model), let modelJSON = String(data: modelData, encoding: .utf8),
              let namesData = try? JSONEncoder().encode(displayNames), let namesJSON = String(data: namesData, encoding: .utf8),
              let stringsData = try? JSONEncoder().encode(strings), let stringsJSON = String(data: stringsData, encoding: .utf8),
              let itemsData = try? JSONEncoder().encode(slashMenuItems), let itemsJSON = String(data: itemsData, encoding: .utf8)
        else {
            return ""
        }
        let selectedJSON = selectedBlockId.map(jsStringLiteral) ?? "null"
        let stringsArgument = strings.isEmpty && slashMenuItems.isEmpty ? "" : ", \(stringsJSON)"
        let itemsArgument = slashMenuItems.isEmpty ? "" : ", \(itemsJSON)"
        return "window.__anglesiteWysiwygMount?.mount(\(modelJSON), \(namesJSON), \(selectedJSON)\(stringsArgument)\(itemsArgument))"
    }

    /// `componentName -> displayName` built from `blockPalette`, with which `AccessibilityAnnotator`
    /// (JS side) labels blocks for VoiceOver (#1589). Two blocks of a site's manifest can have the same
    /// component; the first name wins.
    private var blockDisplayNames: [String: String] {
        // The palette has the form block once for each form, by the form's name.
        Dictionary(blockPalette.map { ($0.componentName, $0.displayName) }, uniquingKeysWith: { first, _ in first })
            .merging([WYSIWYGBlockPalette.formComponent: shell.words.form]) { $1 }
    }

    /// The `unmount()` counterpart to `mountScript(for:displayNames:)` — no model to encode, so this is just the
    /// literal call string, kept as a `static let` for the same test-without-a-web-view reason.
    public static let unmountScript = "window.__anglesiteWysiwygMount?.unmount?.()"

    /// Re-runs all five quality gates against `model` and pushes the result to the engine. Called
    /// from `sendAndApply(_:)` on every model change (see its doc comment for why not from the
    /// applied-op listener list) and once from `PreviewModel.enterEditMode` against the seed model,
    /// so an owner opening a page that already has issues sees its chips without having to make an
    /// edit first. A `nil` `qualityGateContext` or `nil` `page` both no-op harmlessly — the next
    /// model change re-triggers this the same way.
    ///
    /// `QualityGateRunner.analyze` does real synchronous work per applied op — `ImageWeightGate`
    /// alone stats every image-like block on disk — so it runs inside a detached `Task` rather than
    /// directly on this `@MainActor` type. `model`/`qualityGateContext` are both plain `Sendable`
    /// value types, so capturing them into the detached closure is a safe snapshot, not a shared
    /// reference. Awaiting the detached task's `.value` (rather than firing-and-forgetting it) keeps
    /// `sendAndApply`'s existing "model changed, gates re-run" ordering intact for every caller
    /// (including tests asserting on `lastQualityGateResult` right after an awaited `submit(_:)`) —
    /// the await suspends this method without blocking the main thread while the analysis runs.
    public func runQualityGates(model: BlockModel) async {
        guard let qualityGateContext else { return }
        let result = await Task.detached(priority: .utility) {
            QualityGateRunner.analyze(model: model, context: qualityGateContext)
        }.value
        lastQualityGateResult = result
        pushQualityFindings(result.findings)
        for category in result.failedCategories {
            await LogCenter.shared.append(source: "quality-gates", level: .warn, text: "\(category.rawValue) checker failed for \(model.path)")
        }
    }

    /// Builds the `_handleQualityFindings` call for `findings` — factored out of
    /// `pushQualityFindings` the same way `mountScript(for:)` is factored out of `mountEngine()`, so
    /// it's testable without a real web view. Returns a no-op script on the unreachable case that
    /// `findings` fails to encode.
    public static func pushQualityFindingsScript(for findings: [Finding]) -> String {
        guard let data = try? JSONEncoder().encode(findings), let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return "window.__anglesiteWysiwygHost?._handleQualityFindings?.(\(json))"
    }

    private func pushQualityFindings(_ findings: [Finding]) {
        guard let page else { return }
        page.run(Self.pushQualityFindingsScript(for: findings))
    }

    /// Escapes a Swift string into a double-quoted JS string literal for a script's
    /// interpolation: what an owner types isn't safe to interpolate raw.
    public nonisolated static func jsStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

extension WYSIWYGCanvasController {
    /// Finds `id`'s structural position in `model` — its parent (`rootParentID` for a page-root
    /// block), containing slot, and index within that slot — by walking every block's `slots`
    /// dictionary. `nil` means `id` isn't reachable from `model.rootIds` or any block's slots at
    /// all (already deleted, or a stale selection). This is the lookup PR1's duplicate/delete
    /// deliberately deferred (see those methods' own doc comments) rather than root-only guard
    /// clauses re-derived ad hoc at each call site.
    public func locate(_ id: BlockId) -> (parentId: ParentRef, slot: String, index: Int)? {
        model.place(of: id).map { ($0.parentId, $0.slot, $0.index) }
    }
}

/// Lets `PreviewView` register `WYSIWYGScriptHandler` directly against the controller instead of
/// reaching into its private `transport` — the handler only ever needs the `WYSIWYGHostTransport`
/// surface, and routing submitted ops through `submit(_:)` keeps `model`/`fireOpApplied` in sync
/// with ops that arrive from JS, exactly like ops submitted natively (menu commands, Task 9's
/// undo coordinator).
extension WYSIWYGCanvasController: WYSIWYGHostTransport {
    /// Forwards `envelope` to the underlying transport **unchanged** — critically, `targetVersion`
    /// is the version the JS engine actually computed `envelope.op` against, not re-derived from
    /// this controller's current `model.version` (that used to happen implicitly by routing through
    /// `submit(_:)`, which silently re-targeted a stale JS-originated op instead of correctly
    /// rejecting it as a version-mismatch conflict — #1225 final-review fix wave, Finding 2). Mirrors
    /// `submit(_:)`'s own "apply, then notify" shape rather than calling `submit(_:)` itself, since
    /// `submit(_:)` builds its own envelope from `model.version`.
    public func sendOp(_ envelope: OpEnvelope) async -> OpResult {
        let (result, freshInverse) = await sendAndApply(envelope)
        if case .applied(let newModel) = result {
            fireOpApplied(envelope.op, Self.registeredReversal(for: envelope.op, freshInverse: freshInverse), newModel)
        }
        return result
    }

    /// No-op: nothing subscribes to the controller itself. Outside changes reach the page engine
    /// through `refreshFromSource()`, which pushes into JS directly. `async` to match
    /// `WYSIWYGHostTransport`'s protocol requirement.
    public func onModelUpdate(_ listener: @escaping @Sendable (BlockModel) -> Void) async -> @Sendable () -> Void {
        {}
    }
}

/// Lets the `rewriteBlock` chat tool (`RewriteBlockTool`, #1227 PR 2) reach the live canvas
/// through the `WYSIWYGBlockTextAccess` seam, without the tool (in `AnglesiteCore`, which can't
/// import `AnglesiteApp`) knowing anything about `WYSIWYGCanvasController` itself.
extension WYSIWYGCanvasController: WYSIWYGBlockTextAccess {
    /// Real rich text only — deliberately not routed through `WYSIWYGBlockClipboardWriter`, whose
    /// `plainText` falls back to the block's `componentName` (e.g. `"Hero"`) when `richText` is nil
    /// or empty (a component/image block). That fallback is fine for clipboard export, but here it
    /// would hand the chat tool a single word to "rewrite" and then submit an `editText` op with an
    /// empty `previousRuns` undo baseline against a block that was never text in the first place
    /// (#1227 PR 2 final review, Finding 1). Returning `nil` for a non-text block makes
    /// `RewriteBlockTool` reply `blockNotFound`, same as if the id didn't resolve at all.
    public func blockText(_ id: String) async -> String? {
        guard let block = model.blocks[id], let runs = block.richText, !runs.isEmpty else { return nil }
        // In preformatted text a newline in the source is a line the reader sees.
        return block.componentName == "pre" ? runs.map(\.text).joined() : RichTextRun.plainText(runs)
    }

    /// The block currently selected in the canvas, if any — lets `RewriteBlockTool` (#1227 PR 2)
    /// target "whatever's selected" when the chat model omits `blockId` (Finding 3).
    public func selectedBlockId() async -> String? { self.selectedBlockId }

    /// Replaces the block's rich text with a single plain-text run (see plan Global Constraints
    /// on formatting loss — a chat-driven whole-block rewrite has no selection-scoped DOM to
    /// mutate the way the canvas toolbar's `applyTextReplacement` does, so this always replaces
    /// the block's entire content). A text that lost a formula isn't submitted.
    public func submitRewrite(blockId: String, newText: String) async -> Bool {
        guard let node = model.blocks[blockId] else { return false }
        let previous = node.richText ?? []
        guard let runs = RichTextRun.plain(newText, keepingFormulasOf: previous) else { return false }
        let result = await submit(.editText(blockId: blockId, runs: runs, previousRuns: previous))
        if case .applied = result { return true }
        return false
    }

    public func element(_ id: String) async -> SelectedElement? { model.selectedElement(id) }

    public func canSetAttribute(blockId: String, name: String) async -> Bool {
        guard let markup = await openingMarkup(of: blockId) else { return false }
        return AstroMarkup.canSetAttribute(name, onTagOf: markup)
    }

    /// The source of the element `blockId`, or `nil` when it can't be read or the page changed meanwhile.
    private func openingMarkup(of blockId: BlockId) async -> String? {
        let version = model.version
        guard let nodeSourceClient,
              let source = try? await nodeSourceClient.fetchNodeSource(
                path: model.path, nodeId: blockId, baseVersion: version),
              model.version == version
        else { return nil }
        return source.markup
    }

    public func submitAttribute(blockId: String, name: String, value: String) async -> Bool {
        guard await canSetAttribute(blockId: blockId, name: name), let node = model.blocks[blockId] else { return false }
        let result = await submit(.setProp(
            blockId: blockId, propName: name, value: .string(value), previousValue: node.props[name] ?? .null))
        if case .applied = result { return true }
        return false
    }

    public func submitStyle(blockId: String, property: String, value: String) async -> Bool {
        await submitStyle(blockId: blockId, property: property, value: value, when: .always)
    }

    /// Whether the element can get a style that only it has. `nil` when the page's source can't be read
    /// now, as in the middle of another change.
    public func canStyle(blockId: String) async -> Bool? {
        guard model.selectedElement(blockId)?.isPlainElement == true else { return false }
        return await openingMarkup(of: blockId).map { AstroMarkup.canSetAttribute("class", onTagOf: $0) }
    }

    /// A rule for the element's own class, in the page's `<style>`. The element gets a class when it
    /// has none that is only its own: a rule for a shared class would change other elements too.
    ///
    /// Both edits go through `apply(_:)`, which registers no undo step. The caller takes a snapshot of
    /// the page's file, and that is the one ⌘Z step.
    public func submitStyle(blockId: String, property: String, value: String, when condition: StyleCondition) async -> Bool {
        guard await canStyle(blockId: blockId) == true, let node = model.blocks[blockId],
              let page = await stylesOfPage() else { return false }
        let cascade = await styleCascade(of: blockId)
        let previous = node.props["class"] ?? .null
        let own = model.ownStyleClass(of: blockId)
        let marker = own ?? BlockModel.newStyleClass()
        if own == nil {
            let classes: String
            switch previous {
            case .string(let current): classes = "\(current) \(marker)"
            case .null: classes = marker
            default: return false
            }
            guard case .applied = await apply(.op(.setProp(
                blockId: blockId, propName: "class", value: .string(classes), previousValue: previous))).result
            else { return false }
        }
        // No rule has a new class, so the rules from before it still say where the change goes.
        let style = PageElementStyle(marker: own, page: page, condition: condition)
        let target = style.target(for: property, marker: marker, cascade: cascade)
        let edit = if let index = target.ruleIndex {
            ComponentStyleEditBuilder.setStyleProperty(
                id: UUID().uuidString, path: model.path, baseVersion: model.version,
                ruleSpan: [page.styles[index].span.start, page.styles[index].span.end],
                property: page.styles[index].declarations.last { $0.property == property || isName($0.property, of: property) }?.property ?? property,
                value: value)
        } else {
            ComponentStyleEditBuilder.addStyleRule(
                id: UUID().uuidString, path: model.path, baseVersion: model.version, selector: target.selector, media: nil,
                atRules: target.atRules, declarations: [(property: property, value: value)])
        }
        if await applyStyleEdit(edit) { return true }
        if own == nil {
            // Don't leave a class that no rule uses.
            _ = await apply(.op(.setProp(
                blockId: blockId, propName: "class", value: previous,
                previousValue: model.blocks[blockId]?.props["class"] ?? .null)))
        }
        return false
    }

    /// Takes a property out of the element's own rules for `condition`. Registers no undo step, as above.
    public func removeStyle(blockId: String, property: String, when condition: StyleCondition) async -> Bool {
        guard let marker = model.ownStyleClass(of: blockId) else { return false }
        var hasRemoved = false
        // The element has up to two rules for one condition.
        for _ in 0..<2 {
            guard let page = await stylesOfPage(),
                  let (target, written) = PageElementStyle(marker: marker, page: page, condition: condition)
                    .target(setting: { $0 == property || isName($0, of: property) }),
                  let span = target.ruleIndex.map({ page.styles[$0].span }) else { break }
            guard await applyStyleEdit(ComponentStyleEditBuilder.removeStyleProperty(
                id: UUID().uuidString, path: model.path, baseVersion: model.version,
                ruleSpan: [span.start, span.end], property: written)) else { return false }
            hasRemoved = true
        }
        return hasRemoved
    }

    /// The rules in the page's `<style>`. `nil` when the page has changed since ``model``.
    public func stylesOfPage() async -> ComponentModel? {
        guard let page = try? await nodeSourceClient?.fetch(path: model.path), page.version == model.version else { return nil }
        return page
    }

    /// Whether `written` is another name of `property`: `word-wrap` for `overflow-wrap`.
    private func isName(_ written: String, of property: String) -> Bool {
        shell.cssProperties?[written]?.name == property
    }

    private func applyStyleEdit(_ edit: EditMessage) async -> Bool {
        // The transport sends a `.wire` payload to the site as it is, which is what this edit needs too.
        guard let component = edit.component,
              case .applied = await apply(.wire(WireInverse(op: edit.op, component: component))).result else { return false }
        hasUncommittedOps = true
        return true
    }
}

extension WYSIWYGCanvasController.RewriteStage {
    public init(_ phase: WYSIWYGTextBar.Phase) {
        self = switch phase {
        case .buttons, .failed: .ready
        case .rewriting: .writing
        case .preview: .suggested
        }
    }
}
