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
    ) -> AsyncStream<[URLTreeNode]> {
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
                var last: [URLTreeNode]?
                for await _ in changes {
                    let tree = read(package)
                    if tree != last { continuation.yield(tree) }
                    last = tree
                }
                watcher.stop()
            }
            continuation.onTermination = { _ in
                changed.finish()
                task.cancel()
            }
        }
    }

    /// The tree of the site's addresses, as in the Mac's sidebar. It reads each page's file.
    static func read(_ package: AnglesitePackage) -> [URLTreeNode] {
        let listing = ContentScanner.scan(projectRoot: package.sourceURL, siteID: "")
        return buildSiteURLTree(
            pages: listing.pages, posts: listing.posts, feedCollections: [],
            contentTypes: .site(siteDirectory: package.sourceURL))
    }

    private static func concerns(_ batch: FileChangeBatch, _ package: AnglesitePackage) -> Bool {
        batch.needsFullRescan || batch.paths.contains { url in
            SiteIndexPaths.relativePOSIXPath(of: url, under: package.sourceURL)?.hasPrefix("src/") ?? true
        }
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
