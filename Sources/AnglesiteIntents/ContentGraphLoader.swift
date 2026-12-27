import AnglesiteCore
import Foundation
import OSLog

/// Reads the content of sites that aren't open into the content graph.
///
/// A site's entries stay in Spotlight after Anglesite quits, but the graph starts empty and only a
/// site window fills it. Without this, a page that Spotlight shows couldn't be found again, so a
/// click on it did nothing until the owner opened its site by hand (#2758).
actor ContentGraphLoader {
    static let shared = ContentGraphLoader(store: .shared)

    private let log = Logger(subsystem: "io.dwk.anglesite", category: "content-graph-loader")
    private let store: SiteStore
    /// The scans under way, so that queries that ask at the same time share one.
    private var scans: [String: Task<Void, Never>] = [:]

    init(store: SiteStore) {
        self.store = store
    }

    /// The sites that own these content ids. An id starts with its site's UUID and a colon
    /// (`SiteContentGraph.Page.id`).
    static func siteIDs(ofContentIDs identifiers: [String]) -> Set<String> {
        Set(identifiers.compactMap { id in
            id.firstIndex(of: ":").map { String(id[..<$0]) }
        })
    }

    /// Scans each of these sites that `graph` doesn't hold yet. A site that can't be read, or isn't
    /// on the owner's list, is left out.
    func load(siteIDs: Set<String>, into graph: SiteContentGraph) async {
        for siteID in siteIDs { await load(siteID: siteID, into: graph) }
    }

    /// The same for every site on the owner's list.
    func loadAllSites(into graph: SiteContentGraph) async {
        try? await store.load()
        await load(siteIDs: Set(await store.sites.map(\.id)), into: graph)
    }

    /// The ids that `graph` can speak for: when it lacks one of these, that content is gone. Left out
    /// are the ids of a site that is on the owner's list but couldn't be read just now, for example
    /// because its access has to be renewed. Call it after `load(siteIDs:into:)`.
    func settledIDs(_ identifiers: [String], in graph: SiteContentGraph) async -> [String] {
        let listIsRead = (try? await store.load()) != nil
        var unread: Set<String> = []
        for siteID in Self.siteIDs(ofContentIDs: identifiers) {
            if await graph.isPopulated(siteID: siteID) { continue }
            let isListed = await store.find(id: siteID) != nil
            if isListed || !listIsRead { unread.insert(siteID) }
        }
        return identifiers.filter { Self.siteIDs(ofContentIDs: [$0]).isDisjoint(with: unread) }
    }

    private func load(siteID: String, into graph: SiteContentGraph) async {
        guard await !graph.isPopulated(siteID: siteID) else { return }
        if let running = scans[siteID] {
            await running.value
            return
        }
        let scan = Task { [store, log] in
            if await store.find(id: siteID) == nil { try? await store.load() }
            guard let site = await store.find(id: siteID) else { return }
            do {
                _ = try await SiteAccess.withScopedAccess(to: site, in: store) { source in
                    await graph.rescan(siteID: siteID, projectRoot: source)
                }
            } catch {
                log.error("no access to a closed site: \(error.localizedDescription, privacy: .public)")
            }
        }
        scans[siteID] = scan
        await scan.value
        scans[siteID] = nil
    }
}
