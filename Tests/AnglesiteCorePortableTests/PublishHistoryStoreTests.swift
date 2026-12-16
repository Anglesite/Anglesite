import Foundation
import Testing
@testable import AnglesiteCore

@Suite("PublishHistoryStore (#2213)")
struct PublishHistoryStoreTests {
    private func tempConfigDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PublishHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func entry(_ n: Int, origin: PublishHistoryEntry.Origin = .edit) -> PublishHistoryEntry {
        PublishHistoryEntry(
            versionID: "v\(n)", deploymentID: "d\(n)",
            publishedAt: Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + n * 60)),
            sourceCommit: "c\(n)", origin: origin)
    }

    private func file(_ hash: String, _ size: Int = 10) -> AssetManifestFile {
        AssetManifestFile(hash: hash, size: size)
    }

    /// A site whose home page changes on every publish and whose other files don't.
    private func manifest(_ n: Int) -> AssetManifest {
        [
            "/index.html": file("home\(n)", 100 + n),
            "/menu/index.html": file("menu"),
            "/_astro/site.css": file("css", 2000),
        ]
    }

    private func storedManifests(_ dir: URL) throws -> [String] {
        try FileManager.default
            .contentsOfDirectory(atPath: dir.appendingPathComponent(PublishHistoryStore.manifestsDirectoryName).path)
            .filter { $0 != "files.json" }
            .sorted()
    }

    private func sizes(_ dir: URL) throws -> [String: Int] {
        let url = dir.appendingPathComponent(PublishHistoryStore.manifestsDirectoryName).appendingPathComponent("files.json")
        return try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: url))
    }

    @Test("an empty or missing history reads as no entries")
    func emptyHistory() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        #expect(await store.entries().isEmpty)
    }

    @Test("entries round-trip, oldest first, with their manifests")
    func roundTrip() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        try await store.append(entry(1), manifest: manifest(1))
        try await store.append(entry(2, origin: .manual), manifest: manifest(2))

        let reopened = PublishHistoryStore(configDirectory: dir)
        let entries = await reopened.entries()
        #expect(entries.map(\.versionID) == ["v1", "v2"])
        #expect(entries[1].origin == .manual)
        #expect(entries[1].publishedAt == Date(timeIntervalSince1970: 1_800_000_120))
        #expect(entries[1].sourceCommit == "c2")
        #expect(entries.map(\.assetManifest) == ["v1", "v2"])
        #expect(await reopened.manifest(for: entries[0]) == manifest(1))
        #expect(await reopened.manifest(for: entries[1]) == manifest(2))
    }

    @Test("changed pages come from the previous publish's manifest")
    func changedPagesFromManifests() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        let first = try await store.append(entry(1), manifest: manifest(1))
        #expect(first.changedPages == nil, "nothing to compare the first publish against")
        var next = manifest(2)
        next["/about/index.html"] = file("about")
        next["/menu/index.html"] = nil
        next["/_astro/site.css"] = file("css2", 2100)
        let second = try await store.append(entry(2), manifest: next)
        #expect(second.changedPages == ["/", "/about/", "/menu/"], "a stylesheet isn't a page")
        let third = try await store.append(entry(3))
        #expect(third.changedPages == nil, "no manifest, no comparison")
        #expect(third.assetManifest == nil)
    }

    @Test("a page path maps to the route it's served at")
    func routes() {
        #expect(PublishHistoryStore.route(forPagePath: "/index.html") == "/")
        #expect(PublishHistoryStore.route(forPagePath: "/blog/post/index.html") == "/blog/post/")
        #expect(PublishHistoryStore.route(forPagePath: "/404.html") == "/404.html")
    }

    @Test("manifests are stored as changes, with a full map every 20th")
    func storedAsChanges() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        for n in 1...41 { try await store.append(entry(n), manifest: manifest(n)) }

        let manifestsDir = dir.appendingPathComponent(PublishHistoryStore.manifestsDirectoryName)
        func stored(_ n: Int) throws -> [String: Any] {
            let data = try Data(contentsOf: manifestsDir.appendingPathComponent("v\(n).json"))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        #expect(try stored(1)["full"] != nil)
        let second = try stored(2)
        #expect(second["full"] == nil)
        #expect(second["base"] as? String == "v1")
        #expect((second["set"] as? [String: String]) == ["/index.html": "home2"], "only the change is kept")
        #expect(try stored(21)["full"] != nil)
        #expect(try stored(41)["full"] != nil)
        #expect(try stored(40)["full"] == nil)

        for n in [1, 2, 19, 20, 21, 40, 41] {
            let entry = try #require(await store.entries().first { $0.versionID == "v\(n)" })
            #expect(await store.manifest(for: entry) == manifest(n), "v\(n)")
        }
    }

    @Test("each distinct file's size is stored once")
    func sizesStoredOnce() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        try await store.append(entry(1), manifest: manifest(1))
        try await store.append(entry(2), manifest: manifest(2))
        #expect(try sizes(dir) == ["home1": 101, "home2": 102, "menu": 10, "css": 2000])
    }

    @Test("a wentBack entry shares the manifest of the entry it restored")
    func wentBackSharesManifest() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        try await store.append(entry(1), manifest: manifest(1))
        try await store.append(entry(2), manifest: manifest(2))
        var back = entry(3, origin: .wentBack)
        back.restoredFrom = "v1"
        back.assetManifest = "v1"
        let recorded = try await store.append(back, manifest: manifest(1))
        #expect(recorded.assetManifest == "v1")
        #expect(recorded.changedPages == ["/"])
        #expect(try storedManifests(dir) == ["v1.json", "v2.json"], "no copy of v1's manifest")
        #expect(await store.manifest(for: recorded) == manifest(1))
    }

    @Test("the history keeps the 100 most recent, and the manifests they need")
    func trimming() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        // v1 is restored by the newest entry, so it outlives its own entry.
        for n in 1...104 { try await store.append(entry(n), manifest: manifest(n)) }
        var back = entry(105, origin: .wentBack)
        back.restoredFrom = "v5"
        back.assetManifest = "v5"
        try await store.append(back, manifest: manifest(5))

        let entries = await store.entries()
        #expect(entries.count == PublishHistoryStore.maximumEntries)
        #expect(entries.first?.versionID == "v6")
        let expected = (["v5"] + (6...104).map { "v\($0)" }).map { "\($0).json" }.sorted()
        #expect(try storedManifests(dir) == expected)
        // Every remaining manifest still reads whole, including v6–v19, whose chains ran through
        // the dropped v1–v4, and the restored v5.
        for entry in entries {
            #expect(await store.manifest(for: entry) == manifest(Int(entry.assetManifest!.dropFirst())!), "\(entry.versionID)")
        }
        let remainingHomes = Set((5...104).map { "home\($0)" })
        #expect(Set(try sizes(dir).keys) == remainingHomes.union(["menu", "css"]), "sizes no manifest uses are dropped")
    }

    @Test("recording the same version again replaces its entry")
    func sameVersionReplaces() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        try await store.append(entry(1))
        var again = entry(1)
        again.deploymentID = "d1b"
        try await store.append(again)
        #expect(await store.entries().map(\.deploymentID) == ["d1b"])
    }

    @Test("a manifest that can't be read whole reads as none")
    func unreadableManifest() async throws {
        let dir = try tempConfigDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PublishHistoryStore(configDirectory: dir)
        try await store.append(entry(1), manifest: manifest(1))
        let second = try await store.append(entry(2), manifest: manifest(2))
        try FileManager.default.removeItem(
            at: dir.appendingPathComponent(PublishHistoryStore.manifestsDirectoryName).appendingPathComponent("v1.json"))
        #expect(await store.manifest(for: second) == nil, "its base is gone")
    }
}
