import Foundation
import Testing
import WebKit
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore

/// A preview that is ready as soon as it starts.
private actor ReadySiteRuntime: SiteRuntime {
    static let base = URL(string: "http://127.0.0.1:4321/")!

    let mcpClient: MCPClient
    init(mcpClient: MCPClient) { self.mcpClient = mcpClient }
    private let (stream, continuation) = AsyncStream<SiteRuntimeState>.makeStream()

    func start(siteID: String, siteDirectory: URL) async {
        continuation.yield(.ready(siteID: siteID, url: Self.base, workersDevURL: nil))
    }
    func stop() async {}
    func observe() -> AsyncStream<SiteRuntimeState> { stream }
}

private struct ReadySiteRuntimeFactory: SiteRuntimeFactory {
    let mcpClient: MCPClient
    func makeRuntime(
        contentGraph: SiteContentGraph?,
        knowledgeIndex: SiteKnowledgeIndex?,
        semanticRanker: SemanticRanker?,
        conventionsEngine: ProjectConventionsEngine?
    ) -> any SiteRuntime { ReadySiteRuntime(mcpClient: mcpClient) }
}

/// A web view that says which page it shows, without a load.
private final class ShownWebView: WKWebView {
    var shown: URL?
    override var url: URL? { shown }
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
    private func withOpenSite(
        mcpClient: MCPClient = MCPClient(supervisor: ProcessSupervisor(), logCenter: LogCenter()),
        _ body: @MainActor (SiteWindowModel, SiteNavigatorModel) async throws -> Void
    ) async throws {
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
            conventionsEngine: ProjectConventionsEngine(), runtimeFactory: ReadySiteRuntimeFactory(mcpClient: mcpClient),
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

    @Test("a row for the page that the preview shows already leaves the next link working")
    func requestedPageIsShowing() async throws {
        try await withOpenSite { model, navigator in
            // The site redirected to /visit, and no row was selected for it.
            let webView = ShownWebView(frame: .zero)
            webView.shown = address("/visit/")
            model.preview.webView = webView
            navigator.selection = Self.visit
            await model.applyNavigatorSelection(Self.visit)?.value
            #expect(model.preview.activeRoute == "/visit")
            #expect(!model.preview.isRequestedPageComing, "nothing loads")

            webView.shown = address("/")
            model.followPreview(to: address("/"))
            #expect(navigator.selection == Self.home)
        }
    }

    @Test("a page that can't load leaves the next link working; a cancelled load doesn't end the wait")
    func requestedPageFails() async throws {
        try await withOpenSite { model, navigator in
            navigator.selection = Self.visit
            await model.applyNavigatorSelection(Self.visit)?.value
            #expect(model.preview.isRequestedPageComing)

            model.preview.loadDidFail(URLError(.cancelled))
            #expect(model.preview.isRequestedPageComing)

            model.preview.loadDidFail(URLError(.cannotConnectToHost))
            #expect(!model.preview.isRequestedPageComing)
            model.followPreview(to: address("/"))
            #expect(navigator.selection == Self.home)
        }
    }

    @Test("an element that the owner selected stays selected when the page's row comes later")
    func selectedElementStays() async throws {
        let pageModel = PageModel(
            version: "sha256:test00000000", path: "src/pages/index.astro",
            tree: .init(
                id: "root", kind: .fragment, tag: nil, attrs: [], span: .init(start: 0, end: 0),
                loc: nil, text: nil, children: [], block: nil))
        let client = try await makeFakeGetPageModelClient(pageModel: pageModel)
        try await withOpenSite(mcpClient: client) { model, navigator in
            let webView = ShownWebView(frame: .zero)
            webView.shown = address("/")
            model.preview.webView = webView
            navigator.selection = nil
            model.applyNavigatorSelection(nil)
            navigator.openPageDidChange(to: nil)
            await model.preview.enterEditMode(path: "src/pages/index.astro", undoManager: nil)
            model.preview.wysiwygCanvas?.selectedBlockId = "b1"

            model.navigatorRowsDidChange()
            #expect(navigator.selection == Self.home)
            // The sidebar reports the new selection.
            await model.applyNavigatorSelection(Self.home)?.value
            #expect(model.preview.wysiwygCanvas?.selectedBlockId == "b1")

            // A link to another page drops it at once.
            model.followPreview(to: address("/visit"))
            #expect(model.preview.wysiwygCanvas?.selectedBlockId == nil)
            withExtendedLifetime(webView) {}
        }
    }
}
