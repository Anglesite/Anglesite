import AnglesiteCore
import Foundation
import FoundationNetworking

/// A developer's option (#569): show the preview of a site that `anglesite-lan-host` serves on a Mac.
/// It lets a virtual machine test this window, because Windows can't run its Linux containers in a
/// virtual machine on a Mac. There is no setting for it in the window, so a tester doesn't meet it.
///
/// The host has no password. Bind it to an address that only the virtual machine can reach, as the
/// README says.
struct LANTestHost: Sendable {
    let configuration: LANRuntimeConfiguration

    /// The host that `ANGLESITE_LAN_HOST` names, for example `10.211.55.2`.
    static func read(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Self? {
        guard let host = environment["ANGLESITE_LAN_HOST"], !host.isEmpty else { return nil }
        return Self(configuration: LANRuntimeConfiguration(host: host))
    }

    /// The same runtime as the Mac app's LAN option.
    func makeRuntime() -> RemoteSandboxSiteRuntime {
        RemoteSandboxSiteRuntime(
            gitRemote: LANControlClient.unusedGitRemote,
            gitRef: "HEAD",
            control: LANControlClient(configuration: configuration),
            mcpClient: MCPClient(supervisor: .shared),
            connect: { client, url, _ in try await client.connect(httpEndpoint: url) }
        )
    }

    /// The pages in the site's sitemap, in one folder for each first part of their paths. There are no
    /// local files to make the list from.
    func pages() async throws -> [URLTreeNode] {
        guard let sitemap = configuration.previewURL?.appending(path: "sitemap.xml") else { return [] }
        let (data, _) = try await URLSession.shared.data(from: sitemap)
        let paths = String(decoding: data, as: UTF8.self)
            .matches(of: #/<loc>([^<]+)</loc>/#)
            .compactMap { URL(string: String($0.1))?.path(percentEncoded: false) }
        let folders = Dictionary(grouping: paths) { $0.split(separator: "/").first.map { "/\($0)/" } ?? "/" }
        return folders.sorted { $0.key < $1.key }.map { folder, paths in
            let pages = paths.filter { $0 != folder }.sorted().map {
                URLTreeNode(id: $0, title: $0, route: $0, kind: .page, children: nil)
            }
            return URLTreeNode(
                id: "folder:\(folder)", title: folder, route: folder,
                kind: pages.isEmpty ? .page : .directory(collection: nil, hasFeed: false), children: pages.isEmpty ? nil : pages)
        }
    }
}
