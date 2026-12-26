import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

/// The work behind "Keep links to other sites working" (#2807): what is saved, what is checked, and
/// what the site is told. No test touches the network.
@Suite("LinkArchiveKeeper (#2807)")
struct LinkArchiveKeeperTests {
    private static let post = "https://blog.example.net/post"
    private static let page = "https://shop.example.org/page"

    /// Answers from fixed tables and records what it was asked.
    private actor FakeArchive: WebArchiving {
        var up = true
        var copies: [String: WebArchiveCopy] = [:]
        var unsavable: Set<String> = []
        var error: WebArchiveError?
        /// Pages that the archive has trouble with, whatever is asked about them.
        var troubled: [String: WebArchiveError] = [:]
        private(set) var lookups: [String] = []
        private(set) var saves: [String] = []

        func isUp() -> Bool { up }
        func copy(of url: String, nearest day: String) throws -> WebArchiveCopy? {
            lookups.append("\(url) \(day)")
            if let error = troubled[url] { throw error }
            return copies[url]
        }
        func save(_ url: String) throws -> Bool {
            saves.append(url)
            if let error { throw error }
            return !unsavable.contains(url)
        }

        func set(up: Bool) { self.up = up }
        func set(copy: WebArchiveCopy, of url: String) { copies[url] = copy }
        func set(unsavable: Set<String>) { self.unsavable = unsavable }
        func set(error: WebArchiveError?) { self.error = error }
        func set(trouble: WebArchiveError?, with url: String) { troubled[url] = trouble }
    }

    /// Everything is alive unless the table says otherwise.
    private actor FakeChecker: LinkChecking {
        var results: [String: LinkCheckResult] = [:]
        private(set) var calls: [[String]] = []

        func check(_ urls: [String]) -> [String: LinkCheckResult] {
            calls.append(urls)
            return Dictionary(uniqueKeysWithValues: urls.map { ($0, results[$0] ?? .alive) })
        }
        func set(_ result: LinkCheckResult, for url: String) { results[url] = result }
    }

    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_798_200_000))  // Dec 25, 2026
        var now: Date { time.withLock { $0 } }
        func pass(days: Double) { time.withLock { $0 += days * 24 * 60 * 60 } }
    }

    private final class Commits: Sendable {
        private let paths = Mutex<[[String]]>([])
        var all: [[String]] { paths.withLock { $0 } }
        func add(_ new: [String]) { paths.withLock { $0.append(new) } }
    }

    /// One site on disk, with the fakes around it.
    private struct Fixture {
        let source: URL
        let config: URL
        let archive = FakeArchive()
        let checker = FakeChecker()
        let clock = Clock()
        let commits = Commits()
        let pauses = Commits()

        init(enabled: Bool = true, excluded: [String]? = nil) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("keeper-\(UUID().uuidString)")
            source = root.appendingPathComponent("Source")
            config = root.appendingPathComponent("Config")
            for directory in [source, config] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try write(enabled: enabled, excluded: excluded)
        }

        func write(enabled: Bool, excluded: [String]? = nil) throws {
            try SiteConfigStore.write(
                SiteSettings(linkArchiveEnabled: enabled ? true : nil, linkArchiveExcludedSites: excluded), to: config)
        }

        /// A new keeper reads its state from disk, as after the site opens again.
        func keeper() -> LinkArchiveKeeper {
            LinkArchiveKeeper(
                siteID: "s", sourceDirectory: source, configDirectory: config, archive: archive, checker: checker,
                commit: { [commits] _, paths, _ in
                    commits.add(paths)
                    return "deadbeef"
                },
                logCenter: LogCenter(), now: { [clock] in clock.now },
                sleep: { [pauses] in pauses.add(["\($0)"]) })
        }

        var saved: [SavedLinksStore.SavedLink] { SavedLinksStore(sourceDirectory: source).load() }
        func remove() { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
    }

    private static let links = OutboundLinks(links: [
        .init(url: post, published: "2024-03-14"), .init(url: page, published: nil),
    ])
    private static let copy = WebArchiveCopy(
        url: "https://web.archive.org/web/20240316000000/\(post)", day: "2024-03-16")

    @Test("does nothing at all while the option is off")
    func off() async throws {
        let site = try Fixture(enabled: false)
        defer { site.remove() }
        let keeper = site.keeper()
        await keeper.record(Self.links)
        await keeper.runPass()
        #expect(await site.archive.saves.isEmpty)
        #expect(await site.archive.lookups.isEmpty)
        #expect(await site.checker.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: site.config.appendingPathComponent("link-archive.json").path))
    }

    @Test("saves each new link once, with a pause after each, newest post first")
    func savesOnce() async throws {
        let site = try Fixture()
        defer { site.remove() }
        let keeper = site.keeper()
        await keeper.record(Self.links)
        await keeper.runPass()
        await keeper.runPass()
        #expect(await site.archive.saves == [Self.post, Self.page])
        #expect(site.pauses.all == [["\(LinkArchiveKeeper.savePause)"], ["\(LinkArchiveKeeper.savePause)"]])
        // Nor after the site opens again, or after the next publish.
        let reopened = site.keeper()
        await reopened.record(Self.links)
        await reopened.runPass()
        #expect(await site.archive.saves.count == 2)
        #expect(site.saved.isEmpty)
        #expect(site.commits.all.isEmpty)
    }

    @Test("doesn't save a page of which the archive has a copy from this month")
    func recentCopy() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(copy: .init(url: "https://web.archive.org/web/20261201000000/x", day: "2026-12-01"), of: Self.post)
        await site.archive.set(copy: .init(url: "https://web.archive.org/web/20261101000000/x", day: "2026-11-01"), of: Self.page)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        await keeper.runPass()
        #expect(await site.archive.saves == [Self.page])
    }

    @Test("a page that can't be saved is tried three times, a day apart")
    func unsavable() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(unsavable: [Self.post])
        let keeper = site.keeper()
        await keeper.record(OutboundLinks(links: [Self.links.links[0]]))
        for _ in 0..<5 {
            await keeper.runPass()
            await keeper.runPass()
            site.clock.pass(days: 1)
        }
        #expect(await site.archive.saves.count == 3)
    }

    @Test("leaves the archive alone for an hour after it turned a request down")
    func rests() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(error: WebArchiveError(status: 429))
        let keeper = site.keeper()
        await keeper.record(Self.links)
        await keeper.runPass()
        await keeper.runPass()
        #expect(await site.archive.saves == [Self.post])
        await site.archive.set(error: nil)
        site.clock.pass(days: 2.0 / 24)
        await keeper.runPass()
        #expect(await site.archive.saves == [Self.post, Self.post, Self.page])
    }

    @Test("a page that the archive always has trouble with doesn't hold up the others", arguments: [503, nil])
    func troubledSave(status: Int?) async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(trouble: WebArchiveError(status: status), with: Self.post)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        for _ in 0..<3 {
            await keeper.runPass()
            site.clock.pass(days: 1.0 / 24)
        }
        #expect(await site.archive.saves == [Self.page])
        // One try a day for the page with trouble.
        #expect(await site.archive.lookups.filter { $0.hasPrefix(Self.post) }.count == 1)
        site.clock.pass(days: 1)
        await keeper.runPass()
        #expect(await site.archive.lookups.filter { $0.hasPrefix(Self.post) }.count == 2)
    }

    @Test("a dead link whose lookup failed is looked up again the next day, and doesn't hold up the others")
    func troubledLookup() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.checker.set(.gone, for: Self.post)
        await site.checker.set(.gone, for: Self.page)
        await site.archive.set(copy: Self.copy, of: Self.post)
        await site.archive.set(copy: .init(url: "https://web.archive.org/web/20250101000000/\(Self.page)", day: "2025-01-01"), of: Self.page)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        for _ in 0..<2 {
            await keeper.runPass()
            site.clock.pass(days: 7)
        }
        await site.archive.set(trouble: WebArchiveError(status: 503), with: Self.post)
        await keeper.runPass()
        #expect(site.saved.isEmpty)
        site.clock.pass(days: 2.0 / 24)
        await keeper.runPass()
        #expect(site.saved.map(\.url) == [Self.page])
        await site.archive.set(trouble: nil, with: Self.post)
        site.clock.pass(days: 1)
        await keeper.runPass()
        #expect(site.saved.map(\.url) == [Self.post, Self.page])
        #expect(await site.checker.calls.count == 3)
    }

    @Test("keeps the copies that another Mac found, before and after the first publish here")
    func fromAnotherMac() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.checker.set(.gone, for: Self.post)
        let saved = SavedLinksStore.SavedLink(url: Self.post, savedURL: Self.copy.url, savedOn: Self.copy.day)
        try SavedLinksStore(sourceDirectory: site.source).save([saved])
        // A state file that can't be read is the same as none.
        try Data("{".utf8).write(to: site.config.appendingPathComponent("link-archive.json"))
        let keeper = site.keeper()
        await keeper.runPass()
        #expect(site.saved == [saved])
        await keeper.record(Self.links)
        await keeper.runPass()
        #expect(site.saved == [saved])
        #expect(site.commits.all.isEmpty)

        await site.checker.set(.alive, for: Self.post)
        site.clock.pass(days: 7)
        await keeper.runPass()
        #expect(site.saved.isEmpty)
    }

    @Test("checks nothing while the archive can't be reached: this Mac may be offline")
    func offline() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(up: false)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        await keeper.runPass()
        #expect(await site.checker.calls.isEmpty)
        #expect(await site.archive.saves.isEmpty)
    }

    @Test("a link that three weekly checks find gone gets the copy nearest to the post, and one good check takes it away")
    func deadAndBack() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(copy: Self.copy, of: Self.post)
        await site.checker.set(.gone, for: Self.post)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        for _ in 0..<2 {
            await keeper.runPass()
            site.clock.pass(days: 1)
            await keeper.runPass()  // not due yet
            site.clock.pass(days: 6)
        }
        #expect(site.saved.isEmpty)
        await keeper.runPass()
        #expect(await site.checker.calls.count == 3)
        #expect(site.saved == [.init(url: Self.post, savedURL: Self.copy.url, savedOn: "2024-03-16")])
        #expect(site.commits.all == [["saved-links.json"]])
        #expect(await site.archive.lookups.last == "\(Self.post) 2024-03-14")

        await site.checker.set(.alive, for: Self.post)
        site.clock.pass(days: 7)
        await keeper.runPass()
        #expect(site.saved.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: site.source.appendingPathComponent("saved-links.json").path))
        #expect(site.commits.all.count == 2)
    }

    @Test("an unclear check changes nothing: three gone ones still count with one between them")
    func unclear() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(copy: Self.copy, of: Self.post)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        for result in [LinkCheckResult.gone, .gone, .unclear] {
            await site.checker.set(result, for: Self.post)
            await keeper.runPass()
            site.clock.pass(days: 7)
        }
        #expect(site.saved.isEmpty)
        await site.checker.set(.gone, for: Self.post)
        await keeper.runPass()
        #expect(site.saved.count == 1)
    }

    @Test("a dead link without a copy keeps its own address")
    func noCopy() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.checker.set(.gone, for: Self.post)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        for _ in 0..<4 {
            await keeper.runPass()
            site.clock.pass(days: 7)
        }
        #expect(site.saved.isEmpty)
        #expect(site.commits.all.isEmpty)
    }

    @Test("a link that the site no longer has loses its copy with the next publish")
    func removedLink() async throws {
        let site = try Fixture()
        defer { site.remove() }
        await site.archive.set(copy: Self.copy, of: Self.post)
        await site.checker.set(.gone, for: Self.post)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        for _ in 0..<3 {
            await keeper.runPass()
            site.clock.pass(days: 7)
        }
        #expect(site.saved.count == 1)
        await keeper.record(OutboundLinks(links: [Self.links.links[1]]))
        await keeper.runPass()
        #expect(site.saved.isEmpty)
    }

    @Test("a site that is left out is neither visited nor saved, and loses its copy")
    func excluded() async throws {
        let site = try Fixture(excluded: ["example.org"])
        defer { site.remove() }
        await site.archive.set(copy: Self.copy, of: Self.post)
        await site.checker.set(.gone, for: Self.post)
        let keeper = site.keeper()
        await keeper.record(Self.links)
        for _ in 0..<3 {
            await keeper.runPass()
            site.clock.pass(days: 7)
        }
        #expect(await site.checker.calls.allSatisfy { $0 == [Self.post] })
        #expect(await site.archive.lookups.allSatisfy { $0.hasPrefix(Self.post) })
        #expect(site.saved.count == 1)

        try site.write(enabled: true, excluded: ["example.net", "example.org"])
        await keeper.runPass()
        #expect(site.saved.isEmpty)
    }

    @Test("stops when its task is cancelled")
    func cancelled() async throws {
        let site = try Fixture()
        defer { site.remove() }
        let keeper = LinkArchiveKeeper(
            siteID: "s", sourceDirectory: site.source, configDirectory: site.config,
            archive: site.archive, checker: site.checker, commit: { _, _, _ in nil }, logCenter: LogCenter(),
            sleep: { _ in throw CancellationError() })
        await keeper.record(Self.links)
        await keeper.keepRunning()
        #expect(await site.archive.saves == [Self.post])
    }

    @Test("reads site names as the owner may type them", arguments: [
        ("", []),
        ("example.com, www.Example.org\nhttps://blog.example.net/a?b", ["example.com", "example.org", "blog.example.net"]),
        ("example.com;example.com nonsense", ["example.com"]),
    ])
    func siteNames(text: String, names: [String]) {
        #expect(LinkArchiveKeeper.siteNames(in: text) == names)
    }

    @Test("leaves out a site and the ones below it, and no other")
    func isExcluded() {
        #expect(LinkArchiveKeeper.isExcluded("https://example.com/a", by: ["example.com"]))
        #expect(LinkArchiveKeeper.isExcluded("https://WWW.example.com/a", by: ["example.com"]))
        #expect(!LinkArchiveKeeper.isExcluded("https://notexample.com/", by: ["example.com"]))
        #expect(!LinkArchiveKeeper.isExcluded("https://example.com/", by: []))
    }
}
