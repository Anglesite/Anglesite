import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// A preview that is ready as soon as it starts.
private actor ReadySiteRuntime: SiteRuntime {
    static let base = URL(string: "http://127.0.0.1:4321/")!

    let mcpClient = MCPClient(supervisor: ProcessSupervisor(), logCenter: LogCenter())
    private let (stream, continuation) = AsyncStream<SiteRuntimeState>.makeStream()

    func start(siteID: String, siteDirectory: URL) async {
        continuation.yield(.ready(siteID: siteID, url: Self.base, workersDevURL: nil))
    }
    func stop() async {}
    func observe() -> AsyncStream<SiteRuntimeState> { stream }
}

private struct ReadySiteRuntimeFactory: SiteRuntimeFactory {
    func makeRuntime(
        contentGraph: SiteContentGraph?,
        knowledgeIndex: SiteKnowledgeIndex?,
        semanticRanker: SemanticRanker?,
        conventionsEngine: ProjectConventionsEngine?
    ) -> any SiteRuntime { ReadySiteRuntime() }
}

/// The sidebar and the inspector follow the page that the preview shows, however the owner got there.
/// `.timeLimit`: see #1349.
@Suite("The sidebar follows the preview", .timeLimit(.minutes(1)))
@MainActor
struct SiteWindowModelFollowPreviewTests {
    private static let home = "site-a:page:/"
    private static let visit = "site-a:page:/visit"

    private func address(_ route: String) -> URL { URL(string: "http://127.0.0.1:4321" + route)! }

    /// A window whose preview shows the home page, with rows for `/` and `/visit`.
    private func withOpenSite(_ body: @MainActor (SiteWindowModel, SiteNavigatorModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("follow-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("Test.anglesite", isDirectory: true)
        let package = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "Test").0
        let graph = SiteContentGraph()
        await graph.load(
            siteID: "site-a",
            pages: ["/", "/visit"].map { route in
                SiteContentGraph.Page(
                    id: "site-a:page:\(route)", siteID: "site-a", route: route,
                    filePath: route == "/" ? "src/pages/index.astro" : "src/pages\(route).astro", title: route, lastModified: Date())
            },
            posts: [], images: [])
        let model = SiteWindowModel(
            contentGraph: graph, knowledgeIndex: SiteKnowledgeIndex(), semanticRanker: nil,
            conventionsEngine: ProjectConventionsEngine(), runtimeFactory: ReadySiteRuntimeFactory(),
            contentIndexerStore: ContentIndexerStore())
        let site = SiteStore.Site(
            id: "site-a", name: "Test", packageURL: packageURL,
            isValid: true, missingSentinels: [], lastSeen: Date(), bookmarkData: nil)
        model.site = site
        let navigator = SiteNavigatorModel(graph: graph)
        navigator.start(site: CurrentSite(id: "site-a", packageURL: packageURL, sourceDirectory: package.sourceURL))
        while navigator.nodes.isEmpty { await Task.yield() }
        model.navigator = navigator
        model.preview.open(site: CurrentSite(site))
        while model.preview.displayURL == nil { await Task.yield() }
        model.followPreview(to: address("/"))
        while model.inspectorContext?.route != "/" { await Task.yield() }
        try await body(model, navigator)
    }

    @Test("the home page is selected when the site opens")
    func selectsHome() async throws {
        try await withOpenSite { model, navigator in
            #expect(navigator.selection == Self.home)
            #expect(model.preview.activeRoute == nil)
        }
    }

    @Test("a link to a page selects its row and shows its details, and the preview stays there")
    func followsALink() async throws {
        try await withOpenSite { model, navigator in
            model.followPreview(to: address("/visit/#hours"))

            #expect(navigator.selection == Self.visit)
            #expect(navigator.openPageID == Self.visit)
            while model.inspectorContext?.route != "/visit" { await Task.yield() }
            #expect(model.preview.activeRoute == "/visit")
            #expect(!model.preview.isRequestedPageComing, "the page is there already")

            // Back in the preview's own history.
            model.followPreview(to: address("/"))
            #expect(navigator.selection == Self.home)
            while model.inspectorContext?.route != "/" { await Task.yield() }
            #expect(model.preview.activeRoute == nil)
        }
    }

    @Test("a page with no row leaves no row selected, and no other page in the inspector")
    func pageWithoutARow() async throws {
        try await withOpenSite { model, navigator in
            model.followPreview(to: address("/tags/fish"))
            #expect(navigator.selection == nil)
            #expect(model.preview.activeRoute == "/tags/fish")
            while model.inspectorContext != nil { await Task.yield() }

            model.followPreview(to: URL(string: "https://example.com/")!)
            #expect(navigator.selection == nil)
            #expect(model.preview.activeRoute == "/tags/fish")
        }
    }

    @Test("a page that finishes late doesn't take back the row that the owner clicked")
    func latePageIsIgnored() async throws {
        try await withOpenSite { model, navigator in
            navigator.selection = Self.visit
            let click = model.applyNavigatorSelection(Self.visit)
            // Before the click asked the preview for the page.
            model.followPreview(to: address("/"))
            #expect(navigator.selection == Self.visit)

            await click?.value
            #expect(model.preview.isRequestedPageComing)
            // After it asked, and before the page is there.
            model.followPreview(to: address("/"))
            #expect(navigator.selection == Self.visit)
            #expect(model.preview.activeRoute == "/visit")

            model.followPreview(to: address("/visit"))
            #expect(navigator.selection == Self.visit)
        }
    }

    @Test("an open editor keeps its row")
    func editorIsLeftAlone() async throws {
        try await withOpenSite { model, navigator in
            model.mainPaneMode = .graph
            model.followPreview(to: address("/visit"))
            #expect(navigator.selection == Self.home)
        }
    }

    @Test("a reload after an edit doesn't select a row that the owner deselected")
    func reloadKeepsNoSelection() async throws {
        try await withOpenSite { model, navigator in
            navigator.selection = nil
            model.followPreview(to: address("/"))
            #expect(navigator.selection == nil)
            #expect(model.inspectorContext?.route == "/", "the page's details stay")

            model.followPreview(to: address("/visit"))
            #expect(navigator.selection == Self.visit)
        }
    }
}
