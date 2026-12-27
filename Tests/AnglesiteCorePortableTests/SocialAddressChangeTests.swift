// What a publish sends for a site that already sent things from its workers.dev address, after the
// site gets its own domain (#2680). No request leaves the test: each transport is a closure.
import AnglesiteTestSupport
import AnglesiteSiteModel
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

@Suite("Webmentions, syndicated posts and the outbox after a site gets its own domain (#2680)")
struct SocialAddressChangeTests {
    private static let old = "https://news.me.workers.dev"
    private static let domain = "https://example.com"
    private let oldBase = URL(string: SocialAddressChangeTests.old)!
    private let newBase = URL(string: SocialAddressChangeTests.domain)!

    /// Answers every request, and keeps it.
    private final class Network: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [URLRequest] = []

        var requests: [URLRequest] { lock.withLock { kept } }

        /// Each webmention sent so far, as `source target`.
        var webmentions: [String] {
            requests.filter { $0.url?.lastPathComponent == "webmention" }.compactMap { request in
                var form = URLComponents()
                form.percentEncodedQuery = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
                let items = form.queryItems ?? []
                guard let source = items.first(where: { $0.name == "source" })?.value,
                      let target = items.first(where: { $0.name == "target" })?.value else { return nil }
                return "\(source) \(target)"
            }
        }

        /// The text of each post sent to Mastodon.
        var statuses: [String] {
            requests.filter { $0.url?.path == "/api/v1/statuses" }
                .compactMap { $0.httpBody.map { String(decoding: $0, as: UTF8.self) } }
        }

        func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            lock.withLock { kept.append(request) }
            let url = try #require(request.url)
            var headers = ["Content-Type": "application/json"]
            var status = 201
            let body: String
            switch url.path {
            case "/api/v1/statuses":
                body = #"{"url":"https://mastodon.example/@owner/\#(statuses.count)"}"#
            case let path where path.hasSuffix("/outbox"):
                body = #"{"id":"\#(url.deletingLastPathComponent().absoluteString)outbox/1"}"#
            default:
                status = request.httpMethod == "POST" ? 202 : 200
                headers["Link"] = "<\(url.appendingPathComponent("webmention").absoluteString)>; rel=\"webmention\""
                body = ""
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            return (Data(body.utf8), response)
        }
    }

    private struct Site {
        let source: URL
        let config: URL
        let network = Network()

        func remove() {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: config)
        }

        func write(_ slug: String, body: String) throws {
            let file = source.appendingPathComponent("src/content/blog/\(slug).md")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("---\ntitle: \(slug)\npubDate: 2026-01-01\nposse: mastodon\n---\n\(body)\n".utf8).write(to: file)
        }
    }

    /// A site with one post, which links to a page that accepts webmentions.
    private func makeSite() throws -> Site {
        let site = Site(source: try makeTempDir(prefix: "social-address"), config: try makeTempDir(prefix: "social-address-config"))
        try site.write("old-post", body: "See https://friend.example/page for more.")
        return site
    }

    private func sendWebmentions(_ site: Site, from base: URL) async {
        await WebmentionSendCommand(transport: { try site.network.respond($0) }, logCenter: LogCenter())
            .send(siteID: "s", siteDirectory: site.source, configDirectory: site.config, siteBase: base)
    }

    private func syndicate(_ site: Site, from base: URL, keyBase: URL? = nil) async {
        let credentials = POSSECredentials(
            mastodon: .init(baseURL: URL(string: "https://mastodon.example")!, accessToken: "token"), bluesky: nil)
        await POSSESyndicationCommand(
            credentials: { _, _ in credentials }, transport: { try site.network.respond($0) }, logCenter: LogCenter()
        ).syndicate(siteID: "s", siteDirectory: site.source, configDirectory: site.config, siteBase: base, keyBase: keyBase)
    }

    @Test("a webmention sent from the old address isn't sent again, and a new post uses the domain")
    func webmentions() async throws {
        let site = try makeSite()
        defer { site.remove() }
        await sendWebmentions(site, from: oldBase)
        #expect(site.network.webmentions == ["\(Self.old)/blog/old-post/ https://friend.example/page"])

        await sendWebmentions(site, from: newBase)
        #expect(site.network.webmentions.count == 1)

        try site.write("new-post", body: "See https://friend.example/page for more.")
        await sendWebmentions(site, from: newBase)
        #expect(site.network.webmentions.dropFirst() == ["\(Self.domain)/blog/new-post/ https://friend.example/page"])
    }

    @Test("a post syndicated from the old address isn't posted again, and a new one links to the domain")
    func syndicatedPosts() async throws {
        let site = try makeSite()
        defer { site.remove() }
        await syndicate(site, from: oldBase)
        #expect(site.network.statuses.count == 1)

        await syndicate(site, from: newBase)
        #expect(site.network.statuses.count == 1)

        try site.write("new-post", body: "Hello.")
        await syndicate(site, from: newBase)
        #expect(site.network.statuses.count == 2)
        let post = try #require(site.network.statuses.last?.removingPercentEncoding)
        #expect(post.contains("\(Self.domain)/blog/new-post/"))
        #expect(!post.contains("workers.dev"))
    }

    /// Until #2772, a post served at `/old-post/` was sent out as `/blog/old-post/`.
    @Test("a post syndicated with a wrong address isn't posted again with the right one")
    func correctedAddress() async throws {
        let site = try makeSite()
        defer { site.remove() }
        await syndicate(site, from: newBase)
        #expect(site.network.statuses.count == 1)

        let page = site.source.appendingPathComponent("src/pages/[slug].astro")
        try FileManager.default.createDirectory(at: page.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("const all = await getCollection('blog'); render(post)".utf8).write(to: page)
        await syndicate(site, from: newBase)
        #expect(site.network.statuses.count == 1)

        try site.write("new-post", body: "Hello.")
        await syndicate(site, from: newBase)
        #expect(site.network.statuses.count == 2)
        #expect(site.network.statuses.last?.removingPercentEncoding?.contains("\(Self.domain)/new-post/") == true)
    }

    @Test("a post that the platform accepted but the ledger lost keeps its key at the domain")
    func syndicationKey() async throws {
        let site = try makeSite()
        defer { site.remove() }
        await syndicate(site, from: oldBase)
        try FileManager.default.removeItem(at: site.config.appendingPathComponent(POSSESyndicationLog.filename))
        await syndicate(site, from: newBase, keyBase: oldBase)
        let keys = site.network.requests.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        #expect(keys.count == 2)
        #expect(Set(keys).count == 1)
    }

    @Test("a syndicated copy hears from the domain about a post that was syndicated from the old address")
    func backfeed() async throws {
        let site = try makeSite()
        defer { site.remove() }
        await syndicate(site, from: oldBase)
        await syndicate(site, from: newBase)
        #expect(site.network.webmentions == ["\(Self.domain)/blog/old-post/ https://mastodon.example/@owner/1"])
        await syndicate(site, from: newBase)
        #expect(site.network.webmentions.count == 1)
    }

    @Test("a link to another address of the site itself gets no webmention")
    func linksToTheSiteItself() async throws {
        let site = try makeSite()
        defer { site.remove() }
        try site.write("old-post", body: "See \(Self.old)/about/, https://EXAMPLE.com/about/ and https://friend.example/page")
        let plan = try SocialPublishPlan.build(projectRoot: site.source, siteBase: newBase, otherAddresses: [oldBase])
        #expect(plan.entries.flatMap(\.webmentionTargets).map(\.absoluteString) == ["https://friend.example/page"])
    }

    /// The Worker keeps an outbox for each actor, and the actor's address contains the site's. So
    /// the outbox at the domain is empty, and leaving the old posts out would hide them there.
    @Test("the outbox at the domain gets the old posts one time, and no follower gets them")
    func outbox() async throws {
        let site = try makeSite()
        defer { site.remove() }
        await backfill(site, at: oldBase)
        await backfill(site, at: newBase)
        await backfill(site, at: newBase)
        #expect(site.network.requests.map { $0.url?.absoluteString } == [
            "\(Self.old)/users/site/outbox?skipDelivery=1", "\(Self.domain)/users/site/outbox?skipDelivery=1",
        ])
    }

    /// Answers for an outbox that already has the post at `page`, on its second page.
    private func outbox(with page: String, sent: Network) -> ActivityPubOutboxBackfill {
        ActivityPubOutboxBackfill { request in
            let url = try #require(request.url)
            guard request.httpMethod != "POST" else { return try sent.respond(request) }
            let outbox = "\(Self.domain)/users/site/outbox"
            let body = switch url.query {
            case nil: #"{"totalItems":2,"first":"\#(outbox)?page=1"}"#
            case "page=1": #"{"orderedItems":[{"id":"like","type":"Like","object":"https://friend.example/1"}],"next":"\#(outbox)?page=2"}"#
            default: #"{"orderedItems":[{"id":"made","type":"Create","object":{"type":"Note","url":"\#(page)"}}],"next":"\#(outbox)?page=2"}"#
            }
            return (Data(body.utf8), try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }

    @Test("a post made through Micropub isn't added again to the outbox that the Worker put it in")
    func outboxHasMicropubPost() async throws {
        let site = try makeSite()
        defer { site.remove() }
        try site.write("written-by-hand", body: "Hello.")
        try MicropubContentCommitter.writeSyncState(
            ["\(Self.domain)/blog/old-post": "src/content/blog/old-post.md"], to: site.config)
        let command = outbox(with: "\(Self.domain)/blog/old-post?utm_source=fediverse", sent: site.network)
        let outcomes = await backfill(site, at: newBase, with: command)
        #expect(outcomes.map(\.canonicalURL) == ["\(Self.domain)/blog/written-by-hand/"])
        #expect(ActivityPubOutboxLedger.load(from: site.config)?.entries.map(\.activityID).contains("made") == true)
    }

    @Test("a Micropub post that only the old address's outbox has is added at the domain")
    func outboxLacksMicropubPost() async throws {
        let site = try makeSite()
        defer { site.remove() }
        try MicropubContentCommitter.writeSyncState(
            ["\(Self.old)/blog/old-post": "src/content/blog/old-post.md"], to: site.config)
        let outcomes = await backfill(site, at: newBase, with: outbox(with: "\(Self.domain)/blog/other", sent: site.network))
        #expect(outcomes.map(\.canonicalURL) == ["\(Self.domain)/blog/old-post/"])
    }

    @Test("a Micropub post waits for the next publish when the outbox can't be read, and the others don't")
    func outboxUnreadable() async throws {
        let site = try makeSite()
        defer { site.remove() }
        try site.write("written-by-hand", body: "Hello.")
        try MicropubContentCommitter.writeSyncState(
            ["\(Self.domain)/blog/old-post": "src/content/blog/old-post.md"], to: site.config)
        let unreadable = ActivityPubOutboxBackfill { request in
            guard request.httpMethod == "POST" else { throw URLError(.timedOut) }
            return try site.network.respond(request)
        }
        let outcomes = await backfill(site, at: newBase, with: unreadable)
        #expect(outcomes.map(\.canonicalURL) == ["\(Self.domain)/blog/written-by-hand/"])
    }

    @Test("a domain written with a capital letter isn't taken for a redirect")
    func outboxHostCase() async throws {
        let site = try makeSite()
        defer { site.remove() }
        let lowercased = ActivityPubOutboxBackfill { request in
            let url = try #require(request.url.flatMap { URL(string: $0.absoluteString.lowercased()) })
            return (Data("{}".utf8), try #require(
                HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)))
        }
        let outcomes = await backfill(site, at: try #require(URL(string: "https://Example.com")), with: lowercased)
        #expect(outcomes.map(\.accepted) == [true])
    }

    @Test("a post isn't recorded as in the outbox when the address sent the request to another one")
    func outboxRedirect() async throws {
        let site = try makeSite()
        defer { site.remove() }
        let redirected = ActivityPubOutboxBackfill { request in
            let page = try #require(URL(string: "https://www.example.com/users/site/outbox?skipDelivery=1"))
            return (Data("{}".utf8), try #require(
                HTTPURLResponse(url: page, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let outcomes = await backfill(site, at: newBase, with: redirected)
        #expect(outcomes.map(\.accepted) == [false])
        #expect(ActivityPubOutboxLedger.load(from: site.config)?.entries == [])
    }

    @Test("the outbox's token isn't sent to an address that isn't confirmed")
    func outboxAtAnUnconfirmedAddress() async throws {
        let site = try makeSite()
        defer { site.remove() }
        await backfill(site, at: newBase, confirmed: false)
        #expect(site.network.requests.isEmpty)
        #expect(ActivityPubOutboxLedger.load(from: site.config)?.entries == [])
        await backfill(site, at: newBase)
        #expect(site.network.requests.count == 1)
    }

    /// What Cloudflare lists for the account: `zones` that are active, and the Worker of each domain.
    private struct Account: Sendable {
        var zones = ["example.com"]
        var workers = ["example.com": "news"]

        func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            #expect(request.httpMethod == "GET")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let result: [[String: String]] = switch url.lastPathComponent {
            case "zones": zones.map { ["id": "zone-\($0)", "name": $0, "status": "active"] }
            case "domains":
                workers.filter { domain in query.contains { $0.value == domain.key } }
                    .map { ["hostname": $0.key, "service": $0.value] }
            default: [["id": "account", "name": "dwk"]]
            }
            let body = try JSONSerialization.data(withJSONObject: ["success": true, "errors": [], "result": result])
            return (body, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }

    @Test("an address is confirmed only while Cloudflare has the domain on this site's Worker", arguments: [
        (domain, Account(), true),
        ("https://www.example.com", Account(), true),
        // Attached to another Worker, or to none.
        (domain, Account(workers: ["example.com": "other"]), false),
        (domain, Account(workers: [:]), false),
        // The domain moved away: Cloudflare still lists the attachment, but the zone isn't active.
        (domain, Account(zones: []), false),
    ] as [(String, Account, Bool)])
    private func confirmed(address: String, account: Account, leadsToSite: Bool) async throws {
        let site = try writeSiteTree(prefix: "social-address", [".site-config": "CF_PROJECT_NAME=news\n"])
        defer { try? FileManager.default.removeItem(at: site) }
        let command = CustomDomainAttachCommand(client: HTTPCloudflareClient(transport: { try account.respond($0) }))
        let answer = await command.leadsToSite(try #require(URL(string: address)), siteDirectory: site, apiToken: "token")
        #expect(answer == leadsToSite)
    }

    @discardableResult
    private func backfill(
        _ site: Site, at base: URL, with command: ActivityPubOutboxBackfill? = nil, confirmed: Bool = true
    ) async -> [ActivityPubOutboxBackfill.Outcome] {
        await (command ?? ActivityPubOutboxBackfill { try site.network.respond($0) }).backfill(
            siteID: "s", siteDirectory: site.source, configDirectory: site.config, siteBase: base,
            secretStore: InMemorySecretStore(token: "token", account: SecretAccounts.activityPubPublishToken(siteID: "s")),
            confirmAddress: { confirmed })
    }

    @Test("a publish uses the domain once an earlier publish attached it, else the address it printed", arguments: [
        ("", old),
        ("SITE_URL=https://renamed.me.workers.dev\n", old),
        // Chosen, but not attached yet.
        ("SITE_URL=\(old)\nDOMAIN=example.com\n", old),
        ("DOMAIN=example.com\n", old),
        // Attached.
        ("SITE_URL=\(old)\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", domain),
        ("SITE_URL=https://www.example.com\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", "https://www.example.com"),
        // The old domain still serves the site while the new one isn't attached.
        ("SITE_URL=https://old.example\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=old.example\n", "https://old.example"),
        // The outbox's token must not go over http.
        ("SITE_URL=http://example.com\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n", old),
    ])
    func address(config: String, address: String) throws {
        let site = try writeSiteTree(prefix: "social-address", [".site-config": config])
        defer { try? FileManager.default.removeItem(at: site) }
        let details = SitePublishDetails(settings: SiteSettings(), siteDirectory: site)
        #expect(details.socialAddress(deployedAt: oldBase).absoluteString == address)
    }
}
