import AnglesiteCore
import AnglesiteSiteModel
import Foundation

/// The list of pages beside the preview, from the site's files. So it is there before the preview is,
/// and on a PC that can't show one.
public enum SitePages {
    /// The pages now and after each change of the files. The stream ends when nobody reads it any more.
    ///
    /// - Parameters:
    ///   - package: The site.
    ///   - watcher: What tells of a change. Without it the list doesn't change.
    public static func updates(
        of package: AnglesitePackage, watcher: any SiteFileWatching = PlatformFileWatcher.make()
    ) -> AsyncStream<SiteContents> {
        let (changes, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                // Before the first read, so that a change in between is not missed.
                do {
                    try watcher.start(root: package.sourceURL) { batch in
                        if concerns(batch, package) { changed.yield() }
                    }
                } catch {
                    await LogCenter.shared.append(
                        source: "pages", level: .warn, text: "the list of pages will not change by itself: \(error)")
                }
                changed.yield()
                var last: SiteContents?
                for await _ in changes {
                    let contents = read(package)
                    if contents != last { continuation.yield(contents) }
                    last = contents
                }
                watcher.stop()
            }
            continuation.onTermination = { _ in
                changed.finish()
                task.cancel()
            }
        }
    }

    /// The site's pages and posts, with the tree of their addresses as in the Mac's sidebar. It reads each
    /// page's file.
    static func read(_ package: AnglesitePackage) -> SiteContents {
        let listing = ContentScanner.scan(projectRoot: package.sourceURL, siteID: "")
        let tree = buildSiteURLTree(
            pages: listing.pages, posts: listing.posts, feedCollections: [],
            contentTypes: .site(siteDirectory: package.sourceURL))
        let pages = listing.pages.map { SiteItem(id: $0.id, title: $0.title ?? $0.route, route: $0.route, file: $0.filePath) }
        let posts = listing.posts.map {
            SiteItem(id: $0.id, title: $0.title, route: postAddress(for: $0), file: $0.filePath, collection: $0.collection, isDraft: $0.draft)
        }
        return SiteContents(tree: tree, items: pages + posts)
    }

    private static func concerns(_ batch: FileChangeBatch, _ package: AnglesitePackage) -> Bool {
        batch.needsFullRescan || batch.paths.contains { url in
            SiteIndexPaths.relativePOSIXPath(of: url, under: package.sourceURL)?.hasPrefix("src/") ?? true
        }
    }
}

/// A page or a post of the site, as its file has it.
public struct SiteItem: Equatable, Identifiable, Sendable {
    /// The same as the one of its `URLTreeNode`.
    public let id: String
    public var title: String
    /// Its address. `nil` for a post whose address the site works out in code.
    public var route: String?
    /// Its file in the site's folder.
    public var file: String
    /// The collection of a post. `nil` for a page.
    public var collection: String?
    /// Whether visitors don't see it yet.
    public var isDraft = false

    /// Whether it is the page that visitors see first.
    public var isHome: Bool { route == "/" }
}

/// What a site has, for the list of pages and for what the owner does with them.
public struct SiteContents: Equatable, Sendable {
    /// The list of pages.
    public let tree: [URLTreeNode]
    /// The pages and posts of the list.
    public let items: [SiteItem]

    /// - Parameters:
    ///   - tree: The list of pages.
    ///   - items: The pages and posts of the list. Without them, the list only opens pages.
    public init(tree: [URLTreeNode], items: [SiteItem] = []) { (self.tree, self.items) = (tree, items) }

    /// The page or post that the preview shows at `route`.
    public func item(at route: String) -> SiteItem? {
        URLTreeNode.path(to: route, in: tree)?.last.flatMap(item(of:))
    }

    /// The page or post of a row of the list. Posts with the same file name in two folders have the same id.
    public func item(of node: URLTreeNode) -> SiteItem? {
        let same = items.filter { $0.id == node.id }
        guard same.count > 1 else { return same.first }
        return same.first { $0.route.map { PreviewNavigation.isSamePage($0, node.route) } == true } ?? same.first { $0.route == nil }
    }
}

extension URLTreeNode {
    /// The node of the page at `route` in `nodes`, with the folders around it from the top down. A page
    /// comes before the folder that has the same address.
    public static func path(to route: String, in nodes: [URLTreeNode]) -> [URLTreeNode]? {
        func search(_ nodes: [URLTreeNode], folders: Bool) -> [URLTreeNode]? {
            for node in nodes {
                let isFolder = if case .directory = node.kind { true } else { false }
                if isFolder == folders, PreviewNavigation.isSamePage(node.route, route) { return [node] }
                if let inside = search(node.children ?? [], folders: folders) { return [node] + inside }
            }
            return nil
        }
        return search(nodes, folders: false) ?? search(nodes, folders: true)
    }
}
