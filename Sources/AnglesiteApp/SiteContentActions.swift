import Foundation
import Observation
import AnglesiteCore
import AnglesiteSiteModel

/// Editor/inspector state that was open on a file when a delete closed it, held so a ⌘Z restore of
/// that file reopens what the delete took away (#675) — "an undo that brings the file back but
/// leaves the user staring at Preview would be only half a restore" (PR #608 review). Keyed by
/// relative path in `SiteContentActions.closedSurfaces`.
struct ClosedFileSurfaces {
    var mode: MainPaneMode = .preview
    var editor: ActiveEditor?
    var inspector: InspectorContext?

    var isEmpty: Bool { editor == nil && inspector == nil }
}

/// What the owner does to the site's pages, posts and components: create, duplicate, delete, publish
/// and unpublish, with their sheets and dialogs, their one failure alert, and ⌘Z for the ones that
/// change which files exist.
///
/// `SiteWindowModel` owns one for as long as its window is open. The work on the files is
/// `ContentCreationWorkflow`'s; this type finds the file behind a Navigator row, asks the window to
/// close what is open on it, and puts that back when the file comes back. Rename is the Navigator's
/// own inline edit (`SiteNavigatorModel`), which registers its ⌘Z step here.
@MainActor
@Observable
final class SiteContentActions {
    /// The site the window shows now. Set by the window as soon as both exist, as are the four below.
    @ObservationIgnored var openSite: () -> SiteStore.Site? = { nil }
    /// The window's Navigator, for the selection and a row's title.
    @ObservationIgnored var navigator: () -> SiteNavigatorModel? = { nil }
    /// Shows a change to the site's files in the window: the Navigator and the preview.
    @ObservationIgnored var contentDidChange: @MainActor () async -> Void = {}
    /// Closes the editor and the inspector that are open on a file, and returns what it closed.
    @ObservationIgnored var closeFile: (URL) -> ClosedFileSurfaces = { _ in ClosedFileSurfaces() }
    /// Opens again what `closeFile` closed.
    @ObservationIgnored var reopenFile: (ClosedFileSurfaces) -> Void = { _ in }

    private let contentGraph: SiteContentGraph
    private let creation: ContentCreationWorkflow
    private let restrictedPosts: RestrictedPostPublisher

    // MARK: - Sheets and dialogs

    var newPagePresented = false
    var newCollectionPresented = false
    var newPostPresented = false
    /// What the New Collection sheet offers, read from the site when it opens (#2675).
    private(set) var newEntryTypes: [ContentTypeDescriptor] = []
    /// The type for the New Item sheet, or `nil` when the sheet to show is New Collection.
    private(set) var newItemType: ContentTypeDescriptor?
    var newComponentPresented = false
    /// The quick-capture sheet, New Link Post (#531). Open it with ``presentQuickCapture(url:)``.
    var quickCapturePresented = false
    /// The address that the quick-capture sheet starts with.
    private(set) var quickCaptureURL: String?
    /// Non-nil ⟺ the Delete confirmation dialog is showing for this navigator item (#516).
    /// Hosted in `SiteWindow` (mirrors `revertConfirmationPresented`'s alert-hosting pattern) —
    /// set from both the navigator's row context menu and the Edit ▸ Delete menu command.
    var deleteConfirmation: NavigatorItem?
    /// Non-nil ⟺ the "Add Redirect?" prompt is showing (#530), holding the route that was just
    /// deleted (a page's `route`, or a post's `postRoute(for:)`) — set by `confirmDelete()` only
    /// when the delete actually succeeded. Never break an inbound URL a user didn't choose to
    /// abandon (#584).
    var pendingRedirectOfferRoute: String?

    // MARK: - Failures

    /// Shows an alert for a content action that failed — mirrors `cleanup.deleteError`, but for
    /// pages and posts rather than Cleanup's dead-asset delete. Owner copy, with the operation's own
    /// reason (paths, thrown errors) under Show Details (#2292).
    var failure: OwnerFacingCopy.Failure?
    /// Which content action `failure` is about, so the alert's title can name it instead of a
    /// generic "Couldn't complete that action" (#2292). Set when each action starts.
    private(set) var failureKind: Kind = .other

    /// The content actions that report through `failure`.
    enum Kind: Equatable {
        case delete, duplicate, publish, unpublish, other
        /// Edit ▸ Undo or Redo of a content change: the same applier runs both directions.
        case undo

        /// The alert title: what couldn't be done, in the owner's terms.
        var failureTitle: String {
            switch self {
            case .delete: String(localized: "Couldn't Delete the Item")
            case .duplicate: String(localized: "Couldn't Duplicate the Item")
            case .publish: String(localized: "Couldn't Publish the Post")
            case .unpublish: String(localized: "Couldn't Unpublish the Post")
            case .undo: String(localized: "Couldn't Undo or Redo")
            case .other: String(localized: "Couldn't Change Your Site")
            }
        }
    }

    // MARK: - Undo

    /// Bridges structural content operations — New / Duplicate / Delete / Rename — into the
    /// window's `UndoManager` so ⌘Z and ⇧⌘Z reverse and replay them (#675). Sibling of the
    /// block canvas's `WYSIWYGUndoCoordinator`; both register into the same manager and
    /// interleave LIFO. `lazy` only because the applier captures `self`; it has no per-site
    /// construction to wait for, so the window can attach the manager to it on a cold open,
    /// before a site is resolved.
    @ObservationIgnored
    private(set) lazy var undoCoordinator = ContentUndoCoordinator { [weak self] mutation in
        guard let self else { return .failed }
        return await self.applyUndo(mutation)
    }

    /// Editor/inspector state closed by a delete, keyed by the deleted file's relative path, so a
    /// ⌘Z restore of that file can put it back (#675). Written by every path that closes surfaces
    /// for a delete (`confirmDelete()` and `applyUndo`'s delete branch) and removed the moment it's
    /// consumed — by the restore, by `confirmDelete()`'s own `.failed` rollback, or by a site
    /// change — so it can't grow unbounded or outlive the site it belongs to.
    @ObservationIgnored private var closedSurfaces: [String: ClosedFileSurfaces] = [:]

    init(
        contentGraph: SiteContentGraph,
        creation: ContentCreationWorkflow,
        restrictedPosts: RestrictedPostPublisher = RestrictedPostPublisher()
    ) {
        self.contentGraph = contentGraph
        self.creation = creation
        self.restrictedPosts = restrictedPosts
    }

    /// The window shows another site. Undo records are site-relative paths plus captured contents —
    /// replaying a different site into this window makes every pending one meaningless, and applying
    /// one would write into the new site (#675).
    func siteDidChange() {
        undoCoordinator.invalidateAll()
        closedSurfaces.removeAll()
    }

    /// Shows `message` in the same alert, for something the window couldn't do on the open page.
    func report(_ message: String) {
        failureKind = .other
        failure = ContentActionFailure.plain(message)
    }

    // MARK: - Create

    /// Opens the quick-capture sheet with `url` filled in — from the New menu, a dropped link, or
    /// Edit ▸ Paste.
    func presentQuickCapture(url: String?) {
        quickCaptureURL = url
        quickCapturePresented = true
    }

    /// `creation`'s successful create already rescans `SiteContentGraph` and publishes a
    /// change event, but the Navigator consumes that event on its own long-running observer `Task`
    /// (`SiteNavigatorModel.start()`) — decoupled from this call, so nothing guarantees it has
    /// drained and rebuilt `sections` before the New-content sheet reads `.created` and dismisses
    /// itself. Force-refreshing here closes that race, same as `createComponent` already did (#586).
    func createPage(
        title: String,
        route: String?,
        template: ContentScaffold.PageTemplate
    ) async -> ContentCreateResult {
        guard let site = openSite() else { return .siteNotFound }
        let result = await creation.createPage(
            siteID: site.id,
            title: title,
            route: route,
            template: template
        )
        if case .created(let filePath, _) = result {
            await contentDidChange()
            registerUndo(
                actionName: ContentUndoCoordinator.createActionName("Page"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// Opens the New Collection sheet with the types that this site's content config declares.
    func presentNewCollectionEntry() async {
        await presentNewEntry(typeID: nil)
    }

    /// Opens the New Item sheet or, on a site whose content config has no items, the New Collection
    /// sheet: a site from before items keeps its price list in a collection of its own, if anywhere.
    func presentNewItem() async {
        await presentNewEntry(typeID: "item")
    }

    private func presentNewEntry(typeID: String?) async {
        guard let sourceDirectory = openSite()?.sourceDirectory else { return }
        newEntryTypes = await Task.detached(priority: .userInitiated) {
            ContentTypeRegistry.newEntryTypes(siteDirectory: sourceDirectory)
        }.value
        newItemType = newEntryTypes.first { $0.id == typeID }
        newCollectionPresented = true
    }

    /// Opens the New Post sheet or, on a site with no blog, the New Collection sheet: a post has
    /// nowhere to go there, and the site's own collections are what the owner can add to (#2675).
    func presentNewPost() async {
        guard let sourceDirectory = openSite()?.sourceDirectory else { return }
        let hasBlog = await Task.detached(priority: .userInitiated) {
            PostCollectionResolver.resolve(siteDirectory: sourceDirectory) != .noBlogCollection
        }.value
        if hasBlog {
            newPostPresented = true
        } else {
            await presentNewCollectionEntry()
        }
    }

    /// See `createPage`'s force-refresh note (#586) — same race, same fix.
    func createCollectionEntry(
        title: String,
        slug: String?,
        descriptor: ContentTypeDescriptor,
        fieldValues: [String: String] = [:]
    ) async -> ContentCreateResult {
        guard let site = openSite() else { return .siteNotFound }
        let result = await creation.createTyped(
            siteID: site.id,
            typeID: descriptor.id,
            title: title,
            slug: slug,
            fieldValues: fieldValues
        )
        if case .created(let filePath, _) = result {
            await contentDidChange()
            registerUndo(
                actionName: ContentUndoCoordinator.createActionName(descriptor.displayName),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// See `createPage`'s force-refresh note (#586) — same race, same fix.
    func createLinkPost(
        title: String, urlString: String, commentary: String, imageURL: String?, draft: Bool
    ) async -> ContentCreateResult {
        guard let site = openSite() else { return .siteNotFound }
        let result = await creation.createTyped(
            siteID: site.id,
            typeID: "bookmark",
            title: title,
            slug: nil,
            fieldValues: LinkPostCreation.fieldValues(urlString: urlString, commentary: commentary, draft: draft)
        )
        if case .created(let filePath, _) = result {
            // Before the refresh and the undo snapshot, not after: the capture adds `image:` to
            // the file, and `createdContents(at:)` below is what Undo restores — reading it first
            // would register an "after" state that no longer matches disk (#1451).
            _ = await LinkPostImageCapture().capture(
                imageURL: imageURL, createResult: result, siteDirectory: site.sourceDirectory)
            await contentDidChange()
            registerUndo(
                actionName: ContentUndoCoordinator.createActionName("Link Post"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// See `createPage`'s force-refresh note (#586) — same race, same fix. `collection: nil` is
    /// deliberate: the native service resolves it to the site's declared blog collection
    /// (`PostCollectionResolver` — `blog` on the shipped template, not a hardcoded `posts`, #1716).
    func createPost(title: String) async -> ContentCreateResult {
        guard let site = openSite() else { return .siteNotFound }
        let result = await creation.createPost(siteID: site.id, title: title, collection: nil, slug: nil)
        if case .created(let filePath, _) = result {
            await contentDidChange()
            registerUndo(
                actionName: ContentUndoCoordinator.createActionName("Post"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// Whether this site can publish restricted (`visibility: contacts`) posts right now — a
    /// resolvable Micropub session must exist (#1566 design §5.1). Gates the New Post sheet's
    /// visibility picker.
    func canPublishRestrictedPosts() async -> Bool {
        guard let site = openSite() else { return false }
        return await restrictedPosts.isAvailable(siteID: site.id, sourceDirectory: site.sourceDirectory)
    }

    /// Creates a restricted post directly via Micropub — never touches `Source/`, so unlike
    /// `createPost(title:)` this never calls `contentDidChange()` or
    /// `registerUndo(...)`, both of which assume a `Source/`-relative file path.
    func createRestrictedPost(title: String, body: String) async -> ComposerCreateOutcome {
        guard let site = openSite() else { return .siteNotFound }
        return await restrictedPosts.createPost(
            title: title, body: body, siteID: site.id, sourceDirectory: site.sourceDirectory)
    }

    /// Components aren't tracked in `SiteContentGraph` at all, so there's no change-stream event to
    /// race with — this force-refresh is the *only* way the Navigator learns about a new component.
    /// Same reasoning as `deleteCleanupCandidate`'s force-refresh for non-graph-tracked files.
    func createComponent(name: String) async -> ContentCreateResult {
        guard let site = openSite() else { return .siteNotFound }
        let result = await creation.createComponent(siteID: site.id, name: name)
        if case .created(let filePath, _) = result {
            await contentDidChange()
            registerUndo(
                actionName: ContentUndoCoordinator.createActionName("Component"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// Duplicates the component at `relativePath` (design spec §6.3: "duplicate-and-modify" —
    /// surfaced on the Component Editor's own palette, since project components aren't tracked
    /// in `SiteContentGraph` or shown in the page-only Navigator). Same force-refresh reasoning
    /// as `createComponent`.
    func duplicateComponent(relativePath: String) async -> ContentCreateResult {
        guard let site = openSite() else { return .siteNotFound }
        let result = await creation.duplicateComponent(siteID: site.id, relativePath: relativePath)
        if case .created(let filePath, let identifier) = result {
            await contentDidChange()
            registerUndo(
                actionName: ContentUndoCoordinator.duplicateActionName(identifier),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    // MARK: - Translations

    /// Saves a change to which pages are translations of each other (#2947): one commit, and one ⌘Z.
    ///
    /// `layout` is the template's change to an older site's layout, without which its pages don't show
    /// the links. It is saved with the change that needs it but isn't undone with it, because a layout
    /// with the links in it shows nothing on a page that has no translation.
    /// - Returns: Why nothing was saved, or `nil` when it was.
    func saveTranslations(
        _ changes: [PageTranslationsEditor.Change], layout: PageTranslationsEditor.Change?, connects: Bool
    ) async -> OwnerFacingCopy.Failure? {
        guard let site = openSite() else { return ContentActionFailure.plain(Self.siteNotFoundMessage) }
        let source = site.sourceDirectory
        let all = changes + [layout].compactMap { $0 }
        guard !all.isEmpty else { return nil }
        // A setting that was just saved can still be on its way into the site's history (#2679).
        await SettingsCommitter.settled(in: source)
        do {
            try await Task.detached(priority: .userInitiated) { try PageTranslationsEditor.write(all, under: source) }.value
        } catch {
            return ContentActionFailure.failure(.translate, reason: OwnerPhrasing.technicalDetail(for: error), kind: .other)
        }
        await SettingsCommitter.run(
            all.map(\.relativePath), in: source,
            message: connects ? "anglesite: connect translations" : "anglesite: disconnect a translation")
        await contentDidChange()
        let actionName = ContentUndoCoordinator.translationActionName(connects: connects)
        undoCoordinator.register(group: changes.map {
            .init(relativePath: $0.relativePath, before: $0.before, after: $0.after, actionName: actionName)
        })
        return nil
    }

    // MARK: - Undo records

    /// Registers a completed structural content operation for Edit ▸ Undo / Redo (#675). One line
    /// per call site; everything about stack mechanics lives in `ContentUndoCoordinator`.
    /// `before`/`after` are the file's contents on either side of the operation, `nil` meaning the
    /// file did not exist. A `nil` contents read (unreadable encoding, permissions) simply means
    /// no undo record — never a blocked operation.
    private func registerUndo(
        actionName: String, relativePath: String, before: String?, after: String?
    ) {
        guard before != nil || after != nil else { return }
        // A create/duplicate: the file didn't exist a moment ago, so nothing can be owed to it.
        // Drops any snapshot an earlier, never-undone delete of this same path left behind.
        if before == nil { closedSurfaces[relativePath] = nil }
        undoCoordinator.register(ContentUndoCoordinator.Mutation(
            relativePath: relativePath, before: before, after: after, actionName: actionName))
    }

    /// Reads the contents a create/duplicate just wrote, so the operation's redo side is captured.
    /// Best-effort, per `registerUndo`.
    private func createdContents(at relativePath: String) -> String? {
        guard let site = openSite() else { return nil }
        return try? String(
            contentsOf: site.sourceDirectory.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// Closes any editor/inspector open on `url` and keeps what was closed under `relativePath`, so
    /// a later restore of that file can reopen it. Shared by `confirmDelete()` and `applyUndo`'s
    /// delete branch, which must both close surfaces *before* the delete call — a suspended editor
    /// flush across the git calls would otherwise resurrect the file.
    private func closeSurfaces(for url: URL, relativePath: String) {
        let closed = closeFile(url)
        // Assigned unconditionally, `nil` included: closing nothing has to *clear* any snapshot a
        // previous delete of this same path left behind unconsumed, or a later restore would
        // reopen an editor holding a long-dead buffer for a file that has since been recreated.
        closedSurfaces[relativePath] = closed.isEmpty ? nil : closed
    }

    /// Reopens whatever `closeSurfaces(for:relativePath:)` kept for `relativePath`, and forgets it.
    /// No-op when nothing was open.
    private func reopenSurfaces(for relativePath: String) {
        guard let closed = closedSurfaces.removeValue(forKey: relativePath) else { return }
        reopenFile(closed)
    }

    /// Shared by every content-action failure path below whose `creation` call resolves
    /// `.siteNotFound` (#987) — matches `NewContentSheets`' wording for the same case, so a user
    /// who hits this from a create flow and a content-action flow sees consistent text.
    private static var siteNotFoundMessage: String { String(localized: "This site is no longer available.") }

    /// Reports a Navigator row that outlived its `SiteContentGraph` entry (#987) — a page/post
    /// deleted outside the app, or a rescan racing the action. Falls back to a generic phrase
    /// when `navigator` itself no longer has the row either (e.g. no `loadAndStart()` ran, as in
    /// most of this file's own tests).
    private func reportUnresolvedRow(id: String) {
        failure = ContentActionFailure.plain(String(localized: "\(navigator()?.item(for: id)?.title ?? "This item") is no longer part of this site's content."))
    }

    /// The `ContentUndoCoordinator` applier: realize `mutation.before` at its path — write those
    /// exact bytes, or delete the file when `before` is nil. Both halves route through
    /// `creation`, so an undo commits and rescans the content graph exactly like the
    /// operation it reverses; the Navigator is force-refreshed for the same reason the create and
    /// delete paths do it (its observer task is decoupled from this call, #586).
    /// Internal rather than private only so `SiteContentActionsTests` can drive it directly.
    func applyUndo(
        _ mutation: ContentUndoCoordinator.Mutation
    ) async -> ContentUndoCoordinator.ApplyOutcome {
        failureKind = .undo
        guard let site = openSite() else { return .failed }
        let url = site.sourceDirectory.appendingPathComponent(mutation.relativePath)
        // The change being undone may still be on its way into the site's history (#2679), and the
        // undo is committed on top of it.
        await SettingsCommitter.settled(in: site.sourceDirectory)

        guard let contents = mutation.before else {
            closeSurfaces(for: url, relativePath: mutation.relativePath)
            switch await creation.deleteContent(
                siteID: site.id, relativePath: mutation.relativePath) {
            case .deleted:
                await contentDidChange()
                // Resolved against the *rebuilt* tree rather than by comparing paths up front:
                // whatever row backed this file is simply gone now, and a selection pointing at a
                // node that no longer exists leaves the sidebar highlighting nothing openable.
                if let selection = navigator()?.selection, navigator()?.item(for: selection) == nil {
                    navigator()?.selection = nil
                }
                return .applied
            case .failed(let reason, let kind):
                failure = ContentActionFailure.failure(.undo, reason: reason, kind: kind)
                // The delete never touched the file, so put back what closing it took away.
                reopenSurfaces(for: mutation.relativePath)
                return .failed
            case .siteNotFound:
                failure = ContentActionFailure.plain(Self.siteNotFoundMessage)
                reopenSurfaces(for: mutation.relativePath)
                return .failed
            }
        }

        switch await creation.restoreContent(
            siteID: site.id, relativePath: mutation.relativePath, contents: contents) {
        case .created:
            await contentDidChange()
            reopenSurfaces(for: mutation.relativePath)
            return .applied
        case .failed(let reason, let kind):
            failure = ContentActionFailure.failure(.undo, reason: reason, kind: kind)
            // `restoreContent` reports `.failed` both when the write itself failed and when only
            // its recommit did — reopen iff the file actually made it back to disk, matching the
            // check the retired one-shot undo affordance used.
            if FileManager.default.fileExists(atPath: url.path) {
                await contentDidChange()
                reopenSurfaces(for: mutation.relativePath)
            }
            return .failed
        case .siteNotFound:
            failure = ContentActionFailure.plain(Self.siteNotFoundMessage)
            return .failed
        }
    }

    // MARK: - Delete, duplicate, publish

    /// Resolves `deleteConfirmation` to its page/post record, deletes via
    /// `creation.deleteContent`, and clears the confirmation. Mirrors
    /// `deleteCleanupCandidate`'s ordering: editor/inspector state open on the file being deleted
    /// is discarded *before* the delete call (not after), so a suspended flush across the git
    /// subprocess calls can't resurrect the file. Unlike `deleteCleanupCandidate` (dead assets,
    /// rarely under active edit), pages/posts routinely are — so the discarded state is snapshotted
    /// and restored on `.failed`, rather than silently dropped, since a failed delete never
    /// actually touched the file (PR #585 review); on success it's kept keyed by path so a ⌘Z
    /// restore reopens it (#675).
    func confirmDelete() async {
        failureKind = .delete
        guard let item = deleteConfirmation else { return }
        deleteConfirmation = nil
        guard let site = openSite(), case .route = item.target else { return }

        let relPath: String
        // Captured before the delete call, not derived after: `.deleted(filePath:)` doesn't carry
        // a route. Both pages and posts are redirect-offer candidates (#584) — a post's route is
        // derived via `postAddress(for:)`, the same helper the navigator uses to give posts a
        // `.route` target in the first place.
        var deletedRoute: String?
        if let page = await contentGraph.page(id: item.id) {
            relPath = page.filePath
            deletedRoute = page.route
        } else if let post = await contentGraph.post(id: item.id) {
            relPath = post.filePath
            deletedRoute = postAddress(for: post)
        } else {
            // Reachable whenever the row outlived the graph entry behind it (a page deleted
            // outside the app, a rescan mid-dialog). Reported rather than returned silently:
            // an unexplained no-op here is exactly what #968 was raised about.
            failure = ContentActionFailure.plain(String(localized: "\(item.title) is no longer part of this site's content."))
            return
        }

        let deletedURL = site.sourceDirectory.appendingPathComponent(relPath)
        // Read before the delete call, not after: the file is gone from disk once the delete
        // succeeds. Best-effort — a read failure (unreadable encoding, permissions) just means no
        // ⌘Z record, not a blocked delete.
        let savedContents = try? String(contentsOf: deletedURL, encoding: .utf8)
        closeSurfaces(for: deletedURL, relativePath: relPath)

        let result = await creation.deleteContent(siteID: site.id, relativePath: relPath)
        switch result {
        case .deleted:
            if navigator()?.selection == item.id { navigator()?.selection = nil }
            // `deleteContent` only rescans `SiteContentGraph`; the Navigator's own consumption of
            // that change is a decoupled async observer task, so nothing guarantees it has rebuilt
            // `sections` yet — force it, same race/fix as the create paths (#586).
            await contentDidChange()
            registerUndo(
                actionName: ContentUndoCoordinator.deleteActionName(item.title),
                relativePath: relPath, before: savedContents, after: nil)
            if let deletedRoute {
                pendingRedirectOfferRoute = deletedRoute
            }
        case .failed(let reason, let kind):
            failure = ContentActionFailure.failure(.delete, reason: reason, kind: kind)
            // A failed delete never touched the file, so put back what closing it took away.
            reopenSurfaces(for: relPath)
        case .siteNotFound:
            failure = ContentActionFailure.plain(Self.siteNotFoundMessage)
            reopenSurfaces(for: relPath)
        }
    }

    /// Duplicates the page/post at `id`. Non-destructive, so no confirmation. On success, refreshes
    /// the Navigator (deterministic — doesn't rely on `SiteContentGraph`'s change-stream having
    /// already been drained by the time this returns) and selects the new item, whose id follows
    /// the documented `SiteContentGraph.Page`/`Post` format (`"{siteID}:page:{route}"` /
    /// `"{siteID}:post:{slug}"`) — `identifier` in `ContentCreateResult.created` is exactly the
    /// route (page) or slug (post, with its collection in front for one of the site's own) per
    /// that type's own doc comment.
    func duplicate(id: String) async {
        failureKind = .duplicate
        guard let site = openSite() else { return }

        let result: ContentCreateResult
        let isPost: Bool
        let sourceTitle: String
        if let page = await contentGraph.page(id: id) {
            isPost = false
            sourceTitle = page.title ?? page.route
            result = await creation.duplicatePage(
                siteID: site.id, relativePath: page.filePath, title: sourceTitle)
        } else if let post = await contentGraph.post(id: id) {
            isPost = true
            sourceTitle = post.title
            result = await creation.duplicatePost(
                siteID: site.id, relativePath: post.filePath, collection: post.collection, title: sourceTitle)
        } else {
            reportUnresolvedRow(id: id)
            return
        }

        switch result {
        case .created(let filePath, let identifier):
            await contentDidChange()
            navigator()?.selection = isPost ? "\(site.id):post:\(identifier)" : "\(site.id):page:\(identifier)"
            // Named for the *source* item, not the generated "About Copy" — "Undo Duplicate
            // “About”" is what the user recognizes as the action they just took.
            registerUndo(
                actionName: ContentUndoCoordinator.duplicateActionName(sourceTitle),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        case .failed(let reason, let kind):
            failure = ContentActionFailure.failure(.duplicate, reason: reason, kind: kind)
        case .siteNotFound:
            failure = ContentActionFailure.plain(Self.siteNotFoundMessage)
        }
    }

    /// Publishes the post at `id` (#798): sets `draft: false`, re-stamping `publishDate` only on
    /// a first publish. Non-destructive (Unpublish reverses it), so no confirmation — same
    /// no-confirmation precedent as `duplicate(id:)`.
    func publish(id: String) async {
        failureKind = .publish
        guard let site = openSite() else { return }
        guard let post = await contentGraph.post(id: id) else {
            reportUnresolvedRow(id: id)
            return
        }
        let result = await creation.publish(
            siteID: site.id, relativePath: post.filePath, collection: post.collection)
        switch result {
        case .created:
            await contentDidChange()
        case .failed(let reason, let kind):
            failure = ContentActionFailure.failure(.publish, reason: reason, kind: kind)
            // The file changed on disk even though history missed it: refresh so the list
            // matches the "saved" message (#2448 review).
            if kind == .savedButNotCommitted { await contentDidChange() }
        case .siteNotFound:
            failure = ContentActionFailure.plain(Self.siteNotFoundMessage)
        }
    }

    /// Unpublishes the post at `id` (#798): sets `draft: true`, leaving `publishDate` untouched.
    func unpublish(id: String) async {
        failureKind = .unpublish
        guard let site = openSite() else { return }
        guard let post = await contentGraph.post(id: id) else {
            reportUnresolvedRow(id: id)
            return
        }
        let result = await creation.unpublish(
            siteID: site.id, relativePath: post.filePath, collection: post.collection)
        switch result {
        case .created:
            await contentDidChange()
        case .failed(let reason, let kind):
            failure = ContentActionFailure.failure(.unpublish, reason: reason, kind: kind)
            // The file changed on disk even though history missed it: refresh so the list
            // matches the "saved" message (#2448 review).
            if kind == .savedButNotCommitted { await contentDidChange() }
        case .siteNotFound:
            failure = ContentActionFailure.plain(Self.siteNotFoundMessage)
        }
    }
}
