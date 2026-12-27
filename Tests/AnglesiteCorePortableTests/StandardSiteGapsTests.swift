// Standard.site records for EmDash articles, verification links on the first publish, and the
// publication's theme colors.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

/// The owner's PDS and the site itself, in one stub.
private actor AtmosphereStub {
    private(set) var requests: [URLRequest] = []
    var did = "did:plc:owner"
    var signInStatus = 200
    /// The status for each document `putRecord`, in order; 200 once they run out.
    var documentStatuses: [Int] = []
    /// The status for each `deleteRecord`, in order; 200 once they run out.
    var deleteStatuses: [Int] = []
    /// The listing's pages by cursor (`""` is the first), and the status they answer with.
    var pages: [String: String] = [:]
    var listingStatus = 200
    /// The host the listing answers from, when it isn't the one asked.
    var listingHost: String?

    func set(did: String) { self.did = did }
    func set(signInStatus: Int) { self.signInStatus = signInStatus }
    func set(documentStatuses: [Int]) { self.documentStatuses = documentStatuses }
    func set(deleteStatuses: [Int]) { self.deleteStatuses = deleteStatuses }
    func set(pages: [String: String]) { self.pages = pages }
    func set(listingStatus: Int) { self.listingStatus = listingStatus }
    func set(listingHost: String?) { self.listingHost = listingHost }

    func pds(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        switch url.path {
        case "/xrpc/com.atproto.server.createSession":
            return try answer(#"{"accessJwt":"jwt","did":"\#(did)"}"#, url: url, status: signInStatus)
        case "/xrpc/com.atproto.repo.putRecord":
            let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            let collection = try #require(body["collection"] as? String)
            let rkey = try #require(body["rkey"] as? String)
            let isDocument = collection == "site.standard.document"
            let status = isDocument && !documentStatuses.isEmpty ? documentStatuses.removeFirst() : 200
            return try answer(#"{"uri":"at://\#(did)/\#(collection)/\#(rkey)","cid":"bafycid"}"#, url: url, status: status)
        case "/xrpc/com.atproto.repo.deleteRecord":
            return try answer("{}", url: url, status: deleteStatuses.isEmpty ? 200 : deleteStatuses.removeFirst())
        default:
            return try answer("{}", url: url)
        }
    }

    func site(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let cursor = query.first { $0.name == "cursor" }?.value ?? ""
        var answered = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        if let listingHost { answered.host = listingHost }
        return try answer(pages[cursor] ?? "{}", url: try #require(answered.url), status: listingStatus)
    }

    private func answer(_ body: String, url: URL, status: Int = 200) throws -> (Data, HTTPURLResponse) {
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }

    func count(_ method: String) -> Int { requests.count { $0.url?.lastPathComponent == method } }

    /// The records written to `collection`, in order. `nonisolated`, because `[String: Any]` is not
    /// `Sendable` and so can't leave the actor.
    nonisolated func records(_ collection: String) async -> [[String: Any]] {
        var records: [[String: Any]] = []
        for request in await requests where request.url?.lastPathComponent == "com.atproto.repo.putRecord" {
            guard let data = request.httpBody else { continue }
            guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            guard body["collection"] as? String == collection else { continue }
            guard let record = body["record"] as? [String: Any] else { continue }
            records.append(record)
        }
        return records
    }

    /// Every record that was written or deleted, in order: `put publication/<key>`.
    func writes() -> [String] {
        requests.compactMap { request in
            guard let method = request.url?.lastPathComponent, method.hasSuffix("putRecord") || method.hasSuffix("deleteRecord"),
                  let data = request.httpBody,
                  let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let collection = body["collection"] as? String, let key = body["rkey"] as? String else { return nil }
            let verb = method.hasSuffix("putRecord") ? "put" : "delete"
            return "\(verb) \(collection.replacing("site.standard.", with: ""))/\(key)"
        }
    }
    func forgetRequests() { requests = [] }

    nonisolated func paths() async -> [String] { await records("site.standard.document").compactMap { $0["path"] as? String } }
}

private func article(_ slug: String, title: String = "Council vote", text: String = "They voted.") -> String {
    #"{"path":"/articles/\#(slug)/","title":"\#(title)","description":"How they voted","tags":["Politics"],"#
        + #""publishedAt":"2026-10-01T09:00:00.000Z","updatedAt":"2026-10-02T10:00:00.000Z","textContent":"\#(text)"}"#
}

private func listing(_ articles: [String], next: String? = nil) -> String {
    let nextField = next.map { #","next":"\#($0)""# } ?? ""
    return #"{"version":1,"articles":[\#(articles.joined(separator: ","))]\#(nextField)}"#
}

/// A real package, because the site's kind is read from its marker.
private struct Site {
    let root: URL
    let source: URL
    let config: URL
    let stub = AtmosphereStub()
    let logCenter = LogCenter()

    init(kind: AnglesitePackage.SiteKind, siteConfig: String = "SITE_NAME=News\nSITE_URL=https://news.example\n") throws {
        root = try makeTempDir(prefix: "standard-site-gaps")
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: kind)
        source = package.sourceURL
        config = package.configURL
        try write(siteConfig, to: ".site-config")
    }

    func write(_ text: String, to path: String) throws {
        let url = source.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func siteConfigValue(_ key: String) throws -> String? {
        let text = try String(contentsOf: source.appendingPathComponent(".site-config"), encoding: .utf8)
        return SiteConfigFile.value(forKey: key, in: text)
    }

    func command(account: String? = "owner.test") throws -> StandardSitePublishCommand {
        let pdsURL = try #require(URL(string: "https://pds.example"))
        let bluesky = account.map { POSSECredentials.Bluesky(pdsURL: pdsURL, identifier: $0, appPassword: "secret") }
        return StandardSitePublishCommand(
            credentials: { _, _ in POSSECredentials(bluesky: bluesky) },
            transport: { [stub] in try await stub.pds($0) },
            articleTransport: { [stub] in try await stub.site($0) },
            logCenter: logCenter,
            now: { Date(timeIntervalSince1970: 1_798_000_000) })
    }

    func publish(_ command: StandardSitePublishCommand) async {
        await command.publish(siteID: "site-1", siteDirectory: source, configDirectory: config)
    }

    func prepare(_ command: StandardSitePublishCommand) async {
        await command.prepareIdentity(siteID: "site-1", siteDirectory: source, configDirectory: config)
    }

    func logged(_ text: String) async -> Bool {
        await logCenter.snapshot().contains { $0.text.contains(text) }
    }
}

@Suite("Standard.site records for EmDash articles")
struct StandardSiteEmDashArticleTests {
    @Test("every article on every page of the listing gets a record")
    func publishesArticles() async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        await site.stub.set(pages: ["": listing([article("one")], next: "a+b/c="), "a+b/c=": listing([article("two")])])

        await site.publish(try site.command())

        #expect(await site.stub.paths() == ["/articles/one/", "/articles/two/"])
        let record = try #require(await site.stub.records("site.standard.document").first)
        #expect(record["title"] as? String == "Council vote")
        #expect(record["description"] as? String == "How they voted")
        #expect(record["tags"] as? [String] == ["Politics"])
        #expect(record["textContent"] as? String == "They voted.")
        #expect(record["publishedAt"] as? String == "2026-10-01T09:00:00Z")
        #expect(record["updatedAt"] as? String == "2026-10-02T10:00:00Z")
        let ledger = try #require(StandardSitePublishLog.load(from: site.config))
        #expect(ledger.entries.map(\.path) == ["/articles/one/", "/articles/two/"])
    }

    @Test("an unchanged article isn't written again, an edited one is, and an unpublished one is taken down")
    func convergesOnTheNextPublish() async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.stub.set(pages: ["": listing([article("edited"), article("gone"), article("same")])])
        await site.publish(command)

        await site.stub.set(pages: ["": listing([article("edited", text: "They voted again."), article("same")])])
        await site.publish(command)

        #expect(await site.stub.paths() == ["/articles/edited/", "/articles/gone/", "/articles/same/", "/articles/edited/"])
        #expect(await site.stub.count("com.atproto.repo.deleteRecord") == 1)
        #expect(await site.logged("done — published 0, updated 1, unpublished 1, failed 0, unchanged 1"))
        let ledger = try #require(StandardSitePublishLog.load(from: site.config))
        #expect(Set(ledger.entries.map(\.path)) == ["/articles/edited/", "/articles/same/"])
    }

    @Test("another Bluesky account gets every article, changed or not")
    func anotherAccount() async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        await site.stub.set(pages: ["": listing([article("one")])])
        await site.publish(try site.command())
        await site.stub.set(did: "did:plc:other")
        await site.publish(try site.command(account: "other.test"))
        #expect(await site.stub.paths() == ["/articles/one/", "/articles/one/"])
    }

    @Test("articles that can't be read leave every record as it is", arguments: [
        "missing", "withheld", "notJSON", "newerVersion", "brokenSecondPage", "endless", "anotherSite",
    ])
    func unreadableListingChangesNothing(problem: String) async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.stub.set(pages: ["": listing([article("one"), article("two")])])
        await site.publish(command)
        let before = try #require(StandardSitePublishLog.load(from: site.config))

        switch problem {
        case "missing": await site.stub.set(listingStatus: 404)
        case "withheld": await site.stub.set(listingStatus: 503)
        case "notJSON": await site.stub.set(pages: ["": "<!doctype html>"])
        case "newerVersion": await site.stub.set(pages: ["": #"{"version":2,"articles":[]}"#])
        case "brokenSecondPage": await site.stub.set(pages: ["": listing([article("one")], next: "x"), "x": "oops"])
        case "endless": await site.stub.set(pages: ["": listing([], next: "x"), "x": listing([], next: "x")])
        default: await site.stub.set(listingHost: "elsewhere.example")
        }
        await site.publish(command)

        #expect(await site.stub.count("com.atproto.repo.deleteRecord") == 0)
        #expect(await site.stub.paths().count == 2)
        #expect(StandardSitePublishLog.load(from: site.config)?.entries == before.entries)
        #expect(await site.logged("couldn't read the site's articles"))
    }

    @Test("a site that answers from its www name is still the same site")
    func wwwRedirect() async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        await site.stub.set(listingHost: "www.news.example")
        await site.stub.set(pages: ["": listing([article("one")])])
        await site.publish(try site.command())
        #expect(await site.stub.paths() == ["/articles/one/"])
    }

    @Test("a package whose kind can't be read keeps its records")
    func unreadableKind() async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.stub.set(pages: ["": listing([article("one")])])
        await site.publish(command)
        try FileManager.default.removeItem(at: site.source.deletingLastPathComponent().appendingPathComponent("Info.plist"))
        await site.publish(command)
        #expect(await site.stub.count("com.atproto.repo.deleteRecord") == 0)
        #expect(await site.logged("couldn't confirm where the site keeps its posts"))
    }

    @Test("a rate limit ends the pass, and the next publish writes the rest")
    func rateLimit() async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.stub.set(pages: ["": listing([article("a"), article("b"), article("c")])])
        await site.stub.set(documentStatuses: [200, 429])
        await site.publish(command)
        #expect(await site.stub.paths() == ["/articles/a/", "/articles/b/"])
        #expect(StandardSitePublishLog.load(from: site.config)?.entries.map(\.path) == ["/articles/a/"])
        #expect(await site.logged("limit on record writes for now; the next publish writes the rest"))

        await site.publish(command)
        #expect(await site.stub.paths() == ["/articles/a/", "/articles/b/", "/articles/b/", "/articles/c/"])
    }

    @Test("a rate limit on a site whose posts are files promises no progress at the next publish")
    func rateLimitFiles() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        for name in ["a", "b"] {
            try site.write(
                "---\ntitle: \(name)\npublishDate: 2026-01-01\n---\nBody.\n", to: "src/content/notes/\(name).md")
        }
        await site.stub.set(documentStatuses: [429])
        await site.publish(try site.command())
        #expect(await site.stub.paths().count == 1)
        #expect(await site.logged("the remaining posts weren't written this time"))
        #expect(await site.logged("the next publish writes the rest") == false)
    }

    @Test("an Anglesite site still plans from its files and never asks the site")
    func anglesiteSiteUnchanged() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        try site.write("---\ntitle: Hello\npublishDate: 2026-01-01\n---\nBody.\n", to: "src/content/notes/hello.md")
        let command = try site.command()
        await site.publish(command)
        await site.publish(command)
        #expect(await site.stub.paths() == ["/notes/hello/", "/notes/hello/"])
        #expect(await site.stub.count("standard-site.json") == 0)
        #expect(StandardSitePublishLog.load(from: site.config)?.entries.first?.fingerprint == nil)
    }

    @Test("the template serves the listing the app reads, and both sides agree on its path and version")
    func templateServesListing() throws {
        let overlay = EmDashScaffold.overlayURL(templateURL: try templateRoot())
        let route = "src/pages" + EmDashArticleListing.path + ".ts"
        let source = try String(contentsOf: overlay.appendingPathComponent(route), encoding: .utf8)
        #expect(source.contains("export const prerender = false;"))
        #expect(source.contains("renderIssues("), "a withheld article must not reach a public record")
        #expect(source.contains("standardSiteResponse(page"), "a failed query must not read as an empty list")
        let shapes = try String(
            contentsOf: overlay.appendingPathComponent("src/lib/standard-site-articles.ts"), encoding: .utf8)
        #expect(shapes.contains("STANDARD_SITE_LISTING_VERSION = \(EmDashArticleListing.version);"))
    }
}

@Suite("Standard.site record keys (#2819)")
struct StandardSiteRecordKeyTests {
    private static let publicationKey = StandardSitePublishCommand.publicationKey(siteID: "site-1")
    private static let note = "src/content/notes/hello.md"

    private static func key(_ date: String, _ path: String = "/notes/hello/") throws -> String {
        ATProtoRecordKey.make(
            date: try #require(ISO8601DateFormatter().date(from: date)), seed: "\(publicationKey)\n\(path)")
    }

    private static func text(date: String) -> String { "---\ntitle: Hello\npublishDate: \(date)\n---\nBody.\n" }

    /// A site with one note, whose records an earlier version wrote under its own keys.
    private static func siteWithEarlierRecords(
        account: String = "did:plc:owner", slug: String = "hello", date noteDate: String = "2026-01-01"
    ) throws -> Site {
        let site = try Site(kind: .anglesite)
        try site.write(text(date: noteDate), to: "src/content/notes/\(slug).md")
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        try StandardSitePublishLog(
            publicationURI: "at://\(account)/site.standard.publication/anglesite-1",
            entries: [.init(
                path: "/notes/\(slug)/", uri: "at://\(account)/site.standard.document/anglesite-2",
                publishedAt: date, lastPublishedAt: date)]
        ).save(to: site.config)
        return site
    }

    @Test("a record with an earlier key is deleted once the new one is written, and the publication stays")
    func replacesEarlierKeys() async throws {
        let site = try Self.siteWithEarlierRecords()
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        let key = try Self.key("2026-01-01T00:00:00Z")
        await site.publish(command)
        #expect(await site.stub.writes() == [
            "put publication/\(Self.publicationKey)", "put document/\(key)",
            "delete document/anglesite-2",
        ])
        #expect(await site.logged("The earlier record at://did:plc:owner/site.standard.publication/anglesite-1 stays"))
        #expect(await site.logged("done — published 0, updated 1, unpublished 0, failed 0"))
        let ledger = try #require(StandardSitePublishLog.load(from: site.config))
        #expect(ledger.publicationURI == "at://did:plc:owner/site.standard.publication/\(Self.publicationKey)")
        #expect(ledger.entries.map(\.uri) == ["at://did:plc:owner/site.standard.document/\(key)"])

        await site.stub.forgetRequests()
        await site.publish(command)
        #expect(await site.stub.writes() == ["put publication/\(Self.publicationKey)", "put document/\(key)"])
    }

    @Test("nothing is deleted while a new record can't be written", arguments: ["hello", "café"])
    func keepsEarlierRecordUntilReplaced(slug: String) async throws {
        let site = try Self.siteWithEarlierRecords(slug: slug)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.stub.set(documentStatuses: [400])
        await site.publish(command)
        #expect(await site.stub.count("com.atproto.repo.deleteRecord") == 0)

        await site.publish(command)
        #expect(await site.stub.writes().last == "delete document/anglesite-2")
    }

    @Test("a post whose date can't be read keeps its earlier record",
          arguments: ["hello", "café"])
    func keepsHeldRecord(slug: String) async throws {
        let site = try Self.siteWithEarlierRecords(slug: slug, date: "last winter")
        defer { try? FileManager.default.removeItem(at: site.root) }
        try site.write(Self.text(date: "2026-01-02"), to: "src/content/notes/other.md")
        let command = try site.command()
        await site.publish(command)
        #expect(await site.stub.writes().count == 2)
        #expect(await site.stub.count("com.atproto.repo.deleteRecord") == 0)
        #expect(await site.logged("so its record is unchanged"))

        try site.write(Self.text(date: "2026-01-01"), to: "src/content/notes/\(slug).md")
        await site.publish(command)
        #expect(await site.stub.writes().last == "delete document/anglesite-2")
    }

    @Test("an earlier record that couldn't be deleted is deleted later, even when the post is gone by then")
    func retriesDeletion() async throws {
        let site = try Self.siteWithEarlierRecords()
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        let key = try Self.key("2026-01-01T00:00:00Z")
        await site.stub.set(deleteStatuses: [500])
        await site.publish(command)
        #expect(StandardSitePublishLog.load(from: site.config)?.entries.map(\.path) == ["/notes/hello/", "/notes/hello/"])

        await site.stub.forgetRequests()
        try FileManager.default.removeItem(at: site.source.appendingPathComponent(Self.note))
        await site.publish(command)
        #expect(await site.stub.writes() == [
            "put publication/\(Self.publicationKey)", "delete document/anglesite-2", "delete document/\(key)",
        ])
        #expect(StandardSitePublishLog.load(from: site.config)?.entries.isEmpty == true)
    }

    @Test("records in another account stay there, and the new account's own aren't deleted")
    func anotherAccount() async throws {
        let site = try Self.siteWithEarlierRecords(account: "did:plc:earlier")
        defer { try? FileManager.default.removeItem(at: site.root) }
        await site.publish(try site.command())
        #expect(await site.stub.count("com.atproto.repo.deleteRecord") == 0)
        let ledger = try #require(StandardSitePublishLog.load(from: site.config))
        #expect(ledger.entries.count == 1)
        #expect(ledger.entries.first?.uri.hasPrefix("at://did:plc:owner/") == true)
        #expect(ledger.publicationURI?.hasPrefix("at://did:plc:owner/") == true)
    }

    @Test("a new publish date gives a new record, and the earlier one is deleted after it")
    func newDate() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        try site.write(Self.text(date: "2026-01-01"), to: Self.note)
        await site.publish(command)
        try site.write(Self.text(date: "Jan 02 2026"), to: Self.note)
        await site.stub.forgetRequests()
        await site.publish(command)
        let (earlier, later) = (try Self.key("2026-01-01T00:00:00Z"), try Self.key("2026-01-02T00:00:00Z"))
        #expect(await site.stub.writes() == [
            "put publication/\(Self.publicationKey)", "put document/\(later)", "delete document/\(earlier)",
        ])
    }

    @Test("an EmDash article gets a new record for a change of its date that the record itself doesn't show")
    func newDateInEmDash() async throws {
        let site = try Site(kind: .emdash)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.stub.set(pages: ["": listing([article("one")])])
        await site.publish(command)
        let first = try Self.key("2026-10-01T09:00:00Z", "/articles/one/")
        #expect(await site.stub.writes().last == "put document/\(first)")

        let later = article("one").replacing("09:00:00.000Z", with: "09:00:00.500Z")
        await site.stub.set(pages: ["": listing([later])])
        await site.publish(command)
        #expect(await site.stub.writes().last == "delete document/\(first)")
        #expect(await site.stub.paths().count == 2)
    }

    @Test("a site that had a publication before Anglesite keeps it, and its documents' keys come from it")
    func earlierPublication() async throws {
        let site = try Site(
            kind: .anglesite,
            siteConfig: "SITE_NAME=News\nSITE_URL=https://news.example\nATPROTO_SITE_ID=3lwafzkjqm25s\n")
        defer { try? FileManager.default.removeItem(at: site.root) }
        try site.write(Self.text(date: "2026-01-01"), to: Self.note)
        let command = try site.command()
        await site.prepare(command)
        await site.publish(command)
        // The template's tests have the same value.
        #expect(await site.stub.writes() == ["put publication/3lwafzkjqm25s", "put document/3mbd3542knjsl"])
        #expect(try site.siteConfigValue("ATPROTO_SITE_ID") == "3lwafzkjqm25s")
        #expect(try site.siteConfigValue("ATPROTO_DID") == "did:plc:owner")

        await site.prepare(command)
        #expect(await site.stub.count("com.atproto.server.createSession") == 2)
    }

    @Test("an entry with no publish date keeps its key when its file changes")
    func undatedEntry() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let file = "src/content/events/fair.md"
        try site.write("---\nname: Fair\nstart: 2026-09-01\n---\nCome.\n", to: file)
        let command = try site.command()
        var writes: [[String]] = []
        for time in [1_780_000_000, 1_790_000_000] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: TimeInterval(time))],
                ofItemAtPath: site.source.appendingPathComponent(file).path)
            await site.stub.forgetRequests()
            await site.publish(command)
            writes.append(await site.stub.writes())
        }
        #expect(writes[0] == [
            "put publication/\(Self.publicationKey)", "put document/\(ATProtoRecordKey.make(seed: "\(Self.publicationKey)\n/events/fair/"))",
        ])
        #expect(writes[1] == writes[0])
    }

    @Test("the key comes from the path in the page's own address, so that both make the same one")
    func encodedPath() throws {
        let root = try writeSiteTree(prefix: "standard-site-path", [
            "src/content/notes/café.md": Self.text(date: "2026-01-01").replacing("title: Hello\n", with: ""),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = try #require(StandardSiteDocumentPlan.build(projectRoot: root).entries.first)
        #expect(entry.path == "/notes/café/")
        #expect(entry.addressPath == "/notes/caf%C3%A9/")
        #expect(try StandardSitePublishCommand.documentKey(publicationKey: Self.publicationKey, entry: entry)
            == Self.key("2026-01-01T00:00:00Z", "/notes/caf%C3%A9/"))
        #expect(entry.title == "café")
    }
}

@Suite("Standard.site identity before the build")
struct StandardSiteIdentityTests {
    @Test("the account's identity is in .site-config before a first publish, even with no SITE_URL yet")
    func firstPublish() async throws {
        let site = try Site(kind: .anglesite, siteConfig: "SITE_NAME=News\n")
        defer { try? FileManager.default.removeItem(at: site.root) }
        await site.prepare(try site.command())
        #expect(try site.siteConfigValue("ATPROTO_DID") == "did:plc:owner")
        #expect(try site.siteConfigValue("ATPROTO_SITE_ID") == "site-1")
        #expect(try site.siteConfigValue("SITE_NAME") == "News")
        #expect(await site.stub.count("com.atproto.repo.putRecord") == 0)
    }

    @Test("a known account isn't signed in to again before the build, and a changed one is")
    func signsInOnlyWhenNeeded() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.prepare(command)
        await site.prepare(command)
        #expect(await site.stub.count("com.atproto.server.createSession") == 1)

        await site.stub.set(did: "did:plc:other")
        await site.prepare(try site.command(account: "other.test"))
        #expect(await site.stub.count("com.atproto.server.createSession") == 2)
        #expect(try site.siteConfigValue("ATPROTO_DID") == "did:plc:other")
    }

    @Test("a publish records the account, so the next one doesn't sign in before its build")
    func publishRecordsAccount() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.publish(command)
        await site.prepare(command)
        #expect(await site.stub.count("com.atproto.server.createSession") == 1)
    }

    @Test("no account, or the setting off, does nothing")
    func gates() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        await site.prepare(try site.command(account: nil))
        try await SiteConfigStore(configDirectory: site.config).save(SiteSettings(publishToAtmosphere: false))
        await site.prepare(try site.command())
        #expect(await site.stub.requests.isEmpty)
        #expect(try site.siteConfigValue("ATPROTO_DID") == nil)
    }

    @Test("a failed sign-in is logged, writes nothing, and is tried again")
    func failedSignIn() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.stub.set(signInStatus: 401)
        await site.prepare(command)
        #expect(try site.siteConfigValue("ATPROTO_DID") == nil)
        #expect(await site.logged("may lack its verification links"))
        await site.stub.set(signInStatus: 200)
        await site.prepare(command)
        #expect(try site.siteConfigValue("ATPROTO_DID") == "did:plc:owner")
    }

    /// An executor on a fake container, with the site's host `Source/`.
    private func executor(
        _ fake: FakeLocalContainerControl, workTree: ContainerDeployExecutor.WorkTree
    ) -> ContainerDeployExecutor {
        ContainerDeployExecutor(
            control: fake, siteID: "site-1", configDirectory: URL(fileURLWithPath: "/host/no-config", isDirectory: true),
            logCenter: LogCenter(), workTree: workTree)
    }

    private func fakeControl() -> FakeLocalContainerControl {
        FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: String(repeating: "c", count: 40) + "\n", stderr: ""))
    }

    @Test("a publish stages the identity into its checkout before the build, and only there")
    func stagedBeforeBuild() async throws {
        let site = try Site(kind: .anglesite, siteConfig: "ATPROTO_DID=did:plc:owner\nATPROTO_SITE_ID=site-1\n")
        defer { try? FileManager.default.removeItem(at: site.root) }
        let staging = try #require(ContainerDeployExecutor.appWrittenValuesStagingArgv(siteDirectory: site.source))
        #expect(staging.suffix(2) == ["ATPROTO_DID=did:plc:owner", "ATPROTO_SITE_ID=site-1"])

        let publishing = fakeControl()
        let committed = executor(publishing, workTree: .committed)
        _ = await committed.run(step: .build, siteDirectory: site.source, environment: [:], source: "deploy")
        _ = await committed.run(step: .preflight, siteDirectory: site.source, environment: [:], source: "deploy")
        let calls = await publishing.execCalls
        #expect(calls.count == 4)
        #expect(calls[1].argv == staging)
        #expect(calls[1].cwd == committed.checkoutPath)
        #expect(calls[2].argv == ["npm", "run", "build"])

        let manifestBuild = fakeControl()
        _ = await executor(manifestBuild, workTree: .committed).runBuildWithClaimManifest(
            siteDirectory: site.source, environment: [:], source: "deploy",
            claimManifest: WellKnownInventory.claimManifest(from: []))
        #expect(await manifestBuild.execCalls.dropFirst().first?.argv == staging)

        let previewing = fakeControl()
        _ = await executor(previewing, workTree: .preview)
            .run(step: .build, siteDirectory: site.source, environment: [:], source: "deploy")
        #expect(await previewing.execCalls.map(\.argv) == [["npm", "run", "build"]])
    }

    @Test("a site with no connected account and no published address stages nothing")
    func nothingToStage() throws {
        let site = try Site(kind: .anglesite, siteConfig: "SITE_NAME=News\nATPROTO_SITE_ID=site-1\n")
        defer { try? FileManager.default.removeItem(at: site.root) }
        #expect(ContainerDeployExecutor.appWrittenValuesStagingArgv(siteDirectory: site.source) == nil)
    }

    @Test("the staging script replaces only the two values, and runs none of them")
    func stagingScript() throws {
        let host = try Site(kind: .anglesite, siteConfig: "ATPROTO_DID=did:plc:$(touch pwned)\nATPROTO_SITE_ID=site-1\n")
        defer { try? FileManager.default.removeItem(at: host.root) }
        let argv = try #require(ContainerDeployExecutor.appWrittenValuesStagingArgv(siteDirectory: host.source))
        let checkout = try writeSiteTree(prefix: "standard-site-checkout", [
            ".site-config": "SITE_NAME=News\nATPROTO_DID=did:plc:old\nLANG=en",
        ])
        defer { try? FileManager.default.removeItem(at: checkout) }

        for _ in 0..<2 {
            #expect(try PublishCheckoutTests.Fixture.run(argv, in: checkout).exitCode == 0)
            let text = try String(contentsOf: checkout.appendingPathComponent(".site-config"), encoding: .utf8)
            #expect(text == "SITE_NAME=News\nLANG=en\nATPROTO_DID=did:plc:$(touch pwned)\nATPROTO_SITE_ID=site-1\n")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: checkout.path) == [".site-config"])
    }
}

@Suite("Standard.site theme colors")
struct StandardSiteThemeTests {
    private typealias Color = StandardSiteBasicTheme.Color

    @Test("the theme takes the page, text and link colors, and labels accents in the page color")
    func mapsTokens() throws {
        let theme = try #require(StandardSiteBasicTheme(cssVariables: [
            "color-background": "#ffffff", "color-text": "#1e293b", "color-primary": "#2563eb", "color-accent": "#f59e0b",
        ]))
        #expect(theme.background == Color(r: 255, g: 255, b: 255))
        #expect(theme.foreground == Color(r: 30, g: 41, b: 59))
        #expect(theme.accent == Color(r: 37, g: 99, b: 235))
        #expect(theme.accentForeground == Color(r: 255, g: 255, b: 255))
    }

    @Test("text on an accent close to the page color falls back to black or white")
    func readableAccentText() throws {
        let light = try #require(StandardSiteBasicTheme(cssVariables: [
            "color-background": "#fff", "color-text": "#000", "color-primary": "#ffd400",
        ]))
        #expect(light.accentForeground == Color(r: 0, g: 0, b: 0))
        let dark = try #require(StandardSiteBasicTheme(cssVariables: [
            "color-background": "#111111", "color-text": "#fafafa", "color-primary": "#1e3a5f",
        ]))
        #expect(dark.accentForeground == Color(r: 255, g: 255, b: 255))
    }

    @Test("a missing color, or one that isn't hex, gives no theme rather than an invalid one", arguments: [
        ["color-background": "#ffffff", "color-text": "#000000"],
        ["color-background": "#ffffff", "color-text": "#000000", "color-primary": "oklch(0.6 0.2 250)"],
        ["color-background": "var(--paper)", "color-text": "#000000", "color-primary": "#2563eb"],
    ])
    func incomplete(variables: [String: String]) {
        #expect(StandardSiteBasicTheme(cssVariables: variables) == nil)
    }

    @Test("the template and every theme pack give a theme, from their light palette")
    func templateStylesheets() throws {
        let template = try templateRoot()
        let packs = template.appendingPathComponent("packs")
        let names = try FileManager.default.contentsOfDirectory(atPath: packs.path)
            .filter { FileManager.default.fileExists(atPath: packs.appendingPathComponent("\($0)/src/styles/global.css").path) }
        #expect(!names.isEmpty)
        for directory in [template] + names.map({ packs.appendingPathComponent($0) }) {
            let theme = try #require(StandardSiteBasicTheme.theme(siteDirectory: directory), "\(directory.lastPathComponent)")
            #expect(theme.background.r > 240, "\(directory.lastPathComponent)")
        }
    }

    @Test("the publication record carries the theme in the lexicon's shape, and leaves it out without a stylesheet")
    func publicationRecord() async throws {
        let site = try Site(kind: .anglesite)
        defer { try? FileManager.default.removeItem(at: site.root) }
        let command = try site.command()
        await site.publish(command)
        try site.write(
            ":root { --color-background: #ffffff; --color-text: #111111; --color-primary: #0161ef; }", to: "src/styles/global.css")
        await site.publish(command)

        let records = await site.stub.records("site.standard.publication")
        #expect(records.count == 2)
        #expect(records.first?["basicTheme"] == nil)
        let theme = try #require(records.last?["basicTheme"] as? [String: Any])
        #expect(theme["$type"] as? String == "site.standard.theme.basic")
        #expect(Set(theme.keys) == ["$type", "background", "foreground", "accent", "accentForeground"])
        let accent = try #require(theme["accent"] as? [String: Any])
        #expect(accent["$type"] as? String == "site.standard.theme.color#rgb")
        #expect(accent["r"] as? Int == 1)
        #expect(accent["g"] as? Int == 97)
        #expect(accent["b"] as? Int == 239)
    }
}
