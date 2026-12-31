import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// What `SiteContentActions` does around a change to the site's files, with no window behind it: the
/// file behind a row, what is closed and opened again, what the owner is told, and what ⌘Z puts back.
///
/// The writes are simple stand-ins on a temporary folder. The real ones, which also commit, are
/// covered by `NativeContentOperationsTests`, and the ⌘Z stack by `ContentUndoCoordinatorTests`.
@Suite("What the owner does to pages, posts and components")
@MainActor
struct SiteContentActionsTests {
    /// The parts of a window that the actions reach, and a record of what they asked for.
    @MainActor
    private final class Window {
        let actions: SiteContentActions
        let site: SiteStore.Site
        var openFile: (url: URL, surfaces: ClosedFileSurfaces)?
        private(set) var refreshes = 0
        /// The files that the actions asked to close, in order.
        private(set) var closedFiles: [URL] = []

        init(site: SiteStore.Site, graph: SiteContentGraph, creation: ContentCreationWorkflow) {
            self.site = site
            actions = SiteContentActions(contentGraph: graph, creation: creation)
            actions.openSite = { [site] in site }
            actions.contentDidChange = { [weak self] in self?.refreshes += 1 }
            actions.closeFile = { [weak self] url in
                self?.closedFiles.append(url)
                guard let self, let open = self.openFile, open.url == url else { return ClosedFileSurfaces() }
                self.openFile = nil
                return open.surfaces
            }
            actions.reopenFile = { [weak self] closed in
                guard case .editor(let file) = closed.mode else { return }
                self?.openFile = (file.url, closed)
            }
        }

        /// Shows an editor on the file at `url`.
        func edit(_ url: URL) {
            let file = FileRef(url: url, group: .pages, name: url.lastPathComponent)
            openFile = (url, ClosedFileSurfaces(mode: .editor(file), editor: .text(FileEditorModel(file: file))))
        }
    }

    private struct StubOperations: ContentOperationsService {
        func createPage(siteID: String, name: String, route: String?, onProgress: ProgressHandler?) async -> ContentCreateResult { .siteNotFound }
        func createPost(siteID: String, title: String, collection: String?, slug: String?, onProgress: ProgressHandler?) async -> ContentCreateResult { .siteNotFound }
        func createTyped(siteID: String, typeID: String, title: String, onProgress: ProgressHandler?) async -> ContentCreateResult { .siteNotFound }
        func createTypedSingleton(siteID: String, typeID: String, title: String, onProgress: ProgressHandler?) async -> ContentCreateResult { .siteNotFound }
    }

    private let about = "src/pages/about.astro"
    private let aboutPage = SiteContentGraph.Page(
        id: "site-a:page:/about", siteID: "site-a", route: "/about",
        filePath: "src/pages/about.astro", title: "About", lastModified: Date())
    private let hello = SiteContentGraph.Post(
        id: "site-a:post:hello-world", siteID: "site-a", collection: "blog", slug: "hello-world",
        title: "Hello World", draft: true, publishDate: nil, tags: [],
        filePath: "src/content/blog/hello-world.md", lastModified: Date())
    private var aboutRow: NavigatorItem { NavigatorItem(id: aboutPage.id, title: "About", target: .route("/about")) }
    private let aboutDeleted = ContentUndoCoordinator.Mutation(
        relativePath: "src/pages/about.astro", before: "<h1>About</h1>", after: nil, actionName: "Delete")
    private let aboutCreated = ContentUndoCoordinator.Mutation(
        relativePath: "src/pages/about.astro", before: nil, after: "<h1>About</h1>", actionName: "New Page")

    private func site(at packageURL: URL) -> SiteStore.Site {
        SiteStore.Site(
            id: "site-a", name: "Test", packageURL: packageURL,
            isValid: true, missingSentinels: [], lastSeen: Date(), bookmarkData: nil)
    }

    /// A window on a site with an About page on disk and the About page and Hello World post in its
    /// graph. A `write` of `.failed` or `.siteNotFound` leaves the files alone.
    private func withWindow(
        write: ContentCreateResult? = nil, _ body: (Window, _ aboutURL: URL) async throws -> Void
    ) async throws {
        let packageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("site-content-actions-\(UUID().uuidString).anglesite")
        defer { try? FileManager.default.removeItem(at: packageURL) }
        // A real package: publishing a post asks its marker whether this kind of site has posts.
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "Test")
        let site = site(at: packageURL)
        let source = site.sourceDirectory
        let aboutURL = source.appendingPathComponent(about)
        try FileManager.default.createDirectory(
            at: aboutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<h1>About</h1>".utf8).write(to: aboutURL)
        let graph = SiteContentGraph()
        await graph.upsertPage(aboutPage)
        await graph.upsertPost(hello)

        let creation = ContentCreationWorkflow(
            operations: StubOperations(), contentGraph: nil, siteDirectory: { _ in source },
            contentDeleter: { _, path in
                switch write {
                case .failed(let reason, let kind)?: return .failed(reason: reason, kind: kind)
                case .siteNotFound?: return .siteNotFound
                default:
                    try? FileManager.default.removeItem(at: source.appendingPathComponent(path))
                    return .deleted(filePath: path)
                }
            },
            contentRestorer: { _, path, contents in
                if let write { return write }
                try? Data(contents.utf8).write(to: source.appendingPathComponent(path))
                return .created(filePath: path, identifier: path)
            },
            pageDuplicator: { _, _, _ in write ?? .created(filePath: "src/pages/about-copy.astro", identifier: "/about-copy") },
            postPublisher: { _, path, _ in write ?? .created(filePath: path, identifier: "hello-world") },
            postUnpublisher: { _, path, _ in write ?? .created(filePath: path, identifier: "hello-world") })
        try await body(Window(site: site, graph: graph, creation: creation), aboutURL)
    }

    // MARK: - No open site

    @Test("nothing happens, and nothing is reported, before the window has a site")
    func withoutSite() async {
        let actions = SiteContentActions(
            contentGraph: SiteContentGraph(),
            creation: ContentCreationWorkflow(operations: StubOperations(), contentGraph: nil, siteDirectory: { _ in nil }))
        actions.deleteConfirmation = aboutRow

        #expect(await actions.createPost(title: "Hello") == .siteNotFound)
        #expect(await actions.createComponent(name: "Widget") == .siteNotFound)
        #expect(await actions.duplicateComponent(relativePath: "src/components/Card.astro") == .siteNotFound)
        #expect(await actions.createRestrictedPost(title: "Hello", body: "") == .siteNotFound)
        #expect(await !actions.canPublishRestrictedPosts())
        await actions.duplicate(id: aboutPage.id)
        await actions.publish(id: hello.id)
        await actions.confirmDelete()

        #expect(actions.deleteConfirmation == nil)
        #expect(actions.failure == nil)
        // `.failed` (not a silent `.applied`) is what makes the coordinator re-arm the record, so
        // a ⌘Z fired at a window whose site went away stays retryable instead of being consumed.
        #expect(await actions.applyUndo(aboutDeleted) == .failed)
        #expect(actions.failure == nil)
    }

    // MARK: - Delete and undo

    @Test("a delete removes the file, closes its editor, and offers a redirect; ⌘Z brings both back")
    func deleteAndUndo() async throws {
        try await withWindow { window, aboutURL in
            window.edit(aboutURL)
            window.actions.deleteConfirmation = aboutRow

            await window.actions.confirmDelete()

            #expect(!FileManager.default.fileExists(atPath: aboutURL.path))
            #expect(window.closedFiles == [aboutURL])
            #expect(window.openFile == nil)
            #expect(window.refreshes == 1)
            #expect(window.actions.pendingRedirectOfferRoute == "/about")
            #expect(window.actions.failure == nil)

            #expect(await window.actions.applyUndo(aboutDeleted) == .applied)

            let restored = try String(contentsOf: aboutURL, encoding: .utf8)
            #expect(restored == "<h1>About</h1>")
            #expect(window.openFile?.url == aboutURL)
            #expect(window.refreshes == 2)
        }
    }

    @Test("⌘Z of a new page deletes the file and closes its editor")
    func undoOfCreate() async throws {
        try await withWindow { window, aboutURL in
            window.edit(aboutURL)

            #expect(await window.actions.applyUndo(aboutCreated) == .applied)

            #expect(!FileManager.default.fileExists(atPath: aboutURL.path))
            #expect(window.openFile == nil)
            #expect(window.refreshes == 1)
        }
    }

    @Test("a delete that fails opens the editor again, says why, and offers no redirect")
    func failedDelete() async throws {
        try await withWindow(write: .failed(reason: "git said no")) { window, aboutURL in
            window.edit(aboutURL)
            window.actions.deleteConfirmation = aboutRow

            await window.actions.confirmDelete()

            // The editor was closed *before* the delete call, so that a suspended flush couldn't
            // bring the file back. Leaving it closed for a delete that didn't happen would lose the
            // owner's unsaved edits without a word.
            #expect(window.closedFiles == [aboutURL])
            #expect(window.openFile?.url == aboutURL)
            #expect(window.refreshes == 0)
            #expect(window.actions.pendingRedirectOfferRoute == nil)
            #expect(window.actions.failureKind == .delete)
            #expect(window.actions.failure?.detail?.contains("git said no") == true)
        }
    }

    @Test("the redirect after deleting a post starts at the post's address")
    func deletePostOffersItsAddress() async throws {
        try await withWindow { window, _ in
            window.actions.deleteConfirmation = NavigatorItem(
                id: hello.id, title: "Hello World", target: .route(postRoute(for: hello)))

            await window.actions.confirmDelete()

            #expect(window.actions.pendingRedirectOfferRoute == postAddress(for: hello))
            #expect(window.actions.pendingRedirectOfferRoute != nil)
        }
    }

    @Test("another site in the window forgets the editors that a delete closed")
    func siteDidChange() async throws {
        try await withWindow { window, aboutURL in
            window.edit(aboutURL)
            window.actions.deleteConfirmation = aboutRow
            await window.actions.confirmDelete()

            window.actions.siteDidChange()

            #expect(await window.actions.applyUndo(aboutDeleted) == .applied)
            #expect(window.openFile == nil)
        }
    }

    // MARK: - Translations

    @Test("a translation is written with the layout that shows it, and is one step for ⌘Z")
    func savesTranslations() async throws {
        try await withWindow { window, _ in
            let undoManager = UndoManager()
            undoManager.groupsByEvent = false
            window.actions.undoCoordinator.undoManager = undoManager
            let source = window.site.sourceDirectory
            let text = { (path: String) in try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8) }

            let failure = await window.actions.saveTranslations(
                [.init(relativePath: about, before: "<h1>About</h1>", after: "<h1>New</h1>"),
                 .init(relativePath: PageTranslations.relativePath, before: nil, after: "{}")],
                layout: .init(relativePath: PageTranslationsEditor.layoutPath, before: "", after: "links"), connects: true)

            #expect(failure == nil && window.refreshes == 1)
            #expect(text(about) == "<h1>New</h1>" && text(PageTranslations.relativePath) == "{}")
            #expect(text(PageTranslationsEditor.layoutPath) == "links")
            #expect(undoManager.undoActionName == "Add Translation")
        }
    }

    @Test("a translation that can't be written changes nothing and says so")
    func translationNotWritten() async throws {
        try await withWindow { window, aboutURL in
            // The page is a file, so it can't hold another one.
            let failure = await window.actions.saveTranslations(
                [.init(relativePath: about, before: "<h1>About</h1>", after: "<h1>New</h1>"),
                 .init(relativePath: about + "/x.json", before: nil, after: "{}")],
                layout: nil, connects: true)

            #expect(failure?.summary.contains("Your pages are unchanged.") == true)
            let page = try String(contentsOf: aboutURL, encoding: .utf8)
            #expect(page == "<h1>About</h1>")
            #expect(window.refreshes == 0)
        }
    }

    // MARK: - Failures the owner sees

    // A row that outlived its graph entry, and a site that left the list of sites while its window
    // was open, are both reachable, and a click that does nothing explains neither (#987).

    @Test("a row whose page or post is gone is reported")
    func rowWithNoContent() async throws {
        try await withWindow { window, _ in
            let gone = "This item is no longer part of this site's content."

            await window.actions.duplicate(id: "site-a:page:/ghost")
            #expect(window.actions.failure?.summary == gone)
            #expect(window.actions.failureKind == .duplicate)

            window.actions.failure = nil
            await window.actions.publish(id: "site-a:post:ghost")
            #expect(window.actions.failure?.summary == gone)
            #expect(window.actions.failureKind == .publish)

            window.actions.failure = nil
            await window.actions.unpublish(id: "site-a:post:ghost")
            #expect(window.actions.failure?.summary == gone)
            #expect(window.actions.failureKind == .unpublish)

            window.actions.deleteConfirmation = NavigatorItem(
                id: "site-a:page:/ghost", title: "Ghost", target: .route("/ghost"))
            await window.actions.confirmDelete()
            #expect(window.actions.failure?.summary == "Ghost is no longer part of this site's content.")
            #expect(window.actions.failureKind == .delete)
            #expect(window.refreshes == 0)
        }
    }

    @Test("a site that is gone from the list of sites is reported by every action")
    func siteIsGone() async throws {
        try await withWindow(write: .siteNotFound) { window, aboutURL in
            let gone = "This site is no longer available."

            await window.actions.duplicate(id: aboutPage.id)
            #expect(window.actions.failure?.summary == gone)

            window.actions.failure = nil
            await window.actions.publish(id: hello.id)
            #expect(window.actions.failure?.summary == gone)

            window.actions.failure = nil
            await window.actions.unpublish(id: hello.id)
            #expect(window.actions.failure?.summary == gone)

            window.actions.failure = nil
            window.edit(aboutURL)
            window.actions.deleteConfirmation = aboutRow
            await window.actions.confirmDelete()
            #expect(window.actions.failure?.summary == gone)
            #expect(window.actions.pendingRedirectOfferRoute == nil)
            #expect(window.openFile?.url == aboutURL)

            window.actions.failure = nil
            #expect(await window.actions.applyUndo(aboutCreated) == .failed)
            #expect(window.actions.failure?.summary == gone)
            #expect(window.openFile?.url == aboutURL)

            window.actions.failure = nil
            #expect(await window.actions.applyUndo(aboutDeleted) == .failed)
            #expect(window.actions.failure?.summary == gone)
            #expect(window.actions.failureKind == .undo)
        }
    }

    @Test("a post that was saved but not committed is reported, and the window still shows it")
    func savedButNotCommitted() async throws {
        try await withWindow(write: .failed(reason: "no commit", kind: .savedButNotCommitted)) { window, _ in
            await window.actions.publish(id: hello.id)
            #expect(window.actions.failure != nil)
            #expect(window.refreshes == 1)

            await window.actions.unpublish(id: hello.id)
            #expect(window.refreshes == 2)

            await window.actions.duplicate(id: aboutPage.id)
            #expect(window.refreshes == 2)
        }
    }

    @Test("a message from the window doesn't keep the title of the last action that failed")
    func report() async throws {
        try await withWindow { window, _ in
            await window.actions.duplicate(id: "site-a:page:/ghost")

            window.actions.report("The page has no such place.")

            #expect(window.actions.failure?.summary == "The page has no such place.")
            #expect(window.actions.failureKind == .other)
        }
    }

    // MARK: - Sheets

    @Test("New Post offers the site's own collections when the site has no blog (#2675)")
    func newPostWithoutBlogOffersCollections() async throws {
        try await withWindow { window, _ in
            let config = window.site.sourceDirectory.appendingPathComponent("src/content.config.ts")
            try "export const collections = { projects: defineCollection({}) };"
                .write(to: config, atomically: true, encoding: .utf8)

            await window.actions.presentNewPost()
            #expect(window.actions.newCollectionPresented)
            #expect(!window.actions.newPostPresented)
            #expect(window.actions.newEntryTypes.map(\.id) == ["projects"])

            window.actions.newCollectionPresented = false
            try "export const collections = { blog: defineCollection({}), projects: defineCollection({}) };"
                .write(to: config, atomically: true, encoding: .utf8)
            await window.actions.presentNewPost()
            #expect(window.actions.newPostPresented)
            #expect(!window.actions.newCollectionPresented)
        }
    }

    @Test("New Item offers an item, and the site's own collections when the site has no items")
    func newItem() async throws {
        try await withWindow { window, _ in
            let config = window.site.sourceDirectory.appendingPathComponent("src/content.config.ts")
            let template = "export const collections = { items: defineCollection({}), notes: defineCollection({}) };"
            try template.write(to: config, atomically: true, encoding: .utf8)
            await window.actions.presentNewItem()
            #expect(window.actions.newCollectionPresented)
            #expect(window.actions.newItemType?.id == "item")

            await window.actions.presentNewCollectionEntry()
            #expect(window.actions.newItemType == nil)

            try "export const collections = { projects: defineCollection({}) };"
                .write(to: config, atomically: true, encoding: .utf8)
            await window.actions.presentNewItem()
            #expect(window.actions.newItemType == nil)
            #expect(window.actions.newEntryTypes.map(\.id) == ["projects"])
        }
    }

    @Test("New Link Post starts with the link it was opened with, and without the last one")
    func quickCapture() {
        let actions = SiteContentActions(
            contentGraph: SiteContentGraph(),
            creation: ContentCreationWorkflow(operations: StubOperations(), contentGraph: nil, siteDirectory: { _ in nil }))

        actions.presentQuickCapture(url: "https://example.com/")
        #expect(actions.quickCapturePresented)
        #expect(actions.quickCaptureURL == "https://example.com/")

        actions.quickCapturePresented = false
        actions.presentQuickCapture(url: nil)
        #expect(actions.quickCapturePresented)
        #expect(actions.quickCaptureURL == nil)
    }
}
