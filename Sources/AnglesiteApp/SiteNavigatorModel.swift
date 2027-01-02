import Foundation
import Observation
import AnglesiteCore

/// Drives the Site Navigator sidebar for one window: the visitor-facing URL tree (#714). Reads
/// pages/posts from the shared `SiteContentGraph` and the feed-collection probe from
/// `SiteFileTree`, then builds the tree via `buildSiteURLTree`. Refreshes when the content graph
/// emits for this site. App glue only — all logic under test lives in AnglesiteCore.
@MainActor
@Observable
final class SiteNavigatorModel {
    private(set) var nodes: [URLTreeNode] = []
    /// Flattened id → node lookup, rebuilt with `nodes` (selection, targets, titles).
    private var nodesByID: [String: URLTreeNode] = [:]
    /// Route → node id for the rows actually on screen, rebuilt with `nodes`. Lets site search
    /// (#520) resolve a hit's computed route to a real sidebar row — and only to a row that
    /// exists, since `ContentRouteResolver`'s route is a convention-based guess.
    private(set) var routeIDs: [String: String] = [:]
    var selection: String?
    /// The folders that are open in the sidebar, by row id. The owner opens and closes them, and
    /// ``openPageDidChange(to:)`` opens those around the page that the preview goes to.
    var expandedFolders: Set<String> = []
    /// The row of the page that the preview shows, or `nil` when the sidebar has no such row.
    private(set) var openPageID: String?
    /// Changes each time the row of the open page must come into view (`SiteNavigatorView`).
    private(set) var revealToken = 0

    // Inline re-titling (Finder-style). `editingItemID` non-nil → that row shows a TextField.
    var editingItemID: String?
    var draftTitle: String = ""
    var renameError: String?
    /// Bumped by `SiteWindowModel`'s teardown paths (#1748) to ask `SiteNavigatorView` to claim
    /// real AppKit keyboard focus — e.g. right after a main-pane takeover (Site Graph, Cleanup, a
    /// file editor, …) is dismissed, when the takeover's own focused control (its Explorer
    /// outline, its text view, …) leaves the view tree with nothing else claiming focus behind it.
    /// SwiftUI then leaves focus nil: a subsequent click can still *select* a navigator row without
    /// making it first responder, so arrow keys/Return go nowhere until the user presses Tab. A
    /// counter rather than a `Bool` so two requests in a row (the pane can drill through a takeover
    /// straight into another one) both register as a change `SiteNavigatorView`'s `.onChange` sees,
    /// even though the desired end state — "focus the list" — is the same both times.
    private(set) var focusRequestToken = 0
    /// Error surface for `saveRedirect` (#530) — distinct from `renameError` since it's a
    /// different action, not a rename failure. Owner copy (#2292); the raw reason is in `detail`.
    var redirectSaveError: OwnerFacingCopy.Failure?

    private var sourceDirectory: URL?
    private var siteID: String?
    private var siteRoot: URL?
    private let renameService = NavigatorRenameService()
    /// Set by `SiteWindowModel` when it builds this model: hands a completed rename to the
    /// window's `ContentUndoCoordinator` so ⌘Z reverses it (#675). Rename is the one structural
    /// operation `SiteWindowModel` doesn't own, so it comes back out through this hook instead of
    /// this model holding a coordinator of its own. `nil` in tests/previews — rename still works,
    /// it just isn't undoable.
    var registerUndo: ((ContentUndoCoordinator.Mutation) -> Void)?
    /// `false` on an EmDash site (#2050, `SiteEditingSurfaces.typedContent`): its posts live in
    /// EmDash, so the post verbs (Duplicate, Repurpose, Publish, Move to Drafts) aren't offered on
    /// post rows; pages keep theirs. Set by
    /// `SiteWindowModel` when it builds this model.
    var typedContentEnabled = true
    /// Post ids seen in the last `refresh()`, so `canRepurpose` can distinguish post rows from
    /// page rows without an extra actor hop — both are `.route` targets and `isContentRow` alone
    /// can't tell them apart (Task 16, #465).
    private var postIDs: Set<String> = []
    /// Full post records from the last `refresh()`, so `canPublish`/`canUnpublish` (#798) can read
    /// a row's collection and current draft state without an extra actor hop.
    private var postsByID: [String: SiteContentGraph.Post] = [:]
    /// Synchronous id → source-file cache for `.route` (page/post) rows, rebuilt with `nodes` in
    /// `refresh()`. `.draggable(_:)`'s payload closure runs synchronously at drag-start and can't
    /// await the graph actor, so rename/delete's `graph.page(id:)`/`graph.post(id:)` pattern
    /// doesn't work here — this cache exists so `fileURL(for:)` can answer immediately (#676).
    private var routeFileURLs: [String: URL] = [:]
    /// The built-in content types and the collections the site brought itself (#2675), read again
    /// on every `refresh()` because the owner can change the content config outside the app.
    private var contentTypeRegistry = ContentTypeRegistry()

    private let graph: SiteContentGraph
    private var observeTask: Task<Void, Never>?
    /// Commits `redirects.json` after `saveRedirect` writes it (#1861) — the same
    /// stage-and-commit seam `PageMetadataModel`/`TypedEntryEditorModel` use, injectable so tests
    /// observe (or fail) the commit without a real repo.
    private let gitCommit: NativeContentOperations.GitCommit

    init(graph: SiteContentGraph, gitCommit: @escaping NativeContentOperations.GitCommit = NativeContentOperations.processGitCommit) {
        self.graph = graph
        self.gitCommit = gitCommit
    }

    func start(site: CurrentSite) {
        let siteID = site.id
        let siteRoot = site.packageURL
        self.sourceDirectory = site.sourceDirectory
        self.siteID = siteID
        self.siteRoot = siteRoot
        // Cancel any prior observer (window reuse: SwiftUI can replay a different site into the
        // same window) BEFORE starting the new one, so a stale refresh can't overwrite the new
        // site's tree. The initial load runs as the new task's first step, so it is tracked
        // and cancellable too. `[weak self]` so the long-lived stream loop doesn't retain the model.
        observeTask?.cancel()
        observeTask = Task { [weak self, graph, siteID, siteRoot] in
            // Subscribe BEFORE the initial refresh so a mutation that lands between the snapshot and
            // the subscription isn't missed — the stream buffers it until the loop drains it.
            let stream = await graph.changeStream()
            await self?.refresh(siteID: siteID, siteRoot: siteRoot)
            for await changedSiteID in stream {
                if Task.isCancelled { break }
                if changedSiteID == siteID { await self?.refresh(siteID: siteID, siteRoot: siteRoot) }
            }
        }
    }

    func stop() {
        observeTask?.cancel()
        observeTask = nil
    }

    /// Forces an immediate re-scan using the already-stored `siteID`/`siteRoot` from the last
    /// `start(...)`, without touching the observe-task subscription. Used after a mutation this
    /// model has no other way to learn about — e.g. a Cleanup delete, which doesn't touch
    /// `SiteContentGraph` for component/layout candidates, so nothing would otherwise trigger a
    /// refresh and a deleted file would stay selectable/openable (and, if edited and saved,
    /// resurrect the file via a raw non-git write).
    func refreshNow() async {
        guard let siteID, let siteRoot else { return }
        await refresh(siteID: siteID, siteRoot: siteRoot)
    }

    func target(for id: String) -> NavigatorTarget? { nodesByID[id]?.target }

    /// The tree node for a row id — the `.directory` selection path reads its title/children to
    /// assemble the inspector's collection context (#714 slice 3).
    func node(for id: String) -> URLTreeNode? { nodesByID[id] }

    /// The `Source/`-relative file URL backing a draggable row, or nil when the row has no single
    /// backing file (directories, website settings) or isn't a `.route` row. `NavigatorTarget` also
    /// has a `.file(FileRef)` case, but no `URLTreeNode.Kind` currently produces it — components and
    /// styles moved out of this tree in #714 slice 1 — so this only handles `.route` today; add a
    /// `.file` branch returning `ref.url` if `.file` rows come back.
    func fileURL(for id: String) -> URL? {
        guard case .route = target(for: id) else { return nil }
        return routeFileURLs[id]
    }

    /// The row for the page that the preview shows, with the row's own route, or `nil` when the
    /// sidebar has no such page. The selected row comes first: a folder and its index page can have
    /// one address, and so can an entry and the page that lists it.
    func row(showing route: String) -> (id: String, route: String)? {
        func matches(_ node: URLTreeNode) -> Bool { PreviewNavigation.isSamePage(node.route, route) }
        if let selection, let node = nodesByID[selection], matches(node) { return (node.id, node.route) }
        if let page = routeIDs.first(where: { PreviewNavigation.isSamePage($0.key, route) }) {
            return (page.value, page.key)
        }
        let folder = nodesByID.values.first { node in
            if case .directory = node.kind { matches(node) } else { false }
        }
        return folder.map { ($0.id, $0.route) }
    }

    /// The preview shows the page of the row `id`. When that is another page than before, the folders
    /// around its row open, so that the owner sees it. A reload of the same page opens nothing: the
    /// owner can have closed the folder since. No folder ever closes here.
    ///
    /// - Returns: Whether it is another page.
    @discardableResult
    func openPageDidChange(to id: String?) -> Bool {
        guard id != openPageID else { return false }
        openPageID = id
        if let id, let folders = Self.folders(around: id, in: nodes) {
            expandedFolders.formUnion(folders)
            revealToken += 1
        }
        return true
    }

    /// The ids of the folders from the top down to the row `id`, or `nil` when there is no such row.
    private static func folders(around id: String, in nodes: [URLTreeNode]) -> [String]? {
        for node in nodes {
            if node.id == id { return [] }
            if let inside = folders(around: id, in: node.children ?? []) { return [node.id] + inside }
        }
        return nil
    }

    /// Bridge for callbacks that still traffic in `NavigatorItem` (delete/duplicate/repurpose
    /// plumbing in SiteWindow/SiteWindowModel predates the tree).
    func item(for id: String) -> NavigatorItem? {
        guard let node = nodesByID[id] else { return nil }
        return NavigatorItem(id: node.id, title: node.title, target: node.target)
    }

    /// Which verbs a row supports is decided by its `URLTreeNode.Kind`, never by its
    /// `NavigatorTarget` (#1714): the home row and every other page share a `.route` target, so
    /// target-based gating couldn't tell "a page" from "the page the site can't do without" and
    /// offered Delete on the home row. This is the single source of truth every surface reads —
    /// the row's context menu, Edit ▸ Duplicate (`SiteWindow.navigatorSelectionActions(for:)`),
    /// Edit ▸ Delete / the Delete key (`deletableSelection()`), and File ▸ Rename… — so they can't
    /// disagree about the same row.
    private func kind(for id: String) -> URLTreeNode.Kind? { nodesByID[id]?.kind }

    /// A page or collection entry — the rows content verbs apply to; directory rows are out of
    /// scope. The astro-without-title case is caught at commit, not pre-disabled (pre-checking
    /// would read every page file per refresh).
    private func isContentRow(_ id: String) -> Bool {
        switch kind(for: id) {
        case .home, .page: return true
        case .directory, nil: return false
        }
    }

    /// Rename edits the title inside the file (`NavigatorRenameService`), never its path or
    /// route, so the home page qualifies like any other page.
    func canRename(_ id: String) -> Bool { isContentRow(id) }

    /// Delete (#516) is the one verb the home row doesn't get (#1714): deleting `/` leaves the
    /// site with no front door, and `create_page` refuses to scaffold the root, so ⌘Z would be
    /// the only way back. Duplicate is non-destructive — the copy lands at an ordinary route
    /// (`/home-copy`) and the home page stays where it is — so it keeps Rename's gating.
    func canDelete(_ id: String) -> Bool { kind(for: id) == .page }
    /// A post row on an EmDash site isn't duplicated here: its posts belong in EmDash (#2050).
    func canDuplicate(_ id: String) -> Bool { isContentRow(id) && (typedContentEnabled || !postIDs.contains(id)) }

    /// Repurpose (#465, Task 16) is post-only — unlike Rename/Delete/Duplicate, which apply to
    /// pages too — so it checks `postIDs` rather than the page-or-post `isContentRow`. An entry of
    /// a collection the site brought itself doesn't get it: recording where it was shared adds a
    /// field that the site's own schema can refuse (#2675).
    func canRepurpose(_ id: String) -> Bool {
        guard typedContentEnabled, let post = postsByID[id] else { return false }
        return contentTypeRegistry.descriptor(forCollection: post.collection)?.declaration == nil
    }

    /// Publish/Unpublish (#798) apply to a post whose collection has a `draft` field: the typed
    /// post family, events, reviews and announcements, a collection the site brought itself, and
    /// `blog`, where a new post starts as a draft and needs a way out of it. Members and the
    /// blogroll have no `draft` and get neither, and so does a collection of an imported site that
    /// refuses the field. Asks the same question as `NativeContentOperations.publish`/
    /// `.unpublish`, so a gating bug here can't surface as a confusing failure toast instead of
    /// simply not offering the verb.
    private func hasDraftSwitch(_ post: SiteContentGraph.Post) -> Bool {
        contentTypeRegistry.draftSwitchDescriptor(forCollection: post.collection) != nil
    }

    func canPublish(_ id: String) -> Bool {
        guard typedContentEnabled, let post = postsByID[id], hasDraftSwitch(post) else { return false }
        return post.draft
    }

    func canUnpublish(_ id: String) -> Bool {
        guard typedContentEnabled, let post = postsByID[id], hasDraftSwitch(post) else { return false }
        return !post.draft
    }

    /// See `focusRequestToken`.
    func requestFocus() { focusRequestToken += 1 }

    /// The item the bare Delete key (`.onDeleteCommand`, #674) should act on right now, or nil
    /// when there's no selection, the selection isn't deletable, or inline-rename is in progress
    /// (Delete should edit the text field, not delete the row, while `editingItemID` is set).
    func deletableSelection() -> NavigatorItem? {
        guard editingItemID == nil, let id = selection, canDelete(id) else { return nil }
        return item(for: id)
    }

    /// The row Return-to-rename (`SiteNavigatorView`'s hidden Return key equivalent) should act
    /// on right now, or nil when there's no selection, the selection isn't renameable, or
    /// inline-rename is already in progress (Return must then reach the focused TextField to
    /// commit, not restart the rename) — the rename-side twin of `deletableSelection()`.
    /// Whether the navigator actually holds keyboard focus is the view's concern (#1732), not
    /// the model's: this answers "which row", the view answers "should Return reach us at all".
    func renameableSelection() -> String? {
        guard editingItemID == nil, let id = selection, canRename(id) else { return nil }
        return id
    }

    func beginEditing(_ id: String) {
        guard canRename(id) else { return }
        let current = nodesByID[id]?.title ?? ""
        draftTitle = current
        editingItemID = id
    }

    func cancelEditing() {
        draftTitle = ""
        editingItemID = nil
    }

    /// Resolve the editing row → page/post → file, run the rename service, then reflect the new
    /// title into the graph (which re-emits and rebuilds the sidebar). Always clears edit state.
    func commitEditing() async {
        guard let id = editingItemID, let sourceDirectory else { editingItemID = nil; draftTitle = ""; return }
        // Capture the title before any await: the focus-loss path also calls commitEditing and a
        // concurrent cancel/begin on the main actor could mutate `draftTitle` across a suspension.
        let title = draftTitle
        editingItemID = nil
        draftTitle = ""

        if let page = await graph.page(id: id) {
            let url = sourceDirectory.appendingPathComponent(page.filePath)
            let result = await renameService.rename(
                fileURL: url,
                fileExtension: (page.filePath as NSString).pathExtension,
                projectRoot: sourceDirectory,
                relativePath: page.filePath,
                newTitle: title)
            switch result {
            case .success(let outcome):
                registerRenameUndo(outcome, relativePath: page.filePath)
                await graph.upsertPage(SiteContentGraph.Page(
                    id: page.id, siteID: page.siteID, route: page.route,
                    filePath: page.filePath, title: outcome.title, lastModified: page.lastModified))
            case .failure(.emptyTitle):
                break  // no write happened; keep the old title silently
            case .failure(.noEditableLocation):
                renameError = String(localized: "This page has no editable title to rename.")
            case .failure(.io(let msg)):
                renameError = String(localized: "Couldn't rename: \(msg)")
            }
        } else if let post = await graph.post(id: id) {
            let url = sourceDirectory.appendingPathComponent(post.filePath)
            let result = await renameService.rename(
                fileURL: url,
                fileExtension: (post.filePath as NSString).pathExtension,
                projectRoot: sourceDirectory,
                relativePath: post.filePath,
                newTitle: title)
            switch result {
            case .success(let outcome):
                registerRenameUndo(outcome, relativePath: post.filePath)
                await graph.upsertPost(post.with(title: outcome.title))
            case .failure(.emptyTitle):
                break
            case .failure(.noEditableLocation):
                renameError = String(localized: "This post has no editable title to rename.")
            case .failure(.io(let msg)):
                renameError = String(localized: "Couldn't rename: \(msg)")
            }
        }
    }

    /// Hands a completed rename to `registerUndo` as a before/after content snapshot (#675). A
    /// rename that changed nothing (same title re-committed) registers no record, so ⌘Z doesn't
    /// collect no-op steps the user has to press through.
    private func registerRenameUndo(
        _ outcome: NavigatorRenameService.RenameOutcome, relativePath: String
    ) {
        guard outcome.previousContents != outcome.newContents else { return }
        registerUndo?(ContentUndoCoordinator.Mutation(
            relativePath: relativePath,
            before: outcome.previousContents,
            after: outcome.newContents,
            actionName: ContentUndoCoordinator.renameActionName()))
    }

    /// Rebuilds `nodes` for the given site. Takes `siteID`/`siteRoot` as parameters (the values
    /// captured by `observeTask`) rather than reading mutable state, so a refresh in flight from a
    /// prior `start()` can't populate the tree with data tagged to a newer site. Checks cancellation
    /// at each suspension point so a `stop()` mid-flight doesn't write stale content after teardown.
    private func refresh(siteID: String, siteRoot: URL) async {
        let pages = await graph.pages(for: siteID)
        if Task.isCancelled { return }
        let posts = await graph.posts(for: siteID)
        if Task.isCancelled { return }
        // Run the feed-collection probe off the main actor (it touches the filesystem). Detached
        // doesn't inherit cancellation and the probe isn't internally cancellable, so we guard the
        // write below rather than trying to interrupt it; `.userInitiated` keeps the interactive
        // sidebar population from being deprioritized behind background work.
        let sourceDirectory = self.sourceDirectory
        let (feeds, contentTypes) = await Task.detached(priority: .userInitiated) {
            (SiteFileTree.feedCollections(siteRoot: siteRoot),
             sourceDirectory.map { ContentTypeRegistry.site(siteDirectory: $0) } ?? ContentTypeRegistry())
        }.value
        if Task.isCancelled { return }
        contentTypeRegistry = contentTypes
        // Assigned together with `nodes` below so `canRepurpose`/`canPublish`/`canUnpublish` never
        // gate against a post set that's out of sync with what's actually shown in the sidebar.
        postIDs = Set(posts.map(\.id))
        postsByID = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
        if let sourceDirectory {
            var fileURLs: [String: URL] = [:]
            for page in pages { fileURLs[page.id] = sourceDirectory.appendingPathComponent(page.filePath) }
            for post in posts { fileURLs[post.id] = sourceDirectory.appendingPathComponent(post.filePath) }
            routeFileURLs = fileURLs
        } else {
            routeFileURLs = [:]
        }
        let tree = buildSiteURLTree(
            pages: pages, posts: posts, feedCollections: feeds, contentTypes: contentTypes)
        nodes = tree
        nodesByID = Self.index(tree)
        // An entry whose address isn't known only has the page that lists it, which has its own row.
        routeIDs = Self.indexRoutes(nodesByID.filter { postsByID[$0.key]?.hasKnownAddress != false })
    }

    private static func index(_ nodes: [URLTreeNode]) -> [String: URLTreeNode] {
        var map: [String: URLTreeNode] = [:]
        func walk(_ node: URLTreeNode) {
            map[node.id] = node
            node.children?.forEach(walk)
        }
        nodes.forEach(walk)
        return map
    }

    /// Only `.route` targets: a directory row previews its index page rather than the document a
    /// search hit names, which isn't where activating a content hit should land.
    private static func indexRoutes(_ nodesByID: [String: URLTreeNode]) -> [String: String] {
        var map: [String: String] = [:]
        for node in nodesByID.values {
            guard case .route(let route) = node.target else { continue }
            map[route] = node.id
        }
        return map
    }

    /// Appends a redirect for `source` → `destination` to `Source/redirects.json` (#530), then
    /// commits it (#1861) — matching every other content mutation's per-operation commit, so the
    /// redirect lands in history the same way the delete that prompted it did rather than sitting
    /// as a silent uncommitted change. Used by the "Add Redirect?" prompt `SiteWindow` shows after
    /// `SiteContentActions.confirmDelete()` successfully deletes a page or post (#584) — that method
    /// captures the deleted item's route before the delete call and, on success, offers this via a
    /// sheet hosted in `SiteWindow` (not here: delete itself is owned by
    /// `SiteWindowModel`/`NativeContentOperations` since #516, not this model). Returns whether the
    /// save succeeded; on failure sets `redirectSaveError`. The commit itself is best-effort — like
    /// `NativeContentOperations`'s own `_ = await gitCommit(...)` calls — since the write to disk
    /// already succeeded and a commit failure shouldn't be reported as the save having failed.
    @discardableResult
    func saveRedirect(source: String, destination: String, code: RedirectsStore.RedirectEntry.Code) async -> Bool {
        guard let sourceDirectory else { return false }
        redirectSaveError = nil
        let store = RedirectsStore(sourceDirectory: sourceDirectory)
        // A read failure (e.g. a `redirects.json` edited outside Anglesite that no longer
        // decodes) fails the same way on every retry, so it gets its own copy (#2424 review).
        var entries: [RedirectsStore.RedirectEntry]
        do {
            entries = try store.load()
        } catch {
            redirectSaveError = RedirectSaveFailure.readFailure(error)
            return false
        }
        // Checked before `validate`, which tests the destination rules first: an owner who typed a
        // bad destination for an address that already has a redirect would otherwise fix the
        // destination only to be told to click Skip.
        if entries.contains(where: { $0.source == source }) {
            redirectSaveError = RedirectSaveFailure.failure(
                RedirectsStore.ValidationError.duplicateSource(source), source: source, destination: destination)
            return false
        }
        do {
            entries.append(RedirectsStore.RedirectEntry(source: source, destination: destination, code: code))
            try store.save(entries)
            _ = await gitCommit(sourceDirectory, "redirects.json", "anglesite: add redirect \(source) → \(destination)")
            return true
        } catch {
            redirectSaveError = RedirectSaveFailure.failure(error, source: source, destination: destination)
            return false
        }
    }
}

/// Owner-facing copy for the "Add Redirect" sheet's save (#2292). Most validation failures are
/// about the destination the owner just typed, so the next step is to change it. A failure that
/// names a different redirect comes from one already saved for the site (e.g. an edit outside
/// Anglesite), which is fixed in Website Settings. Nothing is written when a save fails.
enum RedirectSaveFailure {
    private static var safe: String { String(localized: "No redirect was added.") }
    private static var fixExisting: String {
        String(localized: "Fix it in Website ▸ Website Settings… ▸ Redirects, then try again.")
    }

    /// The redirects already saved for the site couldn't be read: a retry fails the same way.
    static func readFailure(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't read the redirects already saved for this site."),
            safe: safe,
            next: String(localized: "Click Skip."),
            error: error)
    }

    static func failure(_ error: any Error, source: String, destination: String) -> OwnerFacingCopy.Failure {
        guard let validation = error as? RedirectsStore.ValidationError else {
            return OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the redirect."),
                safe: safe,
                next: String(localized: "Click Save to try again."),
                error: error)
        }
        let happened: String
        let next: String
        switch validation {
        case .destinationContainsWhitespace(let value) where value == destination:
            happened = String(localized: "A destination can't contain spaces.")
            next = String(localized: "Remove the spaces, then click Save.")
        case .destinationMustBeAbsolutePathOrURL(let value) where value == destination:
            happened = String(localized: "A destination must start with / for a page on your site, or with https:// for another site.")
            next = String(localized: "Change the destination, then click Save.")
        case .cycle(let a, let b) where [a, b].contains(source):
            happened = String(localized: "That destination would send visitors back to the page they started from.")
            next = String(localized: "Enter a different destination, then click Save.")
        case .duplicateSource(let value) where value == source:
            happened = String(localized: "\(source) already has a redirect.")
            next = String(localized: "Click Skip. To change that redirect, choose Website ▸ Website Settings… ▸ Redirects.")
        case .sourceMustStartWithSlash(let value) where value == source,
             .sourceContainsWhitespace(let value) where value == source:
            // The source is the deleted page's own address, which Anglesite filled in.
            happened = String(localized: "Anglesite can't add a redirect for this address.")
            next = String(localized: "Click Skip.")
        default:
            happened = String(localized: "One of the redirects already saved for this site isn't valid, so Anglesite can't add another.")
            next = fixExisting
        }
        return OwnerFacingCopy.failure(happened, safe: safe, next: next, error: error)
    }
}
