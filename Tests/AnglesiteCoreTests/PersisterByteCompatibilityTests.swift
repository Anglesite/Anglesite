import Foundation
import Testing
@testable import AnglesiteCore

/// #2541: the files below moved from a hand-rolled `JSONEncoder` + atomic write onto
/// `CodableFileStore`. Unlike the `Config/` ledgers in `ConfigLedgerByteCompatibilityTests`, none
/// of them used the store's defaults (pretty-printed, sorted keys, ISO 8601 dates), so each passes
/// its old settings explicitly. Each test writes a fixture with the type's pre-migration encoder,
/// copied verbatim, then checks that the migrated type still reads it and that saving the same
/// value again gives the same file — so no owner's existing file is reformatted by the next save.
///
/// Files written with `.sortedKeys`, or whose objects have a single key, are compared byte for
/// byte. Without `.sortedKeys`, `JSONEncoder` doesn't promise an order for an object's keys, so
/// the old files never had one fixed byte order either; for those, ``expectSameJSON(_:_:)`` checks
/// the same values, the same length and the same compact layout instead.
@Suite("Persister byte compatibility (#2541)")
struct PersisterByteCompatibilityTests {
    /// A fresh, empty stand-in for a site's `Config/` directory.
    private func makeConfigDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PersisterByteCompat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Whole seconds, so the value survives an ISO 8601 round trip unchanged.
    private let firstDate = Date(timeIntervalSince1970: 1_765_000_000)
    private let secondDate = Date(timeIntervalSince1970: 1_765_086_400)

    /// The same JSON values, the same byte count and the same compact layout (no line breaks).
    /// Only the order of an object's keys may differ — see the suite doc.
    private func expectSameJSON(
        _ actual: Data, _ legacy: Data, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(actual.count == legacy.count, sourceLocation: sourceLocation)
        #expect(!actual.contains(UInt8(ascii: "\n")), sourceLocation: sourceLocation)
        func canonical(_ data: Data) throws -> Data {
            try JSONSerialization.data(
                withJSONObject: JSONSerialization.jsonObject(with: data), options: [.sortedKeys])
        }
        #expect(try canonical(actual) == canonical(legacy), sourceLocation: sourceLocation)
    }

    // MARK: Compact, unsorted keys, ISO 8601 dates

    @Test func webmentionSentLog() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct LegacyEnvelope: Encodable { let sent: [WebmentionSentLog.Entry] }
        let sent = [
            WebmentionSentLog.Entry(source: try #require(URL(string: "https://example.com/blog/hello/")),
                                    target: try #require(URL(string: "https://other.example/post/1")),
                                    sentAt: firstDate),
            WebmentionSentLog.Entry(source: try #require(URL(string: "https://example.com/blog/again/")),
                                    target: try #require(URL(string: "https://other.example/post/2")),
                                    sentAt: secondDate),
        ]
        // Pre-#2541: a plain `JSONEncoder()` with `.iso8601` dates.
        let legacy = JSONEncoder()
        legacy.dateEncodingStrategy = .iso8601
        let fixture = try legacy.encode(LegacyEnvelope(sent: sent))
        let url = dir.appendingPathComponent(WebmentionSentLog.filename)
        try fixture.write(to: url)

        let loaded = try #require(WebmentionSentLog.load(from: dir))
        #expect(loaded == WebmentionSentLog(sent: sent))
        try loaded.save(to: dir)
        try expectSameJSON(Data(contentsOf: url), fixture)
    }

    // MARK: Compact, sorted keys

    @Test func micropubSyncState() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state: MicropubContentCommitter.SyncState = [
            "https://example.com/notes/2": "src/content/notes/2.md",
            "https://example.com/notes/1": "src/content/notes/1.md",
        ]
        // Pre-#2541: `outputFormatting = [.sortedKeys]`, no date strategy (the state has no dates).
        let legacy = JSONEncoder()
        legacy.outputFormatting = [.sortedKeys]
        let fixture = try legacy.encode(state)
        let url = dir.appendingPathComponent("micropubSync.json")
        try fixture.write(to: url)

        let loaded = MicropubContentCommitter.readSyncState(from: dir)
        #expect(loaded == state)
        try MicropubContentCommitter.writeSyncState(loaded, to: dir)
        #expect(try Data(contentsOf: url) == fixture)
    }

    @Test func sharedSiteRegistry() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let older = SharedSite(id: "a", name: "Bakery", bookmarkData: Data([1, 2, 3]), lastSeen: firstDate)
        let newer = SharedSite(id: "b", name: "Garden", bookmarkData: Data([4, 5]), lastSeen: secondDate)
        // Pre-#2541: `[.sortedKeys]` with `.iso8601` dates, newest site first.
        let legacy = JSONEncoder()
        legacy.outputFormatting = [.sortedKeys]
        legacy.dateEncodingStrategy = .iso8601
        let fixture = try legacy.encode([newer, older])
        let url = dir.appendingPathComponent("shared-sites.json")
        try fixture.write(to: url)

        #expect(SharedSiteRegistry.read(from: dir) == [newer, older])
        SharedSiteRegistry.publish([older, newer], to: dir)
        #expect(try Data(contentsOf: url) == fixture)
    }

    /// The history file's shape, mirrored from `PublishHistoryStore`'s private `HistoryFile`.
    private struct LegacyHistoryFile: Encodable {
        var version = 1
        var entries: [PublishHistoryEntry]
    }

    /// Pre-#2541 `PublishHistoryStore` encoder: `[.sortedKeys]` with `.iso8601` dates.
    private var publishHistoryEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    @Test func publishHistoryFile() async throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = PublishHistoryEntry(
            versionID: "v1", deploymentID: "d1", publishedAt: firstDate, sourceCommit: "abc123",
            changedPages: ["/"], origin: .manual)
        let second = PublishHistoryEntry(
            versionID: "v2", deploymentID: "d2", publishedAt: secondDate, origin: .edit)
        let url = dir.appendingPathComponent(PublishHistoryStore.filename)
        try publishHistoryEncoder.encode(LegacyHistoryFile(entries: [first])).write(to: url)

        let store = PublishHistoryStore(configDirectory: dir)
        #expect(await store.entries() == [first])
        try await store.append(second)
        let expected = try publishHistoryEncoder.encode(LegacyHistoryFile(entries: [first, second]))
        #expect(try Data(contentsOf: url) == expected)
    }

    @Test func publishHistoryManifestFiles() async throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        /// Mirrors `PublishHistoryStore`'s private `StoredManifest`.
        struct LegacyStoredManifest: Encodable {
            var base: String?
            var depth: Int
            var full: [String: String]?
            var set: [String: String]?
            var removed: [String]?
        }
        let store = PublishHistoryStore(configDirectory: dir)
        let entry = PublishHistoryEntry(versionID: "v1", deploymentID: "d1", publishedAt: firstDate, origin: .manual)
        let manifest: AssetManifest = [
            "/index.html": AssetManifestFile(hash: "h-index", size: 120),
            "/menu/index.html": AssetManifestFile(hash: "h-menu", size: 80),
        ]
        let recorded = try await store.append(entry, manifest: manifest)
        #expect(await store.manifest(for: recorded) == manifest)

        let manifests = dir.appendingPathComponent(PublishHistoryStore.manifestsDirectoryName, isDirectory: true)
        #expect(try Data(contentsOf: manifests.appendingPathComponent("files.json"))
            == publishHistoryEncoder.encode(["h-index": 120, "h-menu": 80]))
        #expect(try Data(contentsOf: manifests.appendingPathComponent("v1.json"))
            == publishHistoryEncoder.encode(LegacyStoredManifest(
                depth: 0, full: ["/index.html": "h-index", "/menu/index.html": "h-menu"])))
    }

    // MARK: Plain `JSONEncoder()` (compact, unsorted keys, default dates)

    @Test func semanticIndexCache() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let entries = [
            SemanticIndexCache.Entry(docID: "a", contentHash: "ha", dimension: 2, vector: [0.5, 1.25]),
            SemanticIndexCache.Entry(docID: "b", contentHash: "hb", dimension: 2, vector: [-2, 0.75]),
        ]
        let url = dir.appendingPathComponent("semantic-index.json")
        // Pre-#2541: `JSONEncoder().encode(entries sorted by docID)`.
        let fixture = try JSONEncoder().encode(entries)
        try fixture.write(to: url)

        let cache = SemanticIndexCache(fileURL: url)
        let loaded = cache.load(expectedDimension: 2)
        #expect(loaded == ["a": entries[0], "b": entries[1]])
        try cache.save(loaded)
        try expectSameJSON(Data(contentsOf: url), fixture)
    }

    @Test func deployedRoutesSnapshot() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Pre-#2541: `JSONEncoder().encode(Array(Set(routes)).sorted())`.
        let fixture = try JSONEncoder().encode(["/", "/blog/hello/", "/menu/"])
        let url = dir.appendingPathComponent(DeployedRoutesSnapshot.filename)
        try fixture.write(to: url)

        #expect(DeployedRoutesSnapshot.load(from: dir) == ["/", "/blog/hello/", "/menu/"])
        try DeployedRoutesSnapshot.save(["/menu/", "/", "/blog/hello/", "/"], to: dir)
        #expect(try Data(contentsOf: url) == fixture)
    }

    @Test func dependencyBaseline() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // One key, so the unsorted object still has a single byte order to compare.
        let packages = ["astro": "^5.0.0"]
        // Pre-#2541: `JSONEncoder().encode(packages)`.
        let fixture = try JSONEncoder().encode(packages)
        let url = dir.appendingPathComponent(DependencyBaseline.filename)
        try fixture.write(to: url)

        #expect(DependencyBaseline.load(from: dir) == packages)
        try DependencyBaseline.save(packages, to: dir)
        #expect(try Data(contentsOf: url) == fixture)
    }

    @Test func templateScriptsBaseline() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // One file, so every object has a single key and one byte order.
        let baseline = TemplateScriptsBaseline(files: [
            "scripts/pre-deploy-check.ts": TemplateScriptsBaseline.Entry(baselineHash: "1234"),
        ])
        // Pre-#2541: `JSONEncoder().encode(self)`.
        let fixture = try JSONEncoder().encode(baseline)
        let url = dir.appendingPathComponent(TemplateScriptsBaseline.filename)
        try fixture.write(to: url)

        let loaded = TemplateScriptsBaseline.load(from: dir)
        #expect(loaded == baseline)
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: url) == fixture)
    }

    @Test func existingSiteMigrationPendingCommit() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let record = ExistingSiteMigrationPendingCommit(pendingPaths: ["src/pages/index.astro", "public/logo.png"])
        // Pre-#2541: `JSONEncoder().encode(self)`.
        let fixture = try JSONEncoder().encode(record)
        let url = dir.appendingPathComponent(ExistingSiteMigrationPendingCommit.filename)
        try fixture.write(to: url)

        let loaded = ExistingSiteMigrationPendingCommit.load(from: dir)
        #expect(loaded == record)
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: url) == fixture)
    }

    @Test func invisiblePublishQueueMarker() async throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        /// Mirrors `InvisiblePublishQueue`'s private `Record`.
        struct LegacyRecord: Encodable {
            let version: Int
            let pending: Bool
            let lastEditedAt: Date
            let paused: Bool?
        }
        let editedAt = firstDate
        let queue = InvisiblePublishQueue(
            configDirectory: dir, publisher: { .deferred(reason: "test") }, now: { editedAt })
        await queue.start(isOnline: false)
        await queue.recordEdit()

        // Pre-#2541: `JSONEncoder().encode(record)` — default (seconds since 2001) dates.
        let fixture = try JSONEncoder().encode(
            LegacyRecord(version: 1, pending: true, lastEditedAt: editedAt, paused: nil))
        let url = dir.appendingPathComponent(InvisiblePublishQueue.filename)
        try expectSameJSON(Data(contentsOf: url), fixture)
        await queue.stop()

        // And a marker in the old format reads back as pending.
        try fixture.write(to: url)
        let restored = InvisiblePublishQueue(configDirectory: dir, publisher: { .deferred(reason: "test") })
        await restored.start(isOnline: false)
        #expect(await restored.hasPendingPublish())
        #expect(await restored.currentState() == .queuedOffline)
    }

    // MARK: Saving into a missing `Config/`

    /// These used to fail when `Config/` didn't exist yet; `CodableFileStore.save` creates it.
    @Test func savesCreateAMissingConfigDirectory() throws {
        let parent = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }

        let webmentions = parent.appendingPathComponent("webmentions", isDirectory: true)
        try WebmentionSentLog(sent: []).save(to: webmentions)
        #expect(FileManager.default.fileExists(
            atPath: webmentions.appendingPathComponent(WebmentionSentLog.filename).path))

        let routes = parent.appendingPathComponent("routes", isDirectory: true)
        try DeployedRoutesSnapshot.save(["/"], to: routes)
        #expect(DeployedRoutesSnapshot.load(from: routes) == ["/"])

        let dependencies = parent.appendingPathComponent("dependencies", isDirectory: true)
        try DependencyBaseline.save(["astro": "^5.0.0"], to: dependencies)
        #expect(DependencyBaseline.load(from: dependencies) == ["astro": "^5.0.0"])

        let scripts = parent.appendingPathComponent("scripts", isDirectory: true)
        try TemplateScriptsBaseline(files: ["scripts/a.ts": .init(baselineHash: "1")]).save(to: scripts)
        #expect(TemplateScriptsBaseline.load(from: scripts).files.count == 1)

        let migration = parent.appendingPathComponent("migration", isDirectory: true)
        try ExistingSiteMigrationPendingCommit(pendingPaths: ["a.md"]).save(to: migration)
        #expect(ExistingSiteMigrationPendingCommit.load(from: migration).pendingPaths == ["a.md"])
    }
}
