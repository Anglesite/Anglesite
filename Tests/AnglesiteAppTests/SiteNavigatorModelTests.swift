import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// Flattens the tree so tests can find a node by title regardless of nesting depth.
private func flatten(_ nodes: [URLTreeNode]) -> [URLTreeNode] {
    nodes.flatMap { [$0] + flatten($0.children ?? []) }
}

/// `.timeLimit`: see #1349 — the full `AnglesiteAppTests` target has hung indefinitely under
/// local machine contention (many concurrent `swift test` runs oversubscribing the cooperative
/// thread pool), with this suite one of the observed stall points. A wedged test now fails as an
/// unambiguous time-limit violation instead of hanging the whole run forever.
@Suite("SiteNavigatorModel", .timeLimit(.minutes(1)))
@MainActor
struct SiteNavigatorModelTests {
    @Test("canDelete and canDuplicate are true for a route (page/post) target")
    func canDeleteAndDuplicateRouteTarget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [SiteContentGraph.Page(
                id: "site-1:page:/about", siteID: "site-1", route: "/about",
                filePath: "src/pages/about.astro", title: "About", lastModified: Date())],
            posts: [], images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }

        let id = try #require(flatten(model.nodes).first { $0.title == "About" }?.id)

        #expect(model.canDelete(id) == true)
        #expect(model.canDuplicate(id) == true)
    }

    /// Components/styles no longer appear in the tree at all (#714 slice 1 — they move to the
    /// Website Settings surface in a later slice), so the non-content-row case this used to cover
    /// with a component file is now exercised via a directory row, the only remaining non-route
    /// (`.directory`) target once the pinned website row was also removed (#714 v2 slice 1).
    @Test("canDelete and canDuplicate are false for a directory row")
    func canDeleteAndDuplicateDirectoryRowIsFalse() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [SiteContentGraph.Post(
                id: "site-1:post:hello", siteID: "site-1", collection: "notes", slug: "hello",
                title: "Hello", draft: false, publishDate: Date(), tags: [],
                filePath: "src/content/notes/hello.md", lastModified: Date())],
            images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }

        let id = try #require(model.nodes.first { if case .directory = $0.kind { return true }; return false }?.id)

        #expect(model.canDelete(id) == false)
        #expect(model.canDuplicate(id) == false)
    }

    @Test("canDelete and canDuplicate are false for an unknown id")
    func canDeleteAndDuplicateUnknownIDIsFalse() {
        let model = SiteNavigatorModel(graph: SiteContentGraph())
        #expect(model.canDelete("nonexistent") == false)
        #expect(model.canDuplicate("nonexistent") == false)
    }

    /// #1714: the home row (`URLTreeNode.Kind.home`, `src/pages/index.astro`) is a page for
    /// Rename and Duplicate — both leave the site's front door in place — but never for Delete:
    /// removing `/` leaves the site with no home page, and `create_page` refuses to scaffold the
    /// root, so ⌘Z would be the only way back. Gating on the row's *kind* (not its `.route`
    /// target, which home shares with every other page) is what keeps the context menu, Edit ▸
    /// Duplicate, and Edit ▸ Delete reading the same answer for the same row.
    @Test("home row: renamable and duplicable, never deletable")
    func homeRowIsNotDeletable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [
                SiteContentGraph.Page(
                    id: "site-1:page:/", siteID: "site-1", route: "/",
                    filePath: "src/pages/index.astro", title: "Welcome", lastModified: Date()),
                SiteContentGraph.Page(
                    id: "site-1:page:/about", siteID: "site-1", route: "/about",
                    filePath: "src/pages/about.astro", title: "About", lastModified: Date()),
            ],
            posts: [], images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let home = try #require(model.nodes.first { $0.kind == .home })

        #expect(model.canRename(home.id) == true)
        #expect(model.canDuplicate(home.id) == true)
        #expect(model.canDelete(home.id) == false)

        model.selection = home.id
        #expect(model.deletableSelection() == nil)
        model.stop()
    }

    /// The other half of the #1714 kind-based rule: a collection entry (post) row is an ordinary
    /// page for every verb, same as a `src/pages/` page — the `.home` carve-out is home-only.
    @Test("post row: renamable, duplicable, and deletable")
    func postRowSupportsAllVerbs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [SiteContentGraph.Post(
                id: "site-1:post:hello", siteID: "site-1", collection: "notes", slug: "hello",
                title: "Hello", draft: false, publishDate: Date(), tags: [],
                filePath: "src/content/notes/hello.md", lastModified: Date())],
            images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let post = try #require(flatten(model.nodes).first { $0.title == "Hello" })

        #expect(model.canRename(post.id) == true)
        #expect(model.canDuplicate(post.id) == true)
        #expect(model.canDelete(post.id) == true)

        model.selection = post.id
        #expect(model.deletableSelection()?.id == post.id)
        model.stop()
    }

    /// Folder rows (#1714): no verb at all — not just Delete/Duplicate, Rename too.
    @Test("directory row: no rename, duplicate, or delete")
    func directoryRowSupportsNoVerbs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [SiteContentGraph.Post(
                id: "site-1:post:hello", siteID: "site-1", collection: "notes", slug: "hello",
                title: "Hello", draft: false, publishDate: Date(), tags: [],
                filePath: "src/content/notes/hello.md", lastModified: Date())],
            images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let dir = try #require(model.nodes.first { if case .directory = $0.kind { return true }; return false })

        #expect(model.canRename(dir.id) == false)
        #expect(model.canDuplicate(dir.id) == false)
        #expect(model.canDelete(dir.id) == false)
        model.stop()
    }

    /// #674: the bare Delete key on the navigator list should act on whatever
    /// `deletableSelection()` returns — nil disables it, non-nil is the item to delete.
    @Test("deletableSelection returns the selected content row")
    func deletableSelectionReturnsSelectedContentRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [SiteContentGraph.Page(
                id: "site-1:page:/about", siteID: "site-1", route: "/about",
                filePath: "src/pages/about.astro", title: "About", lastModified: Date())],
            posts: [], images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(flatten(model.nodes).first { $0.title == "About" }?.id)

        model.selection = id

        #expect(model.deletableSelection()?.id == id)
    }

    @Test("deletableSelection is nil with no selection")
    func deletableSelectionNilWithNoSelection() {
        let model = SiteNavigatorModel(graph: SiteContentGraph())
        #expect(model.deletableSelection() == nil)
    }

    @Test("deletableSelection is nil while inline-renaming the selection")
    func deletableSelectionNilWhileEditing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [SiteContentGraph.Page(
                id: "site-1:page:/about", siteID: "site-1", route: "/about",
                filePath: "src/pages/about.astro", title: "About", lastModified: Date())],
            posts: [], images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(flatten(model.nodes).first { $0.title == "About" }?.id)
        model.selection = id

        model.beginEditing(id)

        #expect(model.deletableSelection() == nil)
    }

    @Test("deletableSelection is nil for the non-deletable directory row")
    func deletableSelectionNilForDirectoryRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [SiteContentGraph.Post(
                id: "site-1:post:hello", siteID: "site-1", collection: "notes", slug: "hello",
                title: "Hello", draft: false, publishDate: Date(), tags: [],
                filePath: "src/content/notes/hello.md", lastModified: Date())],
            images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(model.nodes.first { if case .directory = $0.kind { return true }; return false }?.id)
        model.selection = id

        #expect(model.deletableSelection() == nil)
    }

    // MARK: renameableSelection (#1732)

    @Test("renameableSelection returns the selected page row")
    func renameableSelectionReturnsPageRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [SiteContentGraph.Page(
                id: "site-1:page:/about", siteID: "site-1", route: "/about",
                filePath: "src/pages/about.astro", title: "About", lastModified: Date())],
            posts: [], images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(flatten(model.nodes).first { $0.title == "About" }?.id)
        model.selection = id

        #expect(model.renameableSelection() == id)
    }

    @Test("renameableSelection is nil with no selection")
    func renameableSelectionNilWithoutSelection() {
        let model = SiteNavigatorModel(graph: SiteContentGraph())
        #expect(model.renameableSelection() == nil)
    }

    /// Return while already inline-renaming must reach the focused TextField (commit), not
    /// restart the rename — the same guard `deletableSelection()` applies for Delete.
    @Test("renameableSelection is nil while inline-renaming the selection")
    func renameableSelectionNilWhileEditing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [SiteContentGraph.Page(
                id: "site-1:page:/about", siteID: "site-1", route: "/about",
                filePath: "src/pages/about.astro", title: "About", lastModified: Date())],
            posts: [], images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(flatten(model.nodes).first { $0.title == "About" }?.id)
        model.selection = id

        model.beginEditing(id)

        #expect(model.renameableSelection() == nil)
    }

    @Test("renameableSelection is nil for the non-renameable directory row")
    func renameableSelectionNilForDirectoryRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [SiteContentGraph.Post(
                id: "site-1:post:hello", siteID: "site-1", collection: "notes", slug: "hello",
                title: "Hello", draft: false, publishDate: Date(), tags: [],
                filePath: "src/content/notes/hello.md", lastModified: Date())],
            images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(model.nodes.first { if case .directory = $0.kind { return true }; return false }?.id)
        model.selection = id

        #expect(model.renameableSelection() == nil)
    }

    @Test("fileURL(for:) resolves a route (page) target to its sourceDirectory-relative file")
    func fileURLResolvesRouteTarget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [SiteContentGraph.Page(
                id: "site-1:page:/about", siteID: "site-1", route: "/about",
                filePath: "src/pages/about.astro", title: "About", lastModified: Date())],
            posts: [], images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(flatten(model.nodes).first { $0.title == "About" }?.id)

        #expect(model.fileURL(for: id) == root.appendingPathComponent("src/pages/about.astro"))
    }

    @Test("fileURL(for:) resolves a route (post) target to its sourceDirectory-relative file")
    func fileURLResolvesPostRouteTarget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [SiteContentGraph.Post(
                id: "site-1:post:hello", siteID: "site-1", collection: "blog", slug: "hello",
                title: "Hello", draft: false, publishDate: Date(), tags: [],
                filePath: "src/content/blog/hello.md", lastModified: Date())],
            images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(flatten(model.nodes).first { $0.title == "Hello" }?.id)

        #expect(model.fileURL(for: id) == root.appendingPathComponent("src/content/blog/hello.md"))
    }

    @Test("fileURL(for:) is nil for a directory row")
    func fileURLNilForDirectoryRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [SiteContentGraph.Post(
                id: "site-1:post:hello", siteID: "site-1", collection: "notes", slug: "hello",
                title: "Hello", draft: false, publishDate: Date(), tags: [],
                filePath: "src/content/notes/hello.md", lastModified: Date())],
            images: []
        )
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }
        let id = try #require(model.nodes.first { if case .directory = $0.kind { return true }; return false }?.id)

        #expect(model.fileURL(for: id) == nil)
    }

    @Test("fileURL(for:) is nil for an unknown id")
    func fileURLNilForUnknownID() {
        let model = SiteNavigatorModel(graph: SiteContentGraph())
        #expect(model.fileURL(for: "nonexistent") == nil)
    }

    @Test("requestFocus bumps focusRequestToken, once per call, so SiteNavigatorView's onChange fires (#1748)")
    func requestFocusBumpsToken() {
        let model = SiteNavigatorModel(graph: SiteContentGraph())
        let initial = model.focusRequestToken
        model.requestFocus()
        #expect(model.focusRequestToken == initial + 1)
        model.requestFocus()
        #expect(model.focusRequestToken == initial + 2, "a second dismissal in a row must still register as a change")
    }
}

/// `saveRedirect` writes through `RedirectsStore` to `Source/redirects.json` (#530) — the
/// model-level append used by the "Add Redirect?" prompt `SiteWindow` shows after
/// `SiteContentActions.confirmDelete()` deletes a page. Deletion itself is #516's (tested above via
/// `canDelete`/`canDuplicate`, and in `SiteWindowModelTests`); this suite only covers the
/// redirect-save path this model still owns.
/// `.timeLimit`: see #1349 — matches `SiteNavigatorModelTests`' own trait above; this suite
/// polls the same `model.nodes.isEmpty` yield-loop and is an equally observed stall point.
@Suite("SiteNavigatorModel saveRedirect (#530)", .timeLimit(.minutes(1)))
@MainActor
struct SiteNavigatorModelRedirectsTests {
    private func tempSourceDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SiteNavigatorModelRedirectsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeModel(
        sourceDirectory: URL,
        gitCommit: @escaping NativeContentOperations.GitCommit = NativeContentOperations.processGitCommit
    ) -> SiteNavigatorModel {
        let graph = SiteContentGraph()
        let model = SiteNavigatorModel(graph: graph, gitCommit: gitCommit)
        model.start(
            site: CurrentSite(id: "site1", packageURL: sourceDirectory, sourceDirectory: sourceDirectory))
        return model
    }

    @Test("saveRedirect on success writes the entry to redirects.json")
    func saveRedirectSuccess() async throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = makeModel(sourceDirectory: dir)

        let saved = await model.saveRedirect(source: "/old", destination: "/new", code: .permanent)
        #expect(saved == true)

        let loaded = try RedirectsStore(sourceDirectory: dir).load()
        #expect(loaded == [RedirectsStore.RedirectEntry(source: "/old", destination: "/new", code: .permanent)])
    }

    @Test("saveRedirect on validation failure (self-cycle) returns false and sets redirectSaveError")
    func saveRedirectFailure() async throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = makeModel(sourceDirectory: dir)

        let saved = await model.saveRedirect(source: "/a", destination: "/a", code: .permanent)
        #expect(saved == false)
        #expect(model.redirectSaveError?.summary
            == "That destination would send visitors back to the page they started from. No redirect was added. Enter a different destination, then click Save.")
        #expect(model.redirectSaveError?.detail != nil)
    }

    @Test("saveRedirect with an unreadable redirects.json says so, and offers Skip rather than a retry (#2292)")
    func saveRedirectUnreadableFile() async throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "{ not json".write(to: dir.appendingPathComponent("redirects.json"), atomically: true, encoding: .utf8)
        let model = makeModel(sourceDirectory: dir)

        let saved = await model.saveRedirect(source: "/old", destination: "/new", code: .permanent)
        #expect(saved == false)
        #expect(model.redirectSaveError?.summary
            == "Anglesite couldn't read the redirects already saved for this site. No redirect was added. Click Skip.")
        #expect(model.redirectSaveError?.detail != nil)
    }

    @Test("saveRedirect reports an existing redirect for the address before a problem with the destination (#2292)")
    func saveRedirectDuplicateFirst() async throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try RedirectsStore(sourceDirectory: dir).save([.init(source: "/old", destination: "/elsewhere", code: .permanent)])
        let model = makeModel(sourceDirectory: dir)

        let saved = await model.saveRedirect(source: "/old", destination: "new page", code: .permanent)
        #expect(saved == false)
        #expect(model.redirectSaveError?.summary.hasPrefix("/old already has a redirect.") == true)
    }

    /// A saved redirect must land in git the same way the delete that prompted it did, rather than
    /// sitting as a silent uncommitted `redirects.json` change (#1861).
    @Test("saveRedirect on success commits redirects.json to git")
    func saveRedirectCommitsToGit() async throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let spy = SiteNavigatorRedirectCommitSpy()
        let model = makeModel(sourceDirectory: dir, gitCommit: { _, rel, msg in spy.record(rel, msg); return "deadbeef" })

        let saved = await model.saveRedirect(source: "/old", destination: "/new", code: .permanent)
        #expect(saved == true)
        #expect(spy.paths() == ["redirects.json"])
        #expect(spy.messages() == ["anglesite: add redirect /old → /new"])
    }

    /// A validation failure must never reach the git seam — nothing was written to disk to commit.
    @Test("saveRedirect on validation failure does not commit")
    func saveRedirectFailureSkipsCommit() async throws {
        let dir = try tempSourceDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let spy = SiteNavigatorRedirectCommitSpy()
        let model = makeModel(sourceDirectory: dir, gitCommit: { _, rel, msg in spy.record(rel, msg); return "deadbeef" })

        _ = await model.saveRedirect(source: "/a", destination: "/a", code: .permanent)
        #expect(spy.paths().isEmpty)
    }
}

/// Records the `(relPath, message)` pairs a model hands its injected `gitCommit`, matching the
/// spy-closure pattern `PageMetadataModelRobotsSettingsTests` uses for this seam.
final class SiteNavigatorRedirectCommitSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(String, String)] = []
    func record(_ rel: String, _ message: String) { lock.lock(); calls.append((rel, message)); lock.unlock() }
    func paths() -> [String] { lock.lock(); defer { lock.unlock() }; return calls.map(\.0) }
    func messages() -> [String] { lock.lock(); defer { lock.unlock() }; return calls.map(\.1) }
}

/// `.timeLimit`: see #1349 — matches `SiteNavigatorModelTests`' own trait above; this suite
/// polls the same `model.nodes.isEmpty` yield-loop and is an equally observed stall point.
@Suite("SiteNavigatorModel publish/unpublish gating (#798)", .timeLimit(.minutes(1)))
@MainActor
struct SiteNavigatorModelPublishGatingTests {
    @Test("canPublish/canUnpublish are mutually exclusive for a typed or blog post, false for one without `draft`")
    func publishGating() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try """
        const blog = defineCollection({ schema: z.object({ title: z.string(), draft: z.boolean().default(false) }).strict() });
        export const collections = { blog };
        """.write(to: root.appendingPathComponent("src/content.config.ts"), atomically: true, encoding: .utf8)
        let graph = SiteContentGraph()
        // No `generation:` — nil (the default) applies unconditionally, matching every other
        // test-caller of `load` in this codebase; a non-nil value is guarded against a
        // `beginScan` token this test never claims and would silently discard the load.
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [
                SiteContentGraph.Post(
                    id: "site-1:post:draft-note", siteID: "site-1", collection: "notes", slug: "draft-note",
                    title: "Draft note", draft: true, publishDate: nil, tags: [],
                    filePath: "src/content/notes/draft-note.md", lastModified: Date()),
                SiteContentGraph.Post(
                    id: "site-1:post:live-note", siteID: "site-1", collection: "notes", slug: "live-note",
                    title: "Live note", draft: false, publishDate: Date(), tags: [],
                    filePath: "src/content/notes/live-note.md", lastModified: Date()),
                SiteContentGraph.Post(
                    id: "site-1:post:blog-post", siteID: "site-1", collection: "blog", slug: "blog-post",
                    title: "Blog post", draft: true, publishDate: nil, tags: [],
                    filePath: "src/content/blog/blog-post.md", lastModified: Date()),
                SiteContentGraph.Post(
                    id: "site-1:post:live-blog-post", siteID: "site-1", collection: "blog", slug: "live-blog-post",
                    title: "Live blog post", draft: false, publishDate: Date(), tags: [],
                    filePath: "src/content/blog/live-blog-post.md", lastModified: Date()),
                SiteContentGraph.Post(
                    id: "site-1:post:event-post", siteID: "site-1", collection: "events", slug: "event-post",
                    title: "Event post", draft: false, publishDate: Date(), tags: [],
                    filePath: "src/content/events/event-post.md", lastModified: Date()),
                SiteContentGraph.Post(
                    id: "site-1:post:member-post", siteID: "site-1", collection: "members", slug: "member-post",
                    title: "Member post", draft: false, publishDate: Date(), tags: [],
                    filePath: "src/content/members/member-post.md", lastModified: Date()),
            ],
            images: []
        )

        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }

        #expect(model.canPublish("site-1:post:draft-note") == true)
        #expect(model.canUnpublish("site-1:post:draft-note") == false)
        #expect(model.canPublish("site-1:post:live-note") == false)
        #expect(model.canUnpublish("site-1:post:live-note") == true)
        // `blog` has no content type, so #798 left it out. But New Post makes a draft there, and the
        // app offered no way to take it live.
        #expect(model.canPublish("site-1:post:blog-post") == true)
        #expect(model.canUnpublish("site-1:post:blog-post") == false)
        #expect(model.canPublish("site-1:post:live-blog-post") == false)
        #expect(model.canUnpublish("site-1:post:live-blog-post") == true)
        #expect(model.canPublish("site-1:post:event-post") == false)
        #expect(model.canUnpublish("site-1:post:event-post") == true)
        // A member has a content type but no `draft` field, so both verbs must stay unavailable (the
        // regression this test guards: descriptor-presence alone used to gate `canUnpublish`, which
        // wrongly returned true here since `post.draft` can never be true without a `draft` field).
        #expect(model.canPublish("site-1:post:member-post") == false)
        #expect(model.canUnpublish("site-1:post:member-post") == false)
        model.stop()
    }

    @Test("an EmDash site offers no post-only verbs (#2050)")
    func emdashSiteHidesPostVerbs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-1",
            pages: [],
            posts: [
                SiteContentGraph.Post(
                    id: "site-1:post:draft-note", siteID: "site-1", collection: "notes", slug: "draft-note",
                    title: "Draft note", draft: true, publishDate: nil, tags: [],
                    filePath: "src/content/notes/draft-note.md", lastModified: Date()),
                SiteContentGraph.Post(
                    id: "site-1:post:live-note", siteID: "site-1", collection: "notes", slug: "live-note",
                    title: "Live note", draft: false, publishDate: Date(), tags: [],
                    filePath: "src/content/notes/live-note.md", lastModified: Date()),
            ],
            images: []
        )

        let model = SiteNavigatorModel(graph: graph)
        model.typedContentEnabled = false
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }

        #expect(model.canPublish("site-1:post:draft-note") == false)
        #expect(model.canUnpublish("site-1:post:live-note") == false)
        #expect(model.canRepurpose("site-1:post:draft-note") == false)
        #expect(model.canDuplicate("site-1:post:draft-note") == false)
        model.stop()
    }

    @Test("a site's own collection shows its entries, with Publish where its schema has `draft` (#2675)")
    func ownCollectionShowsEntries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let entries = root.appendingPathComponent("src/content/projects")
        try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        const projects = defineCollection({ schema: z.object({ title: z.string(), draft: z.boolean().default(false) }) });
        export const collections = { projects };
        """.write(to: root.appendingPathComponent("src/content.config.ts"), atomically: true, encoding: .utf8)
        try "---\ntitle: Noodle\ndraft: true\n---\n".write(
            to: entries.appendingPathComponent("noodle.md"), atomically: true, encoding: .utf8)
        let graph = SiteContentGraph()
        await graph.rescan(siteID: "site-1", projectRoot: root)

        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "site-1", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }

        #expect(model.nodes.map(\.title) == ["Projects"])
        let id = "site-1:post:projects/noodle"
        #expect(model.target(for: id) == .route("/projects/noodle/"))
        #expect(model.canRename(id) && model.canDuplicate(id) && model.canDelete(id))
        #expect(model.canPublish(id))
        // Recording where a post was shared writes a field this schema doesn't have.
        #expect(model.canRepurpose(id) == false)
        model.stop()
    }

    @Test("row(showing:) finds the row of the open page, and keeps the selected one when both fit")
    func rowShowingRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func page(_ route: String) -> SiteContentGraph.Page {
            SiteContentGraph.Page(
                id: "a:page:\(route)", siteID: "a", route: route, filePath: "src/pages\(route).astro", title: route, lastModified: Date())
        }
        func post(_ collection: String) -> SiteContentGraph.Post {
            SiteContentGraph.Post(
                id: "a:post:\(collection)", siteID: "a", collection: collection, slug: "leeks", title: collection, draft: false,
                publishDate: nil, tags: [], filePath: "src/content/\(collection)/leeks.md", lastModified: Date())
        }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "a", pages: [page("/"), page("/visit"), page("/notes")], posts: [post("notes"), post("item")], images: [])
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "a", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }

        #expect(model.row(showing: "/")?.id == "a:page:/")
        let visit = try #require(model.row(showing: "/visit/"))
        #expect(visit.id == "a:page:/visit")
        #expect(visit.route == "/visit", "the row's own route, so that a click on it asks for the same address")
        #expect(model.row(showing: "/item/leeks/")?.id == "a:post:item")
        #expect(model.row(showing: "/item")?.id == "dir:/item/")
        #expect(model.row(showing: "/tags/fish") == nil)

        // The folder and its index page have one address.
        #expect(model.row(showing: "/notes/")?.id == "a:page:/notes")
        model.selection = "dir:/notes/"
        #expect(model.row(showing: "/notes/")?.id == "dir:/notes/")
    }

    @Test("another open page opens the folders around its row, and a folder that the owner closes stays closed")
    func openPageOpensItsFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "a",
            pages: ["/", "/docs/guides/setup", "/docs/guides/publish", "/team/history"].map { route in
                SiteContentGraph.Page(
                    id: "a:page:\(route)", siteID: "a", route: route, filePath: "src/pages\(route).astro",
                    title: route, lastModified: Date())
            },
            posts: [], images: [])
        let model = SiteNavigatorModel(graph: graph)
        model.start(site: CurrentSite(id: "a", packageURL: root, sourceDirectory: root))
        while model.nodes.isEmpty { await Task.yield() }

        model.openPageDidChange(to: "a:page:/")
        #expect(model.expandedFolders.isEmpty)

        let before = model.revealToken
        model.openPageDidChange(to: "a:page:/docs/guides/setup")
        #expect(model.expandedFolders == ["dir:/docs/", "dir:/docs/guides/"])
        #expect(model.revealToken == before + 1)

        // The owner closes the folder, and the page loads again after an edit.
        model.expandedFolders.remove("dir:/docs/guides/")
        model.openPageDidChange(to: "a:page:/docs/guides/setup")
        #expect(model.expandedFolders == ["dir:/docs/"])
        #expect(model.revealToken == before + 1)

        // Another page in that folder opens it again, and leaves the others as they are.
        model.openPageDidChange(to: "a:page:/docs/guides/publish")
        #expect(model.expandedFolders == ["dir:/docs/", "dir:/docs/guides/"])
        model.openPageDidChange(to: "a:page:/team/history")
        #expect(model.expandedFolders == ["dir:/docs/", "dir:/docs/guides/", "dir:/team/"])

        // A page with no row, then the same page as before.
        model.expandedFolders = []
        model.openPageDidChange(to: nil)
        #expect(model.expandedFolders.isEmpty)
        model.openPageDidChange(to: "a:page:/team/history")
        #expect(model.expandedFolders == ["dir:/team/"])
    }
}
