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

    @Test("a row names the changed pages, or on an EmDash site says design or code changed (#2484)")
    func changes() {
        func published(changedPages: [String]?) -> PublishHistoryEntry {
            var publish = entry("v2")
            publish.changedPages = changedPages
            return publish
        }
        #expect(EarlierVersions.changes(in: published(changedPages: ["/menu/"]), serverRendered: false) == .pages(["/menu/"]))
        #expect(EarlierVersions.changes(in: published(changedPages: []), serverRendered: false) == .pages([]))
        #expect(EarlierVersions.changes(in: published(changedPages: ["/404.html"]), serverRendered: true) == .designOrCode)
        #expect(EarlierVersions.changes(in: published(changedPages: []), serverRendered: true) == .designOrCode,
                "no changed files doesn't mean no changed pages")
        for serverRendered in [false, true] {
            #expect(EarlierVersions.changes(in: published(changedPages: nil), serverRendered: serverRendered) == nil,
                    "nothing to compare the first publish against")
        }
    }

    @Test("page names from routes", arguments: [
        ("/", nil), ("/menu/", "Menu"), ("/our-menu/", "Our menu"), ("/blog/first_post/", "First post"), ("/404.html", "404"),
    ] as [(String, String?)])
    func pageNames(route: String, name: String?) {
        #expect(EarlierVersions.pageName(forRoute: route) == name)
    }
}
