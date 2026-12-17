import Foundation
import Testing
@testable import AnglesiteCore

/// #2541: the `Config/` ledgers below moved from a hand-rolled `JSONEncoder` + atomic write onto
/// `CodableFileStore.json`, whose defaults (pretty-printed, sorted keys, ISO 8601 dates) match the
/// settings each of them already used. Each test writes a fixture with the type's pre-migration
/// encoder, copied verbatim, then checks that the migrated type still reads it and that saving the
/// same value again reproduces the fixture byte for byte — so no owner's existing file is
/// reformatted by the next save.
///
/// The ledgers wrap their entries in a private envelope struct, so each test encodes a local
/// mirror of that envelope (same property names) for the fixture.
@Suite("Config ledger byte compatibility (#2541)")
struct ConfigLedgerByteCompatibilityTests {
    /// A fresh, empty stand-in for a site's `Config/` directory.
    private func makeConfigDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigLedgerByteCompat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The encoder every ledger in this suite used before #2541.
    private func legacyEncoder(isoDates: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        if isoDates { encoder.dateEncodingStrategy = .iso8601 }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    /// Whole seconds, so the value survives an ISO 8601 round trip unchanged.
    private let firstDate = Date(timeIntervalSince1970: 1_765_000_000)
    private let secondDate = Date(timeIntervalSince1970: 1_765_086_400)

    @Test func importReport() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let plan = ImportPlan(counts: ["blog": 2, "pages": 1], imageCount: 1,
                              problems: [ImportProblem(sourceURL: "https://e.com/x", message: "m")],
                              skippedURLs: ["https://e.com/tag/x"], rungBreakdown: ["wp-rest": 3],
                              seeds: SiteConfigSeeds(siteName: "Site"))
        let report = ImportReport(
            plan: plan, writtenPaths: ["blog/1/index.md"], installedImagePaths: ["images/a.png"],
            redirects: [RedirectEntry(source: "/old", destination: "/blog/1/", code: 301)],
            writeProblems: [ImportProblem(sourceURL: "https://e.com/y", message: "n", kind: .imageNotCopied)])
        // Pre-#2541: `outputFormatting = [.prettyPrinted, .sortedKeys]`, no date strategy.
        let fixture = try legacyEncoder(isoDates: false).encode(report)
        let url = dir.appendingPathComponent(ImportReport.fileName)
        try fixture.write(to: url)

        let loaded = try ImportReport.load(from: dir)
        #expect(loaded == report)
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: url) == fixture)
    }

    @Test func importReportMissingFileStillThrows() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let error = #expect(throws: CocoaError.self) { try ImportReport.load(from: dir) }
        #expect(error?.code == .fileReadNoSuchFile)
    }

    /// Saving into a missing `Config/` still throws, as `Data.write` did, rather than recreating
    /// it (which would leave a stray package directory behind a moved or trashed site).
    @Test func importReportSaveWithoutConfigDirectoryStillThrows() throws {
        let parent = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let missing = parent.appendingPathComponent("Moved.anglesite/Config", isDirectory: true)
        let report = ImportReport(plan: ImportPlan(counts: [:], imageCount: 0, problems: [], skippedURLs: [],
                                                   rungBreakdown: [:], seeds: SiteConfigSeeds(siteName: "Site")),
                                  writtenPaths: [], installedImagePaths: [], redirects: [], writeProblems: [])
        #expect(throws: CocoaError.self) { try report.save(to: missing) }
        #expect(!FileManager.default.fileExists(atPath: parent.appendingPathComponent("Moved.anglesite").path))
    }

    @Test func standardSitePublishLog() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct LegacyEnvelope: Encodable {
            let publicationURI: String?
            let entries: [StandardSitePublishLog.Entry]
        }
        let entries = [
            StandardSitePublishLog.Entry(path: "/blog/hello/", uri: "at://did:plc:abc/site.standard.document/1",
                                         publishedAt: firstDate, lastPublishedAt: secondDate),
            StandardSitePublishLog.Entry(path: "/blog/again/", uri: "at://did:plc:abc/site.standard.document/2",
                                         publishedAt: secondDate, lastPublishedAt: secondDate),
        ]
        let publicationURI = "at://did:plc:abc/site.standard.publication/self"
        let fixture = try legacyEncoder(isoDates: true)
            .encode(LegacyEnvelope(publicationURI: publicationURI, entries: entries))
        try fixture.write(to: dir.appendingPathComponent(StandardSitePublishLog.filename))

        let loaded = try #require(StandardSitePublishLog.load(from: dir))
        #expect(loaded == StandardSitePublishLog(publicationURI: publicationURI, entries: entries))
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: dir.appendingPathComponent(StandardSitePublishLog.filename)) == fixture)
    }

    @Test func standardSiteGraphPublishLog() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct LegacyEnvelope: Encodable { let entries: [StandardSiteGraphPublishLog.Entry] }
        let entries = [
            StandardSiteGraphPublishLog.Entry(sourceFile: "src/content/blogroll/a.md",
                                              uri: "at://did:plc:abc/site.standard.graph.subscription/1",
                                              lastPublishedAt: firstDate),
        ]
        let fixture = try legacyEncoder(isoDates: true).encode(LegacyEnvelope(entries: entries))
        try fixture.write(to: dir.appendingPathComponent(StandardSiteGraphPublishLog.filename))

        let loaded = try #require(StandardSiteGraphPublishLog.load(from: dir))
        #expect(loaded == StandardSiteGraphPublishLog(entries: entries))
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: dir.appendingPathComponent(StandardSiteGraphPublishLog.filename)) == fixture)
    }

    @Test func posseSyndicationLog() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct LegacyEnvelope: Encodable { let entries: [POSSESyndicationLog.Entry] }
        let entries = [
            POSSESyndicationLog.Entry(
                sourceFile: "src/content/notes/a.md", canonicalURL: URL(string: "https://example.com/notes/a/")!,
                platform: "bluesky", syndicationURL: URL(string: "https://bsky.app/profile/x/post/1")!,
                postedAt: firstDate, backfeedSentAt: secondDate),
            POSSESyndicationLog.Entry(
                sourceFile: "src/content/notes/b.md", canonicalURL: URL(string: "https://example.com/notes/b/")!,
                platform: "mastodon", syndicationURL: URL(string: "https://mastodon.social/@x/2")!,
                postedAt: secondDate),
        ]
        let fixture = try legacyEncoder(isoDates: true).encode(LegacyEnvelope(entries: entries))
        try fixture.write(to: dir.appendingPathComponent(POSSESyndicationLog.filename))

        let loaded = try #require(POSSESyndicationLog.load(from: dir))
        #expect(loaded == POSSESyndicationLog(entries: entries))
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: dir.appendingPathComponent(POSSESyndicationLog.filename)) == fixture)
    }

    @Test func activityPubOutboxLedger() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct LegacyEnvelope: Encodable { let entries: [ActivityPubOutboxLedger.Entry] }
        let entries = [
            ActivityPubOutboxLedger.Entry(canonicalURL: "https://example.com/notes/a/",
                                          activityID: "https://example.com/ap/activities/1", syncedAt: firstDate),
            ActivityPubOutboxLedger.Entry(canonicalURL: "https://example.com/notes/b/",
                                          activityID: "https://example.com/ap/activities/2", syncedAt: secondDate),
        ]
        let fixture = try legacyEncoder(isoDates: true).encode(LegacyEnvelope(entries: entries))
        try fixture.write(to: dir.appendingPathComponent(ActivityPubOutboxLedger.filename))

        let loaded = try #require(ActivityPubOutboxLedger.load(from: dir))
        #expect(loaded == ActivityPubOutboxLedger(entries: entries))
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: dir.appendingPathComponent(ActivityPubOutboxLedger.filename)) == fixture)
    }

    @Test func communitiesLedger() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct LegacyEnvelope: Encodable { let communities: [JoinedCommunity] }
        let communities = [
            JoinedCommunity(actorID: URL(string: "https://lemmy.example/c/bikes")!,
                            outboxURL: URL(string: "https://lemmy.example/c/bikes/outbox")!,
                            handle: "bikes@lemmy.example", displayName: "Bikes", joinedAt: firstDate,
                            followActivityID: "https://example.com/ap/follows/1"),
            JoinedCommunity(actorID: URL(string: "https://lemmy.example/c/gardens")!, outboxURL: nil,
                            handle: nil, displayName: nil, joinedAt: secondDate, followActivityID: nil),
        ]
        let fixture = try legacyEncoder(isoDates: true).encode(LegacyEnvelope(communities: communities))
        try fixture.write(to: dir.appendingPathComponent(CommunitiesLedger.filename))

        let loaded = try #require(CommunitiesLedger.load(from: dir))
        #expect(loaded == CommunitiesLedger(communities: communities))
        try loaded.save(to: dir)
        #expect(try Data(contentsOf: dir.appendingPathComponent(CommunitiesLedger.filename)) == fixture)
    }

    @Test func actorProfileCache() throws {
        let dir = try makeConfigDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        struct LegacyEnvelope: Encodable { let profiles: [ActorProfile] }
        // Sorted by actor IRI, as `save(to:now:)` has always written them.
        let profiles = [
            ActorProfile(actor: URL(string: "https://a.example/users/ann")!, preferredUsername: "ann",
                         name: "Ann", iconURL: URL(string: "https://a.example/ann.png")!, fetchedAt: firstDate),
            ActorProfile(actor: URL(string: "https://b.example/users/bo")!, preferredUsername: nil,
                         name: nil, iconURL: nil, fetchedAt: secondDate),
        ]
        let fixture = try legacyEncoder(isoDates: true).encode(LegacyEnvelope(profiles: profiles))
        try fixture.write(to: dir.appendingPathComponent(ActorProfileCache.filename))

        let loaded = try #require(ActorProfileCache.load(from: dir))
        #expect(loaded == ActorProfileCache(profiles: profiles))
        // `now` inside both entries' time-to-live, so the save prunes nothing.
        try loaded.save(to: dir, now: secondDate)
        #expect(try Data(contentsOf: dir.appendingPathComponent(ActorProfileCache.filename)) == fixture)
    }
}
