import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// The open site's window hands each publish's links to the keeper (#2807). What the keeper does with
/// them is covered by `LinkArchiveKeeperTests`.
@Suite("LinkArchiveModel (#2807)")
@MainActor
struct LinkArchiveModelTests {
    private actor Archive: WebArchiving {
        private(set) var saves: [String] = []
        func isUp() -> Bool { true }
        func copy(of url: String, nearest day: String) -> WebArchiveCopy? { nil }
        func save(_ url: String) -> Bool {
            saves.append(url)
            return true
        }
    }

    private struct AllAlive: LinkChecking {
        func check(_ urls: [String]) async -> [String: LinkCheckResult] {
            Dictionary(uniqueKeysWithValues: urls.map { ($0, .alive) })
        }
    }

    @Test("takes the links of the open site only, and none after the window closed")
    func recordsOpenSite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("link-archive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let site = CurrentSite(
            id: "s", packageURL: root, sourceDirectory: root.appendingPathComponent("Source"),
            configDirectory: root.appendingPathComponent("Config"))
        for directory in [site.sourceDirectory, site.configDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try SiteConfigStore.write(SiteSettings(linkArchiveEnabled: true), to: site.configDirectory)
        let archive = Archive()
        let model = LinkArchiveModel {
            LinkArchiveKeeper(
                siteID: $0.id, sourceDirectory: $0.sourceDirectory, configDirectory: $0.configDirectory,
                archive: archive, checker: AllAlive(), commit: { _, _, _ in nil }, logCenter: LogCenter(),
                // Only the pass that this test waits for: `keepRunning()` ends at its first pause.
                sleep: { if $0 == LinkArchiveKeeper.passInterval { throw CancellationError() } })
        }
        let links = OutboundLinks(links: [.init(url: "https://a.example.net/", published: nil)])
        #expect(model.record(links, siteID: "s") == nil)

        model.start(for: site)
        #expect(model.record(links, siteID: "another") == nil)
        await model.record(links, siteID: "s")?.value
        #expect(await archive.saves == ["https://a.example.net/"])

        model.stop()
        #expect(model.record(links, siteID: "s") == nil)
    }
}
