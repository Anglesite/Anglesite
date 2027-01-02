import AnglesiteCore
import AnglesiteSiteModel
import Foundation
import Synchronization
import Testing
@testable import AnglesiteShellCore

/// A watcher that reports what a test tells it to.
private final class TestWatcher: SiteFileWatching, Sendable {
    private let onBatch = Mutex<(@Sendable (FileChangeBatch) -> Void)?>(nil)
    let stops = AsyncStream<Void>.makeStream()
    func start(root: URL, onBatch: @escaping @Sendable (FileChangeBatch) -> Void) throws { self.onBatch.withLock { $0 = onBatch } }
    func stop() { stops.continuation.yield() }
    func report(_ paths: URL...) { onBatch.withLock { $0 }?(FileChangeBatch(paths: paths, needsFullRescan: false)) }
}

@Suite("The list of a site's pages")
struct SitePagesTests {
    private func site(_ pages: [String: String]) throws -> AnglesitePackage {
        let package = AnglesitePackage(url: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pages-\(UUID().uuidString).anglesite", isDirectory: true))
        for (path, text) in pages { try write(text, to: path, in: package) }
        return package
    }

    private func write(_ text: String, to path: String, in package: AnglesitePackage) throws {
        let url = package.sourceURL.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test("the list follows the files, and says nothing for a change that it doesn't show")
    func updates() async throws {
        let package = try site(["src/pages/index.md": "---\ntitle: Home\n---\n"])
        defer { try? FileManager.default.removeItem(at: package.url) }
        let watcher = TestWatcher()
        var lists: AsyncStream<SiteContents>.Iterator? = SitePages.updates(of: package, watcher: watcher).makeAsyncIterator()
        #expect(await lists?.next()?.tree.map(\.title) == ["Home"])

        try write("---\ntitle: Home\n---\nMore text.", to: "src/pages/index.md", in: package)
        watcher.report(package.sourceURL.appendingPathComponent("src/pages/index.md"))
        try write("---\ntitle: About us\n---\n", to: "src/pages/about.md", in: package)
        watcher.report(package.sourceURL.appendingPathComponent("src/pages/about.md"))
        #expect(await lists?.next()?.tree.map(\.title) == ["Home", "About us"])

        lists = nil
        _ = await watcher.stops.stream.first { _ in true }
    }

    @Test("two posts with one file name are two posts")
    func sameName() {
        let nodes = ["/blog/hello", "/notes/hello"].map { URLTreeNode(id: ":post:hello", title: "Hello", route: $0, kind: .page, children: nil) }
        let items = ["blog", "notes"].map { (name: String) in
            SiteItem(id: ":post:hello", title: "Hello", route: "/\(name)/hello/", file: "src/content/\(name)/hello.md", collection: name)
        }
        let contents = SiteContents(tree: nodes, items: items)
        #expect(contents.item(at: "/notes/hello/")?.collection == "notes")
        #expect(contents.item(of: nodes[0])?.collection == "blog")
    }

    @Test("a page comes before the folder with the same address, and brings the folders around it")
    func pathToRoute() {
        let post = URLTreeNode(id: "p", title: "First", route: "/blog/first", kind: .page, children: nil)
        let index = URLTreeNode(id: "i", title: "Blog", route: "/blog", kind: .page, children: nil)
        let blog = URLTreeNode(
            id: "b", title: "Blog", route: "/blog/", kind: .directory(collection: "blog", hasFeed: false), children: [index, post])
        let empty = URLTreeNode(id: "e", title: "Notes", route: "/notes/", kind: .directory(collection: "notes", hasFeed: false), children: [])
        let tree = [blog, empty]
        #expect(URLTreeNode.path(to: "/blog/first/", in: tree)?.map(\.id) == ["b", "p"])
        #expect(URLTreeNode.path(to: "/blog/", in: tree)?.map(\.id) == ["b", "i"])
        #expect(URLTreeNode.path(to: "/notes/", in: tree)?.map(\.id) == ["e"])
        #expect(URLTreeNode.path(to: "/other/", in: tree) == nil)
    }
}
