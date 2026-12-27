// Which posts a publish sends to the site's Fediverse followers (#2810). Nobody can take a sent post
// back, so most of these tests are about posts that must stay quiet. No request leaves the test.
import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

@Suite("New posts for Fediverse followers (#2810)")
struct NewPostsToFollowersTests {
    /// The Worker of a site: an outbox for each actor, and the site's pages.
    private final class Server: @unchecked Sendable {
        enum Trouble { case refuses, storesButTheAnswerIsLost, outboxCannotBeRead }

        private let lock = NSLock()
        private var stored: [String: [[String: Any]]] = [:]
        private var sent: [[String: Any]] = []
        private var _trouble: Trouble?
        private var _acceptsUntilTrouble = 0
        private var _missingPages: Set<String> = []

        /// What goes wrong, after `acceptsUntilTrouble` more posts.
        var trouble: Trouble? {
            get { lock.withLock { _trouble } }
            set { lock.withLock { _trouble = newValue } }
        }
        var acceptsUntilTrouble: Int {
            get { lock.withLock { _acceptsUntilTrouble } }
            set { lock.withLock { _acceptsUntilTrouble = newValue } }
        }
        var missingPages: Set<String> {
            get { lock.withLock { _missingPages } }
            set { lock.withLock { _missingPages = newValue } }
        }

        /// The path of each post that followers got, in order.
        var delivered: [String] { deliveredObjects.compactMap { ($0["url"] as? String).flatMap(URL.init(string:))?.path } }
        var deliveredObjects: [[String: Any]] { lock.withLock { sent } }
        /// How many posts the outbox at `host` has.
        func count(at host: String = "example.com") -> Int {
            lock.withLock { stored.filter { $0.key.contains("//\(host)/") }.values.map(\.count).reduce(0, +) }
        }

        func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            func answer(_ status: Int, _ body: [String: Any] = [:]) throws -> (Data, HTTPURLResponse) {
                (try JSONSerialization.data(withJSONObject: body),
                 try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
            }
            guard url.lastPathComponent == "outbox" else {
                return try answer(missingPages.contains(url.path) ? 404 : 200)
            }
            let outbox = String(url.absoluteString.prefix { $0 != "?" })
            return try lock.withLock {
                var trouble = _trouble
                if request.httpMethod == "POST" {
                    if _acceptsUntilTrouble > 0 {
                        _acceptsUntilTrouble -= 1
                        trouble = nil
                    }
                    if case .refuses = trouble { return try answer(503) }
                    let body = try #require(request.httpBody)
                    let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    let id = "\(outbox)/\(stored[outbox]?.count ?? 0)"
                    stored[outbox, default: []].append(["id": id, "type": "Create", "object": object])
                    if url.query != "skipDelivery=1" { sent.append(object) }
                    if case .storesButTheAnswerIsLost = trouble { throw URLError(.timedOut) }
                    return try answer(201, ["id": id])
                }
                if case .outboxCannotBeRead = trouble { throw URLError(.timedOut) }
                if url.query == nil { return try answer(200, ["first": "\(outbox)?page=1"]) }
                return try answer(200, ["orderedItems": stored[outbox] ?? []])
            }
        }
    }

    /// A site, and the publishes of it.
    private struct Site {
        let source: URL
        let config: URL
        let server = Server()

        init() throws {
            source = try makeTempDir(prefix: "new-posts")
            config = try makeTempDir(prefix: "new-posts-config")
        }

        func remove() {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: config)
        }

        func file(_ name: String) -> URL { source.appendingPathComponent("src/content/\(name).md") }

        func write(_ name: String, date: String, key: String = "publishDate", more: String = "", body: String = "Hello.") throws {
            try FileManager.default.createDirectory(
                at: file(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("---\ntitle: Title\n\(key): \(date)\n\(more)---\n\(body)\n".utf8).write(to: file(name))
        }

        /// Forty posts from before this year, and one from each of the days around the first publish.
        func writeOldPosts() throws {
            for month in 1...10 {
                for collection in ["articles", "notes", "photos", "replies"] {
                    let more = collection == "photos" ? "image: /a.jpg\n" : "inReplyTo: https://friend.example/1\n"
                    try write("\(collection)/old-\(month)", date: String(format: "2025-%02d-03", month), more: more)
                }
            }
            try write("articles/day-before", date: "2026-03-09")
            try write("articles/same-day", date: "2026-03-10")
            try write("notes/same-morning", date: "2026-03-10T08:00:00.000Z")
        }

        @discardableResult
        func publish(
            _ time: String, at base: String = "https://example.com", timeZone: TimeZone = .gmt, config: URL? = nil
        ) async throws -> [ActivityPubOutboxBackfill.Outcome] {
            let server = server
            return await ActivityPubOutboxBackfill { try server.respond($0) }.backfill(
                siteID: "s", siteDirectory: source, configDirectory: config ?? self.config,
                siteBase: try #require(URL(string: base)),
                secretStore: InMemorySecretStore(token: "token", account: SecretAccounts.activityPubPublishToken(siteID: "s")),
                referenceDate: try #require(ISO8601DateFormatter().date(from: time)), timeZone: timeZone)
        }
    }

    private static let firstPublish = "2026-03-10T12:00:00Z"
    private static let secondPublish = "2026-03-12T12:00:00Z"
    private static let thirdPublish = "2026-03-14T12:00:00Z"
    private static let oldPosts = 43

    /// A site whose outbox has all its old posts.
    private func publishedSite() async throws -> Site {
        let site = try Site()
        try site.writeOldPosts()
        try await site.publish(Self.firstPublish)
        #expect(site.server.count() == Self.oldPosts)
        #expect(site.server.delivered.isEmpty)
        return site
    }

    // MARK: - What goes out

    @Test("followers get a post that is written after the first publish, one time")
    func newPost() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("articles/new", date: "2026-03-11", body: "One **bold** word.")
        try site.write("notes/new", date: "2026-03-12T09:00:00.000Z")
        for time in [Self.secondPublish, Self.thirdPublish] { try await site.publish(time) }
        #expect(site.server.delivered == ["/articles/new", "/notes/new"])
        #expect(site.server.count() == Self.oldPosts + 2)

        // Mastodon shows a post in timelines only when it is less than six hours old, and reads HTML.
        let article = try #require(site.server.deliveredObjects.first)
        #expect(article["published"] == nil)
        #expect(article["mediaType"] == nil)
        #expect(article["content"] as? String == "<p>One bold word.</p>")
        #expect(article["to"] as? [String] == ["https://www.w3.org/ns/activitystreams#Public"])
    }

    @Test("a site without a post yet sends its first one")
    func firstPostOfANewSite() async throws {
        let site = try Site()
        defer { site.remove() }
        try await site.publish(Self.firstPublish)
        try site.write("notes/first", date: "2026-03-11")
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered == ["/notes/first"])
    }

    @Test("the date decides, with the day of the last publish as the first one", arguments: [
        ("2026-03-09", "GMT", false),
        ("2026-03-09T23:59:00Z", "GMT", false),
        ("2026-03-10", "GMT", true),
        // Earlier than the publish on the same day: the post wasn't on the site then.
        ("2026-03-10T08:00:00Z", "GMT", true),
        ("2026-03-11", "GMT", true),
        // The publish at 12:00 UTC was at 01:00 on March 11 in Auckland, and still on March 10 in UTC.
        ("2026-03-10", "Pacific/Auckland", true),
        ("2026-03-09", "Pacific/Auckland", false),
        // It was at 02:00 on March 10 in Honolulu.
        ("2026-03-09", "Pacific/Honolulu", false),
    ])
    func dates(date: String, timeZone: String, isNew: Bool) async throws {
        let site = try Site()
        defer { site.remove() }
        let zone = try #require(TimeZone(identifier: timeZone))
        try site.write("notes/old", date: "2025-01-01")
        try await site.publish(Self.firstPublish, timeZone: zone)
        try site.write("notes/added", date: date)
        try await site.publish(Self.secondPublish, timeZone: zone)
        #expect(site.server.delivered == (isNew ? ["/notes/added"] : []))
        #expect(site.server.count() == 2)
    }

    @Test("the owner's own day of the last publish counts when it is still yesterday in UTC terms")
    func ownDay() async throws {
        let site = try Site()
        defer { site.remove() }
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        try site.write("notes/old", date: "2025-01-01")
        // 18:00 on March 10 in California.
        try await site.publish("2026-03-11T01:00:00Z", timeZone: zone)
        try site.write("notes/evening", date: "2026-03-10")
        try await site.publish("2026-03-11T04:00:00Z", timeZone: zone)
        #expect(site.server.delivered == ["/notes/evening"])
    }

    // MARK: - What stays quiet

    @Test("no publish of a site with many old posts sends them")
    func oldPostsStayQuiet() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        for time in [Self.secondPublish, Self.thirdPublish] { #expect(try await site.publish(time).isEmpty) }
        #expect(site.server.delivered.isEmpty)
    }

    @Test("a first publish that stops halfway sends no old post, also not from that same day", arguments: [0, 1, 20, 42])
    func unfinishedFirstPublish(accepted: Int) async throws {
        let site = try Site()
        defer { site.remove() }
        try site.writeOldPosts()
        site.server.trouble = .refuses
        site.server.acceptsUntilTrouble = accepted
        try await site.publish(Self.firstPublish)
        try await site.publish("2026-03-10T13:00:00Z")
        #expect(site.server.count() == accepted)

        site.server.trouble = nil
        try await site.publish("2026-03-10T14:00:00Z")
        #expect(site.server.count() == Self.oldPosts)
        #expect(site.server.delivered.isEmpty)
    }

    @Test("a site whose record is lost, unreadable or from an older app sends nothing one time", arguments: ["lost", "unreadable", "older"])
    func recordWithoutTheLastPublish(record: String) async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        let file = site.config.appendingPathComponent(ActivityPubOutboxLedger.filename)
        switch record {
        case "lost": try FileManager.default.removeItem(at: file)
        case "unreadable": try Data("{".utf8).write(to: file)
        default:
            let entries = try #require(ActivityPubOutboxLedger.load(from: site.config)).entries
            try ActivityPubOutboxLedger(entries: entries).save(to: site.config)
        }
        try site.write("notes/between", date: "2026-03-11")
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered.isEmpty)

        try site.write("notes/new", date: "2026-03-13")
        try await site.publish(Self.thirdPublish)
        #expect(site.server.delivered == ["/notes/new"])
    }

    @Test("an old post that is added later goes in the outbox quietly")
    func oldPostAddedLater() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        for day in 1...9 { try site.write("articles/imported-\(day)", date: "2026-03-0\(day)") }
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered.isEmpty)
        #expect(site.server.count() == Self.oldPosts + 9)
    }

    @Test("a new actor starts quietly: a new domain, and the old one again after it")
    func newDomain() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/new", date: "2026-03-12")
        try await site.publish(Self.secondPublish, at: "https://new.example")
        #expect(site.server.count(at: "new.example") == Self.oldPosts + 1)
        try await site.publish(Self.thirdPublish)
        #expect(site.server.count() == Self.oldPosts + 1)
        #expect(site.server.delivered.isEmpty)
    }

    @Test("a new actor starts quietly: another account name")
    func newAccountName() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/new", date: "2026-03-12")
        try Data("AP_ACTOR_SLUG=dwk\n".utf8).write(to: site.source.appendingPathComponent(".site-config"))
        try await site.publish(Self.secondPublish)
        #expect(site.server.count() == 2 * Self.oldPosts + 1)
        #expect(site.server.delivered.isEmpty)
    }

    @Test("a post that waited for one actor isn't sent when that actor is back much later")
    func waitingPostOfAnEarlierActor() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/new", date: "2026-03-12")
        site.server.trouble = .refuses
        try await site.publish(Self.secondPublish)
        site.server.trouble = nil
        try await site.publish(Self.thirdPublish, at: "https://new.example")
        try await site.publish("2026-09-01T12:00:00Z")
        #expect(site.server.delivered.isEmpty)
    }

    @Test("a post that gets another address isn't sent again: a renamed file, and another page")
    func movedPost() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("articles/new", date: "2026-03-12")
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered == ["/articles/new"])

        try FileManager.default.moveItem(at: site.file("articles/new"), to: site.file("articles/renamed"))
        try await site.publish("2026-03-12T13:00:00Z")
        let page = site.source.appendingPathComponent("src/pages/[slug].astro")
        try FileManager.default.createDirectory(at: page.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("const all = await getCollection('articles'); render(post)".utf8).write(to: page)
        try await site.publish("2026-03-12T14:00:00Z")
        #expect(site.server.delivered == ["/articles/new"])

        // The next post isn't held back by the old addresses.
        try site.write("articles/next", date: "2026-03-13")
        try await site.publish(Self.thirdPublish)
        #expect(site.server.delivered == ["/articles/new", "/next"])
    }

    @Test("a draft, a post for later, an event and a post that isn't public aren't sent")
    func otherEntries() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/draft", date: "2026-03-11", more: "draft: true\n")
        try site.write("notes/later", date: "2026-03-20")
        try site.write("events/party", date: "2026-03-11T19:00:00Z", key: "start", more: "name: Party\n")
        for value in ["contacts", "private", "unlisted", "[contacts]", "Friends"] {
            try site.write("notes/for-\(value.filter(\.isLetter))-\(value.count)", date: "2026-03-11", more: "visibility: \(value)\n")
        }
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered.isEmpty)
        // Of these, everyone can read only the event.
        #expect(site.server.count() == Self.oldPosts + 1)

        try site.write("notes/public", date: "2026-03-12", more: "visibility: public\n")
        try await site.publish(Self.thirdPublish)
        #expect(site.server.delivered == ["/notes/public"])
    }

    @Test("the posts of the time with the Fediverse turned off aren't sent later")
    func turnedOff() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/meanwhile", date: "2026-03-11")
        ActivityPubOutboxLedger.recordPublishWithoutOutbox(in: site.config)
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered.isEmpty)
        #expect(site.server.count() == Self.oldPosts + 1)
    }

    @Test("a publish without the Fediverse makes no record for a site that has none")
    func neverTurnedOn() throws {
        let site = try Site()
        defer { site.remove() }
        ActivityPubOutboxLedger.recordPublishWithoutOutbox(in: site.config)
        #expect(try FileManager.default.contentsOfDirectory(atPath: site.config.path).isEmpty)
    }

    // MARK: - Not twice

    @Test("a Micropub post, which the Worker itself sends, isn't sent again")
    func micropubPost() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        // One that the Worker sent. The other one isn't in the outbox, and only the Worker knows why.
        for name in ["phone", "unsent"] { try site.write("notes/\(name)", date: "2026-03-11") }
        try MicropubContentCommitter.writeSyncState([
            "https://example.com/notes/phone-1/": "src/content/notes/phone.md",
            "https://example.com/notes/unsent/": "src/content/notes/unsent.md",
        ], to: site.config)
        var fromPhone = URLRequest(url: try #require(URL(string: "https://example.com/users/site/outbox?skipDelivery=1")))
        fromPhone.httpMethod = "POST"
        fromPhone.httpBody = Data(#"{"type":"Note","url":"https://example.com/notes/phone-1/?utm_source=fediverse"}"#.utf8)
        _ = try site.server.respond(fromPhone)

        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered.isEmpty)
        #expect(site.server.count() == Self.oldPosts + 2)
    }

    @Test("a Micropub post whose file was renamed isn't sent again")
    func renamedMicropubPost() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try MicropubContentCommitter.writeSyncState(
            ["https://example.com/notes/phone/": "src/content/notes/phone.md"], to: site.config)
        try site.write("notes/better-name", date: "2026-03-11")
        // It can't be the note: another collection.
        try site.write("articles/new", date: "2026-03-11")
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered == ["/articles/new"])
    }

    @Test("a new post goes out while the file of an old Micropub post is gone")
    func deletedMicropubPost() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        // As after the import of all the site's posts.
        try MicropubContentCommitter.writeSyncState(Dictionary(uniqueKeysWithValues: (1...10).map {
            ("https://example.com/notes/old-\($0)", "src/content/notes/old-\($0).md")
        }), to: site.config)
        try FileManager.default.removeItem(at: site.file("notes/old-3"))
        try site.write("notes/new", date: "2026-03-12")
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered == ["/notes/new"])
    }

    @Test("a new post whose answer was lost isn't sent again")
    func lostAnswer() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/new", date: "2026-03-12")
        site.server.trouble = .storesButTheAnswerIsLost
        try await site.publish(Self.secondPublish)
        site.server.trouble = nil
        for time in [Self.thirdPublish, "2026-03-15T12:00:00Z"] { try await site.publish(time) }
        #expect(site.server.delivered == ["/notes/new"])
        #expect(site.server.count() == Self.oldPosts + 1)
    }

    @Test("an older copy of the record, such as another Mac's, doesn't send a post again")
    func olderRecord() async throws {
        let site = try await publishedSite()
        let copy = try makeTempDir(prefix: "new-posts-copy")
        defer {
            site.remove()
            try? FileManager.default.removeItem(at: copy)
        }
        let name = ActivityPubOutboxLedger.filename
        try FileManager.default.copyItem(at: site.config.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        try site.write("notes/new", date: "2026-03-12")
        try await site.publish(Self.secondPublish)
        try await site.publish(Self.thirdPublish, config: copy)
        #expect(site.server.delivered == ["/notes/new"])
        #expect(site.server.count() == Self.oldPosts + 1)
    }

    // MARK: - Waiting for the next publish

    @Test("a new post that couldn't go out goes with a later publish", arguments: ["refused", "unread", "no page"])
    func waits(reason: String) async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/new", date: "2026-03-11")
        try site.write("notes/imported", date: "2026-01-01")
        switch reason {
        case "refused": site.server.trouble = .refuses
        case "unread": site.server.trouble = .outboxCannotBeRead
        default: site.server.missingPages = ["/notes/new"]
        }
        for time in [Self.secondPublish, Self.thirdPublish] { try await site.publish(time) }
        #expect(site.server.delivered.isEmpty)

        site.server.trouble = nil
        site.server.missingPages = []
        try await site.publish("2026-03-16T12:00:00Z")
        #expect(site.server.delivered == ["/notes/new"])
        #expect(site.server.count() == Self.oldPosts + 2)
    }

    @Test("nothing is sent when the record can't be saved")
    func recordCannotBeSaved() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        try site.write("notes/new", date: "2026-03-12")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: site.config.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: site.config.path) }
        // The lock doesn't hold for root, nor on Windows, where a read-only folder still takes files.
        // So try it: `isWritableFile` says "no" on Windows and the save then works.
        let probe = site.config.appendingPathComponent("probe")
        guard (try? Data().write(to: probe)) == nil else { return }
        try await site.publish(Self.secondPublish)
        #expect(site.server.delivered.isEmpty)
    }

    // MARK: - What followers read

    @Test("Markdown becomes the HTML that other servers show", arguments: [
        ("One line\nand another.\n\nA *second* __paragraph__.", "<p>One line<br>and another.</p><p>A second paragraph.</p>"),
        ("## Heading\n> A quote\n\n- one\n* two\n1. three", "<p>Heading<br>A quote</p><p>• one<br>• two<br>1. three</p>"),
        ("See [my page](/about/) and [**x**](mailto:a@example.com).", #"<p>See <a href="https://example.com/about/">my page</a> and x.</p>"#),
        ("**[a](https://a.example/b_c_d)** <https://b.example/>", #"<p><a href="https://a.example/b_c_d">a</a> <a href="https://b.example/">https://b.example/</a></p>"#),
        ("Liked: https://a.example/x?a=1&b=2.", #"<p>Liked: <a href="https://a.example/x?a=1&amp;b=2">https://a.example/x?a=1&amp;b=2</a>.</p>"#),
        ("1 < 2 & snake_case_name, 2*3*4 \\*as is\\*", "<p>1 &lt; 2 &amp; snake_case_name, 2*3*4 *as is*</p>"),
        ("Use `<b>` and <em>this</em> ![photo](/a.jpg)", "<p>Use &lt;b&gt; and this</p>"),
        ("```html\n<p>**x**</p>\n\nend\n```\nafter", "<p>&lt;p&gt;**x**&lt;/p&gt;<br>end<br>after</p>"),
        ("[bad](javascript:alert(1))<script>x\n\ny</script>", "<p>bad</p>"),
        // Parentheses in an address.
        ("[Foo](https://w.example/Foo_(bar)), (https://w.example/Foo_(bar)) (https://w.example/a).",
         #"<p><a href="https://w.example/Foo_(bar)">Foo</a>, (<a href="https://w.example/Foo_(bar)">https://w.example/Foo_(bar)</a>) (<a href="https://w.example/a">https://w.example/a</a>).</p>"#),
        (#"[a](/a "Title (1)") [`b` [c]](<https://b.example/>)"#,
         #"<p><a href="https://example.com/a">a</a> <a href="https://b.example/">b [c]</a></p>"#),
        // A picture that is a link.
        ("[![A cat](/cat.jpg)](https://x.example/) Hi [![b](/b_(1).jpg) more](/c)", #"<p>Hi <a href="https://example.com/c">more</a></p>"#),
        // What the site doesn't show.
        ("a\n<!-- TODO: ask\nAnna\n\n```\nsecret\n```\n-->\nb <!-- c", "<p>a</p><p>b</p>"),
        ("a <Figure\n  title=\"x > y\"\n  data={1}\n/> b<br>c", "<p>a  b<br>c</p>"),
        ("a {/* secret\nnote */}{% callout %}b{% /callout %}{% comment %}x\ny{% /comment %}", "<p>a b</p>"),
        ("\\`<!-- secret --> `", "<p>` `</p>"),
        // What it shows, because it is code.
        ("Use `<!-- a -->`\n~~~\n<!-- b -->\n~~~", "<p>Use &lt;!-- a --&gt;<br>&lt;!-- b --&gt;</p>"),
        ("Mail <a@example.com> or 1 <2> 3", "<p>Mail &lt;a@example.com&gt; or 1 &lt;2&gt; 3</p>"),
        ("![only a photo](/a.jpg)", ""),
    ])
    func html(markdown: String, html: String) throws {
        let page = try #require(URL(string: "https://example.com/notes/a/"))
        #expect(FediverseText.html(fromMarkdown: markdown, page: page) == html)
    }

    @Test("a note has its name and all its text, and an article the start of its text")
    func content() async throws {
        let site = try await publishedSite()
        defer { site.remove() }
        let long = "\(String(repeating: "word ", count: 120))\n\nThe end."
        try site.write("announcements/news", date: "2026-03-11T01:00:00Z", body: long)
        try site.write("articles/long", date: "2026-03-11T02:00:00Z", body: long)
        try site.write("photos/a", date: "2026-03-11T03:00:00Z", more: "image: /images/a.JPG\n", body: "")
        try site.write("notes/picture", date: "2026-03-11T04:00:00Z", body: "![](/a.jpg)")
        try await site.publish(Self.secondPublish)
        let sent = site.server.deliveredObjects
        #expect(sent.count == 4)
        let texts = sent.map { $0["content"] as? String ?? "" }
        #expect(texts[0].hasPrefix("<p>Title</p><p>word word"))
        #expect(texts[0].hasSuffix("<p>The end.</p>"))
        #expect(!texts[1].contains("The end."))
        #expect(sent[1]["name"] as? String == "Title")
        #expect(texts[2].isEmpty)
        let picture = try #require((sent[2]["attachment"] as? [[String: String]])?.first)
        #expect(picture == ["type": "Image", "url": "https://example.com/images/a.JPG", "mediaType": "image/jpeg"])
        #expect(texts[3] == #"<p><a href="https://example.com/notes/picture/">https://example.com/notes/picture/</a></p>"#)
    }
}
