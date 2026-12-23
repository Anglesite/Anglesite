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

    private func syndicate(_ site: Site, from base: URL) async {
        let credentials = POSSECredentials(
            mastodon: .init(baseURL: URL(string: "https://mastodon.example")!, accessToken: "token"), bluesky: nil)
        await POSSESyndicationCommand(
            credentials: { _, _ in credentials }, transport: { try site.network.respond($0) }, logCenter: LogCenter()
        ).syndicate(siteID: "s", siteDirectory: site.source, configDirectory: site.config, siteBase: base)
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
        #expect(ActivityPubOutboxLedger.load(from: site.config) == nil)
    }

    @discardableResult
    private func backfill(
        _ site: Site, at base: URL, with command: ActivityPubOutboxBackfill? = nil
    ) async -> [ActivityPubOutboxBackfill.Outcome] {
        await (command ?? ActivityPubOutboxBackfill { try site.network.respond($0) }).backfill(
            siteID: "s", siteDirectory: site.source, configDirectory: site.config, siteBase: base,
            secretStore: InMemorySecretStore(token: "token", account: SecretAccounts.activityPubPublishToken(siteID: "s")))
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
