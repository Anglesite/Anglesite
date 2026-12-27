import Foundation
import Testing
@testable import AnglesiteCore

/// The Earlier Versions list (#2213, design doc §2).
@Suite("EarlierVersions (#2213)")
struct EarlierVersionsTests {
    private func entry(
        _ id: String, _ origin: PublishHistoryEntry.Origin = .edit, manifest: Bool = true, restoredFrom: String? = nil
    ) -> PublishHistoryEntry {
        PublishHistoryEntry(
            versionID: id, deploymentID: "d-\(id)", publishedAt: Date(timeIntervalSince1970: 0), origin: origin,
            assetManifest: manifest ? (restoredFrom ?? id) : nil, restoredFrom: restoredFrom)
    }

    @Test("newest first, the newest publish live, versions without a file list left out")
    func rows() {
        let entries = [entry("v1"), entry("v2", manifest: false), entry("v3", .manual)]
        let rows = EarlierVersions.rows(from: entries)
        #expect(rows.map(\.id) == ["v3", "v1"])
        #expect(rows.map(\.isLive) == [true, false])
        #expect(EarlierVersions.liveVersion(in: entries)?.versionID == "v3")
    }

    @Test("a go-back isn't a row: it marks the version it copied live")
    func wentBack() {
        let entries = [entry("v1"), entry("v2"), entry("v3", .wentBack, restoredFrom: "v1")]
        let rows = EarlierVersions.rows(from: entries)
        #expect(rows.map(\.id) == ["v2", "v1"])
        #expect(rows.map(\.isLive) == [false, true])
        #expect(EarlierVersions.liveVersion(in: entries)?.versionID == "v1")
    }

    @Test("a go-back with its own file list was built again; one that shares the original's wasn't (#2483)", arguments: [
        ("v1", false), ("v3", true), (nil, true),
    ] as [(String?, Bool)])
    func isRebuilt(manifest: String?, rebuilt: Bool) {
        var copy = entry("v3", .wentBack, restoredFrom: "v1")
        copy.assetManifest = manifest
        let rows = EarlierVersions.rows(from: [entry("v1"), entry("v2"), copy])
        #expect(rows.map(\.isRebuilt) == [false, rebuilt])
        // Only while that build is live.
        let later = EarlierVersions.rows(from: [entry("v1"), entry("v2"), copy, entry("v4")])
        #expect(later.allSatisfy { !$0.isRebuilt })
    }

    @Test("the site has gone back only while the newest publish is a go-back (#2486)")
    func isGoneBack() {
        let wentBack = [entry("v1"), entry("v2"), entry("v3", .wentBack, restoredFrom: "v1")]
        #expect(EarlierVersions.isGoneBack(in: wentBack))
        // A publish after going back replaces that version, so there's nothing left to protect.
        #expect(!EarlierVersions.isGoneBack(in: wentBack + [entry("v4", .manual)]))
        #expect(!EarlierVersions.isGoneBack(in: [entry("v1"), entry("v2")]))
        #expect(!EarlierVersions.isGoneBack(in: []))
    }

    @Test("the live version is shown even without a file list")
    func liveWithoutManifest() {
        let rows = EarlierVersions.rows(from: [entry("v1"), entry("v2", manifest: false)])
        #expect(rows.map(\.id) == ["v2", "v1"])
        #expect(rows.first?.isLive == true)
        #expect(EarlierVersions.rows(from: []).isEmpty)
        #expect(EarlierVersions.liveVersion(in: []) == nil)
    }

    @Test("what going back would change, as pages")
    func pagesChanged() {
        let older: AssetManifest = ["/index.html": .init(hash: "a", size: 1), "/menu/index.html": .init(hash: "m", size: 1), "/s.css": .init(hash: "c", size: 1)]
        let live: AssetManifest = ["/index.html": .init(hash: "b", size: 1), "/menu/index.html": .init(hash: "m", size: 1), "/about/index.html": .init(hash: "x", size: 1), "/s.css": .init(hash: "d", size: 1)]
        #expect(EarlierVersions.pagesChanged(goingBackTo: older, from: live) == ["/", "/about/"])
        #expect(EarlierVersions.pagesChanged(goingBackTo: nil, from: live) == nil)
    }

    @Test("a static site's row names the changed pages, when they're known")
    func changedPages() {
        func changes(_ changedPages: [String]?) -> EarlierVersions.Changes? {
            var publish = entry("v2")
            publish.changedPages = changedPages
            return EarlierVersions.changes(
                in: EarlierVersion(entry: publish, isLive: true, isFirst: false), serverRendered: false)
        }
        #expect(changes(["/menu/"]) == .pages(["/menu/"]))
        #expect(changes([]) == .pages([]))
        #expect(changes(nil) == nil)
    }

    @Test("every EmDash row but the first says design or code changed, with or without a file list (#2484)")
    func changesServerRendered() {
        // v2's file list couldn't be verified, so neither v2 nor v3 has pages to compare.
        var fourth = entry("v4")
        fourth.changedPages = []
        let entries = [entry("v1"), entry("v2", manifest: false), entry("v3"), fourth]
        let rows = EarlierVersions.rows(from: entries)
        #expect(rows.map(\.id) == ["v4", "v3", "v1"])
        #expect(rows.map { EarlierVersions.changes(in: $0, serverRendered: true) } == [.designOrCode, .designOrCode, nil],
                "no changed files doesn't mean no changed pages, and nothing came before the first publish")

        let live = EarlierVersions.rows(from: Array(entries.prefix(2))).first
        #expect(live?.id == "v2")
        #expect(live.flatMap { EarlierVersions.changes(in: $0, serverRendered: true) } == .designOrCode)
    }

    @Test("page names from routes", arguments: [
        ("/", nil), ("/menu/", "Menu"), ("/our-menu/", "Our menu"), ("/blog/first_post/", "First post"), ("/404.html", "404"),
    ] as [(String, String?)])
    func pageNames(route: String, name: String?) {
        #expect(EarlierVersions.pageName(forRoute: route) == name)
    }
}
