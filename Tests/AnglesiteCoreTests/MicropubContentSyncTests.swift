// Tests/AnglesiteCoreTests/MicropubContentSyncTests.swift
import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

struct MicropubContentSyncTests {
    // MARK: - collectionAndSlug

    @Test("collectionAndSlug parses a two-segment collection URL")
    func collectionAndSlugParsesTwoSegments() {
        // Posts from before #2667 have no final slash.
        for url in ["https://me.example/notes/hello-abc123/", "https://me.example/notes/hello-abc123"] {
            let result = MicropubContentSync.collectionAndSlug(from: url)
            #expect(result?.collection == "notes")
            #expect(result?.slug == "hello-abc123")
        }
    }

    @Test("collectionAndSlug returns nil for the flat one-segment fallback URL")
    func collectionAndSlugNilForFlatURL() {
        #expect(MicropubContentSync.collectionAndSlug(from: "https://me.example/hello-abc123") == nil)
    }

    @Test("collectionAndSlug returns nil for a malformed URL")
    func collectionAndSlugNilForMalformedURL() {
        #expect(MicropubContentSync.collectionAndSlug(from: "not a url") == nil)
    }

    @Test("collectionAndSlug returns nil for a three-segment URL (a real, supported post's own path must never smuggle an extra segment past this guard)")
    func collectionAndSlugNilForThreeSegments() {
        #expect(MicropubContentSync.collectionAndSlug(from: "https://me.example/notes/a/b") == nil)
    }

    // MARK: - plainText

    @Test("plainText reads a bare string value")
    func plainTextReadsBareString() {
        #expect(MicropubContentSync.plainText(from: .string("hello")) == "hello")
    }

    @Test("plainText reads a rich-text object's value key")
    func plainTextReadsRichTextValue() {
        let value = JSONValue.object(["html": .string("<p>hi</p>"), "value": .string("hi")])
        #expect(MicropubContentSync.plainText(from: value) == "hi")
    }

    @Test("plainText returns nil for an unsupported shape")
    func plainTextNilForUnsupportedShape() {
        #expect(MicropubContentSync.plainText(from: .bool(true)) == nil)
        #expect(MicropubContentSync.plainText(from: nil) == nil)
    }

    // MARK: - fieldValue

    @Test("fieldValue returns an empty records value for an objectArray field (no mf2 mapping exists for it)")
    func fieldValueObjectArrayIsEmptyRecords() {
        let field = ContentTypeField("experience", .objectArray(fields: [
            ContentTypeField("title", .string, required: true),
        ]))
        let result = MicropubContentSync.fieldValue(for: field, rawProperty: "experience", properties: [:])
        #expect(result == .records([]))
    }

    @Test("fieldValue accepts an .enum value that matches the vocabulary exactly")
    func fieldValueAcceptsValidEnumValue() {
        let field = ContentTypeField("rsvp", .enum(cases: ["yes", "no", "maybe", "interested"]))
        let properties: [String: [JSONValue]] = ["rsvp": [.string("yes")]]
        #expect(MicropubContentSync.fieldValue(for: field, rawProperty: "rsvp", properties: properties) == .text("yes"))
    }

    @Test(
        "fieldValue rejects an .enum value outside the vocabulary (wrong case or unknown value), returning nil instead of writing invalid frontmatter",
        arguments: ["Yes", "going", ""]
    )
    func fieldValueRejectsInvalidEnumValue(sent: String) {
        let field = ContentTypeField("rsvp", .enum(cases: ["yes", "no", "maybe", "interested"]))
        let properties: [String: [JSONValue]] = ["rsvp": [.string(sent)]]
        #expect(MicropubContentSync.fieldValue(for: field, rawProperty: "rsvp", properties: properties) == nil)
    }

    // MARK: - values(for:properties:updatedAt:slug:)

    private static let anUpdatedAt = 1_753_300_000

    @Test("values builds a note's fields from raw mf2 properties")
    func valuesBuildsNoteFields() throws {
        let note = ContentTypeRegistry.note
        let properties: [String: [JSONValue]] = [
            "content": [.string("Hello world")],
            "published": [.string("2026-07-24T12:00:00Z")],
            "category": [.string("indieweb"), .string("test")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: note, properties: properties, updatedAt: Self.anUpdatedAt, slug: "hello"))
        #expect(values["body"] == .text("Hello world"))
        #expect(values["tags"] == .list(["indieweb", "test"]))
        guard case .date(let date) = values["publishDate"] else {
            Issue.record("expected publishDate to decode as a date")
            return
        }
        #expect(date?.timeIntervalSince1970 == 1_784_894_400)
    }

    @Test("values derives draft from the post-status extension property, not a raw field")
    func valuesDerivesDraftFromPostStatus() throws {
        let note = ContentTypeRegistry.note
        let properties: [String: [JSONValue]] = [
            "content": [.string("Hello")],
            "published": [.string("2026-07-24T12:00:00Z")],
            "post-status": [.string("draft")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: note, properties: properties, updatedAt: Self.anUpdatedAt, slug: "hello"))
        #expect(values["draft"] == .flag(true))
    }

    @Test("values defaults draft to false when post-status is absent (published)")
    func valuesDefaultsDraftToFalse() throws {
        let note = ContentTypeRegistry.note
        let properties: [String: [JSONValue]] = [
            "content": [.string("Hello")],
            "published": [.string("2026-07-24T12:00:00Z")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: note, properties: properties, updatedAt: Self.anUpdatedAt, slug: "hello"))
        #expect(values["draft"] == .flag(false))
    }

    @Test("values returns nil when a required field has no matching mf2 property")
    func valuesNilWhenRequiredFieldMissing() {
        let note = ContentTypeRegistry.note
        // "body" (e-content, required) is missing.
        let properties: [String: [JSONValue]] = ["published": [.string("2026-07-24T12:00:00Z")]]
        #expect(MicropubContentSync.values(
            for: note, properties: properties, updatedAt: Self.anUpdatedAt, slug: "hello") == nil)
    }

    @Test("values requires all photo values to resolve album's imageArray, or fails")
    func valuesRequiresAlbumImages() {
        let album = ContentTypeRegistry.album
        let properties: [String: [JSONValue]] = [
            "name": [.string("Trip")],
            "published": [.string("2026-07-24T12:00:00Z")],
        ]
        // "images" (u-photo, required imageArray) has no matching values at all.
        #expect(MicropubContentSync.values(
            for: album, properties: properties, updatedAt: Self.anUpdatedAt, slug: "trip") == nil)
    }

    // MARK: - values: Fix 1 — `published` fallback to `updatedAt`

    @Test("values falls back to updatedAt for publishDate when the client sends no published property at all")
    func valuesFallsBackToUpdatedAtForPublishDate() throws {
        let note = ContentTypeRegistry.note
        // The micropub.rocks conformance shape: h=entry&content=... with no dates whatsoever.
        let properties: [String: [JSONValue]] = ["content": [.string("Hello world")]]
        let values = try #require(MicropubContentSync.values(
            for: note, properties: properties, updatedAt: 1_753_300_000, slug: "hello"))
        #expect(values["body"] == .text("Hello world"))
        guard case .date(let date) = values["publishDate"] else {
            Issue.record("expected publishDate to fall back to a decoded date")
            return
        }
        #expect(date?.timeIntervalSince1970 == 1_753_300_000)
    }

    // MARK: - values: Fix 2 — `{html: "..."}` rich-text objects with no `value` key

    @Test("values reads body from a rich-text content object with only an html key (no value key)")
    func valuesReadsBodyFromHTMLOnlyContentObject() throws {
        let note = ContentTypeRegistry.note
        let properties: [String: [JSONValue]] = [
            "content": [.object(["html": .string("<p>Hello</p>")])],
            "published": [.string("2026-07-24T12:00:00Z")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: note, properties: properties, updatedAt: Self.anUpdatedAt, slug: "hello"))
        #expect(values["body"] == .text("<p>Hello</p>"))
    }

    // MARK: - values: Fix 5 — numeric mf2 properties and h-review's nested `item`

    @Test("values resolves rating when sent as a genuine JSON number, not a string")
    func valuesResolvesNumericRating() throws {
        let review = ContentTypeRegistry.review
        let properties: [String: [JSONValue]] = [
            "item": [.string("A Book")],
            "rating": [.int(4)],
            "published": [.string("2026-07-24T12:00:00Z")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: review, properties: properties, updatedAt: Self.anUpdatedAt, slug: "a-book-review"))
        #expect(values["rating"] == .number(4))
    }

    @Test("values resolves itemReviewed from a nested h-item mf2 object")
    func valuesResolvesNestedItemReviewed() throws {
        let review = ContentTypeRegistry.review
        let nestedItem = JSONValue.object([
            "type": .array([.string("h-item")]),
            "properties": .object(["name": .array([.string("A Book")])]),
        ])
        let properties: [String: [JSONValue]] = [
            "item": [nestedItem],
            "rating": [.string("4")],
            "published": [.string("2026-07-24T12:00:00Z")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: review, properties: properties, updatedAt: Self.anUpdatedAt, slug: "a-book-review"))
        #expect(values["itemReviewed"] == .text("A Book"))
    }

    @Test("values resolves checkin's location from the nested h-card under the sibling checkin property")
    func valuesResolvesCheckinLocationFromNestedHCard() throws {
        let descriptor = try #require(ContentTypeRegistry.default.descriptor(id: "checkin"))
        let properties: [String: [JSONValue]] = [
            "checkin": [.object(["type": .array([.string("h-card")]), "properties": .object(["name": .array([.string("The Coffee Shop")])])])],
            "content": [.string("Great espresso.")],
        ]
        let values = try #require(MicropubContentSync.values(for: descriptor, properties: properties, updatedAt: 1_750_000_000, slug: "coffee"))
        #expect(values["location"] == .text("The Coffee Shop"))
    }

    // MARK: - values: Fix 6 — slug-derived title fallback for a title-like required field

    @Test("values falls back to a slug-derived title for an album with no name property")
    func valuesFallsBackToSlugDerivedTitleForAlbum() throws {
        let album = ContentTypeRegistry.album
        let properties: [String: [JSONValue]] = [
            "photo": [.string("https://example.com/a.jpg"), .string("https://example.com/b.jpg")],
            "published": [.string("2026-07-24T12:00:00Z")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: album, properties: properties, updatedAt: Self.anUpdatedAt, slug: "my-trip-2026"))
        #expect(values["title"] == .text("My Trip 2026"))
        #expect(values["images"] == .list(["https://example.com/a.jpg", "https://example.com/b.jpg"]))
    }

    // MARK: - values: Fix 7 — an unresolvable optional date/url field is omitted, not blanked

    @Test("values omits an unresolved optional datetime field instead of writing an invalid blank scalar")
    func valuesOmitsUnresolvedOptionalDatetime() throws {
        let article = ContentTypeRegistry.article
        let properties: [String: [JSONValue]] = [
            "name": [.string("My Announcement")],
            "content": [.string("Today I'm launching something new")],
            "published": [.string("2026-07-24T12:00:00Z")],
            // No "updated" property at all — `updated` (optional dt-updated) can't resolve.
        ]
        let values = try #require(MicropubContentSync.values(
            for: article, properties: properties, updatedAt: Self.anUpdatedAt, slug: "my-announcement"))
        #expect(values["updated"] == nil)
        // A cleared optional stringArray (tags) is fine to default to an empty list, unlike date/url.
        #expect(values["tags"] == .list([]))
    }

    // No built-in content type currently has an optional `.number` field (only `review.rating`,
    // which is required), so this is defensive/latent rather than reachable through the real
    // registry — exercise it against a synthetic descriptor instead of `ContentTypeRegistry`.
    @Test("values omits an unresolved optional number field instead of writing an invalid blank scalar")
    func valuesOmitsUnresolvedOptionalNumber() throws {
        let descriptor = ContentTypeDescriptor(
            id: "syntheticScore",
            displayName: "Synthetic Score",
            storage: .collection("scores"),
            fields: [
                ContentTypeField("title", .string, required: true),
                ContentTypeField("score", .number, required: false),
            ],
            projections: ContentTypeProjections(
                microformat: "h-entry",
                microformatProperties: ["title": "p-name"],
                schemaType: nil))
        let properties: [String: [JSONValue]] = [
            "name": [.string("Synthetic Post")],
            // No "score" property at all — the optional `.number` field can't resolve.
        ]
        let values = try #require(MicropubContentSync.values(
            for: descriptor, properties: properties, updatedAt: Self.anUpdatedAt, slug: "synthetic-post"))
        #expect(values["score"] == nil)
    }

    // MARK: - values: Fix 8 — every built-in collection type resolves end-to-end

    @Test("values resolves a realistic payload for every built-in collection type", arguments: [
        "note", "article", "photo", "album", "bookmark", "reply", "like", "event", "review",
    ])
    func valuesResolvesEveryCollectionType(id: String) throws {
        let descriptor = try #require(ContentTypeRegistry.default.descriptor(id: id))
        let properties = Self.samplePayload(for: id)
        let values = try #require(MicropubContentSync.values(
            for: descriptor, properties: properties, updatedAt: Self.anUpdatedAt, slug: "sample-slug"))
        for field in descriptor.fields where field.required {
            #expect(values[field.name] != nil, "expected \(id)'s required field \(field.name) to resolve")
        }
    }

    /// A plausible, complete mf2 properties payload for one built-in collection type, keyed by
    /// each field's raw (prefix-stripped) mf2 property name.
    private static func samplePayload(for id: String) -> [String: [JSONValue]] {
        let published: [JSONValue] = [.string("2026-07-24T12:00:00Z")]
        switch id {
        case "note":
            return ["content": [.string("Hello world")], "published": published]
        case "article":
            return [
                "name": [.string("My Announcement")],
                "content": [.string("Today I'm launching something new")],
                "published": published,
            ]
        case "photo":
            return ["photo": [.string("https://example.com/a.jpg")], "published": published]
        case "album":
            return [
                "name": [.string("Trip")],
                "photo": [.string("https://example.com/a.jpg"), .string("https://example.com/b.jpg")],
                "published": published,
            ]
        case "bookmark":
            return ["bookmark-of": [.string("https://example.com/article")], "published": published]
        case "reply":
            return ["in-reply-to": [.string("https://example.com/post")], "content": [.string("Agreed!")], "published": published]
        case "like":
            return ["like-of": [.string("https://example.com/post")], "published": published]
        case "event":
            return ["name": [.string("Meetup")], "start": published]
        case "review":
            return ["item": [.string("A Book")], "rating": [.int(5)], "published": published]
        default:
            return [:]
        }
    }

    // MARK: - resolve

    @Test("resolve maps a post to its descriptor via the URL's collection segment")
    func resolveMapsPostToDescriptor() throws {
        let post = MicropubPostD1Client.Post(
            url: "https://me.example/notes/hello-abc123", type: "h-entry",
            properties: ["content": [.string("Hello")], "published": [.string("2026-07-24T12:00:00Z")]],
            deleted: false, updatedAt: 1_753_300_000)
        let resolved = try #require(MicropubContentSync.resolve(post: post))
        #expect(resolved.collection == "notes")
        #expect(resolved.descriptor.id == "note")
        #expect(resolved.url == post.url)
        #expect(resolved.updatedAt == 1_753_300_000)
    }

    @Test("resolve returns nil for the flat fallback URL (no collection segment)")
    func resolveNilForFlatURL() {
        let post = MicropubPostD1Client.Post(
            url: "https://me.example/hello-abc123", type: "h-card",
            properties: ["name": [.string("Jane")]], deleted: false, updatedAt: 1_753_300_000)
        #expect(MicropubContentSync.resolve(post: post) == nil)
    }

    @Test("resolve returns nil when the URL's collection has no registered content type")
    func resolveNilForUnknownCollection() {
        let post = MicropubPostD1Client.Post(
            url: "https://me.example/mystery/abc123", type: "h-entry",
            properties: ["content": [.string("hi")]], deleted: false, updatedAt: 1_753_300_000)
        #expect(MicropubContentSync.resolve(post: post) == nil)
    }
}

// MARK: - pullAndCommit / pullAndCommitIfConfigured
// Serialized for the same reason as ReceivedInteractionSyncTests: real `git` subprocesses trip a
// rare CI heap-corruption crash when run concurrently with the rest of the subprocess-heavy suite.
extension MicropubContentSyncTests {
    private static func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://api.cloudflare.com/")!, statusCode: status,
                         httpVersion: nil, headerFields: nil)!
    }

    private static func d1Body(_ rowsJSON: String) -> Data {
        Data("""
        {"success": true, "result": [{"success": true, "results": [\(rowsJSON)]}]}
        """.utf8)
    }

    @Test("pullAndCommit resolves and commits every recognized live post")
    func pullAndCommitResolvesAndCommits() async throws {
        let (siteDirectory, _) = try Self.makeThrowawaySite()
        defer { try? FileManager.default.removeItem(at: siteDirectory.deletingLastPathComponent()) }
        let configDirectory = siteDirectory.deletingLastPathComponent().appendingPathComponent("Config")

        let body = Self.d1Body("""
        {"url": "https://me.example/notes/hello-abc123", "type": "h-entry",
         "properties": "{\\"content\\":[\\"Hello\\"],\\"published\\":[\\"2026-07-24T12:00:00Z\\"]}",
         "deleted": 0, "updated_at": 1753300000}
        """)
        let client = MicropubPostD1Client(
            accountID: "acct1", databaseID: "db1", apiToken: "token", transport: { _ in (body, Self.response(200)) })

        let count = await MicropubContentSync.pullAndCommit(
            client: client, siteDirectory: siteDirectory, configDirectory: configDirectory)
        #expect(count == 1)
        #expect(FileManager.default.fileExists(
            atPath: siteDirectory.appendingPathComponent("src/content/notes/hello-abc123.md").path))
    }

    private static func visibilityClient(_ properties: String) -> MicropubPostD1Client {
        let body = d1Body("""
        {"url": "https://me.example/notes/hello-abc123", "type": "h-entry",
         "properties": "{\\"content\\":[\\"Hello\\"],\\"published\\":[\\"2026-07-24T12:00:00Z\\"]\(properties)}",
         "deleted": 0, "updated_at": 1753300000}
        """)
        return MicropubPostD1Client(
            accountID: "acct1", databaseID: "db1", apiToken: "token", transport: { _ in (body, response(200)) })
    }

    @Test("pullAndCommit never writes a post that isn't for everyone into the site's files",
          arguments: ["contacts", "private", "unlisted", "something-new"])
    func pullAndCommitLeavesOutRestrictedPosts(visibility: String) async throws {
        let (siteDirectory, _) = try Self.makeThrowawaySite()
        defer { try? FileManager.default.removeItem(at: siteDirectory.deletingLastPathComponent()) }
        let configDirectory = siteDirectory.deletingLastPathComponent().appendingPathComponent("Config")
        let file = siteDirectory.appendingPathComponent("src/content/notes/hello-abc123.md").path

        let restricted = Self.visibilityClient(",\\\"visibility\\\":[\\\"\(visibility)\\\"]")
        _ = await MicropubContentSync.pullAndCommit(
            client: restricted, siteDirectory: siteDirectory, configDirectory: configDirectory)
        #expect(!FileManager.default.fileExists(atPath: file))

        // The same post while it was public has a file, and loses it when its owner limits it.
        _ = await MicropubContentSync.pullAndCommit(
            client: Self.visibilityClient(",\\\"visibility\\\":[\\\"public\\\"]"),
            siteDirectory: siteDirectory, configDirectory: configDirectory)
        #expect(FileManager.default.fileExists(atPath: file))
        _ = await MicropubContentSync.pullAndCommit(
            client: restricted, siteDirectory: siteDirectory, configDirectory: configDirectory)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test("pullAndCommit writes a public draft as a draft file, and leaves out one for contacts")
    func pullAndCommitWritesPublicDrafts() async throws {
        let (siteDirectory, _) = try Self.makeThrowawaySite()
        defer { try? FileManager.default.removeItem(at: siteDirectory.deletingLastPathComponent()) }
        let configDirectory = siteDirectory.deletingLastPathComponent().appendingPathComponent("Config")
        let file = siteDirectory.appendingPathComponent("src/content/notes/hello-abc123.md")
        let draft = ",\\\"post-status\\\":[\\\"draft\\\"]"

        _ = await MicropubContentSync.pullAndCommit(
            client: Self.visibilityClient(draft + ",\\\"visibility\\\":[\\\"contacts\\\"]"),
            siteDirectory: siteDirectory, configDirectory: configDirectory)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        _ = await MicropubContentSync.pullAndCommit(
            client: Self.visibilityClient(draft), siteDirectory: siteDirectory, configDirectory: configDirectory)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("draft: true"))
    }

    /// A site whose own schema for events has no `draft` and refuses other keys.
    private static func eventsClient(_ status: String) -> MicropubPostD1Client {
        let body = d1Body("""
        {"url": "https://me.example/events/open-day/", "type": "h-event",
         "properties": "{\\"name\\":[\\"Open day\\"],\\"start\\":[\\"2026-07-24T12:00:00Z\\"]\(status)}",
         "deleted": 0, "updated_at": 1753300000}
        """)
        return MicropubPostD1Client(
            accountID: "acct1", databaseID: "db1", apiToken: "token", transport: { _ in (body, response(200)) })
    }

    @Test("pullAndCommit writes no draft line where the site's events refuse one, and leaves out a draft event")
    func pullAndCommitOnASiteWithoutEventDrafts() async throws {
        let (siteDirectory, _) = try Self.makeThrowawaySite()
        defer { try? FileManager.default.removeItem(at: siteDirectory.deletingLastPathComponent()) }
        let configDirectory = siteDirectory.deletingLastPathComponent().appendingPathComponent("Config")
        let file = siteDirectory.appendingPathComponent("src/content/events/open-day.md")
        let config = siteDirectory.appendingPathComponent("src/content.config.ts")
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
            import { defineCollection, z } from "astro:content";
            import { glob } from "astro/loaders";

            const events = defineCollection({
              loader: glob({ pattern: "**/*.md", base: "./src/content/events" }),
              schema: z.object({
                name: z.string(),
                start: z.coerce.date(),
              }).strict(),
            });

            export const collections = { events };

            """.write(to: config, atomically: true, encoding: .utf8)

        _ = await MicropubContentSync.pullAndCommit(
            client: Self.eventsClient(",\\\"post-status\\\":[\\\"draft\\\"]"),
            siteDirectory: siteDirectory, configDirectory: configDirectory)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        _ = await MicropubContentSync.pullAndCommit(
            client: Self.eventsClient(""), siteDirectory: siteDirectory, configDirectory: configDirectory)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("Open day"))
        #expect(!text.contains("draft"))
    }

    @Test("pullAndCommit returns 0 without touching git when the D1 query fails")
    func pullAndCommitD1FailureIsNoOp() async {
        let client = MicropubPostD1Client(
            accountID: "acct1", databaseID: "db1", apiToken: "token", transport: { _ in (Data(), Self.response(500)) })
        let count = await MicropubContentSync.pullAndCommit(
            client: client, siteDirectory: URL(fileURLWithPath: "/nonexistent"),
            configDirectory: URL(fileURLWithPath: "/nonexistent"))
        #expect(count == 0)
    }

    @Test("pullAndCommitIfConfigured no-ops when the site has no provisioned D1 database")
    func noOpsWithoutD1Database() async {
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("micropub-sync-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: configDir) }

        let count = await MicropubContentSync.pullAndCommitIfConfigured(
            siteDirectory: URL(fileURLWithPath: "/nonexistent"),
            configDirectory: configDir,
            secretStore: InMemorySecretStore(token: "unused"),
            transport: { _ in
                Issue.record("transport must not be called with no provisioned D1 database")
                struct UnexpectedNetworkCall: Error {}
                throw UnexpectedNetworkCall()
            })
        #expect(count == 0)
    }

    @Test("pullAndCommitIfConfigured resolves the account id, queries D1, and commits")
    func resolvesAccountAndCommits() async throws {
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("micropub-sync-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: configDir) }
        try await SiteConfigStore(configDirectory: configDir).save(
            SiteSettings(provisionedWorkerResources: .init(d1DatabaseID: "db1")))

        let (siteDirectory, _) = try Self.makeThrowawaySite()
        defer { try? FileManager.default.removeItem(at: siteDirectory.deletingLastPathComponent()) }

        let accountsBody = Data("""
        {"success": true, "result": [{"id": "acct1"}]}
        """.utf8)
        let body = Self.d1Body("""
        {"url": "https://me.example/notes/hello-abc123", "type": "h-entry",
         "properties": "{\\"content\\":[\\"Hello\\"],\\"published\\":[\\"2026-07-24T12:00:00Z\\"]}",
         "deleted": 0, "updated_at": 1753300000}
        """)

        let count = await MicropubContentSync.pullAndCommitIfConfigured(
            siteDirectory: siteDirectory,
            configDirectory: configDir,
            secretStore: InMemorySecretStore(token: "token"),
            transport: { request in
                if request.url!.path.hasSuffix("/accounts") { return (accountsBody, Self.response(200)) }
                if request.url!.path.contains("/d1/database/db1/query") { return (body, Self.response(200)) }
                return (Data(), Self.response(404))
            })
        #expect(count == 1)
        #expect(FileManager.default.fileExists(
            atPath: siteDirectory.appendingPathComponent("src/content/notes/hello-abc123.md").path))
    }

    /// A throwaway `.anglesite`-style package: `Source/` (a git repo) beside `Config/`. Mirrors
    /// `MicropubContentCommitterTests.makeThrowawaySite`.
    private static func makeThrowawaySite() throws -> (siteDirectory: URL, configDirectory: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("micropub-sync-test-\(UUID().uuidString)", isDirectory: true)
        let siteDirectory = root.appendingPathComponent("Source", isDirectory: true)
        let configDirectory = root.appendingPathComponent("Config", isDirectory: true)
        try fm.createDirectory(at: siteDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try "placeholder\n".write(to: siteDirectory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        func git(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = siteDirectory
            p.environment = ProcessInfo.processInfo.environment.merging([
                "GIT_AUTHOR_NAME": "test", "GIT_AUTHOR_EMAIL": "test@anglesite.test",
                "GIT_COMMITTER_NAME": "test", "GIT_COMMITTER_EMAIL": "test@anglesite.test",
            ]) { _, new in new }
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                struct GitFailed: Error {}
                throw GitFailed()
            }
        }
        try git(["init", "-q"])
        try git(["config", "user.email", "test@anglesite.test"])
        try git(["config", "user.name", "test"])
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", "initial"])
        return (siteDirectory, configDirectory)
    }

    @Test("values leaves typography out, so a sync never overwrites an owner's opt-out (#2566)")
    func valuesOmitsTypography() throws {
        let note = ContentTypeRegistry.note
        let properties: [String: [JSONValue]] = [
            "content": [.string("Hello")],
            "published": [.string("2026-07-24T12:00:00Z")],
        ]
        let values = try #require(MicropubContentSync.values(
            for: note, properties: properties, updatedAt: Self.anUpdatedAt, slug: "hello"))
        #expect(values["typography"] == nil)

        let onDisk = "---\npublishDate: 2026-07-24T12:00:00.000Z\ntypography: false\n---\n\nOld.\n"
        let written = TypedContentEditor.write(values, into: onDisk, descriptor: note)
        #expect(written.contains("typography: false\n"))
    }
}
