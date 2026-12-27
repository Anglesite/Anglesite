// The site's main address leads to where the site is published (#1994).
import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

@Suite("The site's address leads to the host it is published on (#1994)")
struct SiteHostAuditTests {
    private static let domain = "example.com"
    private static let attached = "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\nCF_PROJECT_NAME=news\n"
    private static let cloudflareAddress = "104.21.7.9"
    private static let elsewhere = "203.0.113.7"

    private struct DNS: PublicDNSLooking {
        var addresses: [String: [String]] = [:]
        var nameservers: [String]?
        func addresses(of host: String) async -> [String]? { addresses[host] }
        func nameservers(of domain: String) async -> [String]? { nameservers }
    }

    private struct Landing: LandingAddressProbing {
        var hosts: [String: String] = [:]
        func landingHost(from host: String) async -> String? { hosts[host] }
    }

    private struct Headers: ServedHeadersProbing {
        var headers: [String: String]?
        func fetchHeaders(domain: String) async -> [String: String]? { headers }
    }

    /// What Cloudflare and the internet answer. As it stands, the site isn't connected any more
    /// and an old server answers at its address.
    private struct World {
        var config = SiteHostAuditTests.attached
        var gitHubOwner: String?
        var workers: [String: String] = [:]
        var routes: [WorkerRoute]? = []
        var scripts = ["news", "shop"]
        var records = [SiteHostAuditTests.record("A", SiteHostAuditTests.elsewhere)]
        var dns = DNS()
        var landing = Landing()
        var headers: [String: String]?
    }

    private static func record(
        _ type: String, _ content: String, name: String = domain, proxied: Bool = true
    ) -> DNSRecord {
        DNSRecord(id: "\(name) \(content)", type: type, name: name, content: content, ttl: 1, proxied: proxied)
    }

    private func findings(_ world: World) async throws -> [DomainConfigAudit.Finding] {
        let site = try writeSiteTree(prefix: "site-host", [".site-config": world.config])
        defer { try? FileManager.default.removeItem(at: site) }
        let reader = StubCloudflareReader(), writer = StubCloudflareWriter()
        reader.workerNames = world.scripts
        reader.routes = world.routes
        writer.attachedWorkers = world.workers
        var declared = DomainConfig(domain: .init(hostname: Self.domain))
        if let owner = world.gitHubOwner {
            declared.deployTarget = GitHubPagesDeployTarget.id
            declared.githubPages = .init(owner: owner, repo: "site")
        }
        let wrong = await SiteHostAudit.wrongHost(
            declared: declared, domain: Self.domain, zoneID: "z1", records: world.records,
            sourceDirectory: site, apiToken: "t",
            sources: .init(
                reader: reader, writer: writer, publicDNS: world.dns,
                landingProbe: world.landing, headersProbe: Headers(headers: world.headers)))
        #expect(wrong.map { $0.finding.title.hasPrefix($0.host) } != false)
        let found = [wrong?.finding].compactMap(\.self)
        #expect(found.allSatisfy { $0.category == .dns && $0.remediation == .informational })
        return found
    }

    private func titles(_ change: (inout World) -> Void) async throws -> [String] {
        var world = World()
        change(&world)
        return try await findings(world).map(\.title)
    }

    // MARK: - Cloudflare

    @Test("an address attached to the site's Worker is right, whatever its records say")
    func attachedToSite() async throws {
        #expect(try await titles { $0.workers = ["example.com": "news"] }.isEmpty)
        // A second Worker in front of the site is the owner's own arrangement.
        #expect(try await titles {
            $0.workers = ["example.com": "news"]
            $0.routes = [.init(pattern: "example.com/*", script: "shop")]
        }.isEmpty)
    }

    @Test("a route to the site's Worker is right too", arguments: [
        "example.com/*", "*example.com/*", "https://example.com/*", "Example.com/blog/*", "example.com", "*/*",
    ])
    func routedToSite(pattern: String) async throws {
        #expect(try await titles { $0.routes = [.init(pattern: pattern, script: "news")] }.isEmpty)
        #expect(try await titles {
            $0.routes = [.init(pattern: pattern, script: "news")]
            $0.workers = ["example.com": "shop"]
        }.isEmpty)
    }

    @Test("an address on another Worker is reported by that Worker's name")
    func otherWorker() async throws {
        var world = World()
        world.workers = ["example.com": "shop"]
        var found = try await findings(world)
        #expect(found.map(\.title) == ["example.com leads to another site"])
        #expect(found.first?.detail.contains("“shop”") == true)
        // Also when that site sends visitors on, which isn't this site's redirect to remove.
        world.landing = Landing(hosts: ["example.com": "www.example.com"])
        #expect(try await findings(world).count == 1)

        world = World()
        world.routes = [.init(pattern: "*example.com/*", script: "blog"), .init(pattern: "example.com/shop/*", script: "shop")]
        found = try await findings(world)
        #expect(found.map(\.title) == ["example.com leads to another site"])
        #expect(found.first?.detail.contains("“blog”") == true)
    }

    @Test("an address that no Worker answers is reported with where it leads")
    func notConnected() async throws {
        var world = World()
        #expect(try await findings(world).map(\.title) == ["example.com isn't connected to your site"])
        #expect(try await findings(world).first?.detail.contains(Self.elsewhere) == true)
        // A more specific route can keep Workers away from the page.
        world.routes = [.init(pattern: "*example.com/*", script: "shop"), .init(pattern: "https://example.com/*", script: nil)]
        #expect(try await findings(world).map(\.title) == ["example.com isn't connected to your site"])
        // A placeholder is no place to name.
        world = World()
        world.records = [Self.record("AAAA", "100::")]
        let found = try await findings(world)
        #expect(found.map(\.title) == ["example.com isn't connected to your site"])
        #expect(found.first?.detail.contains("100::") == false)
    }

    @Test("routes count only at an address that Cloudflare answers for")
    func dnsOnly() async throws {
        var world = World()
        world.records = [Self.record("A", Self.elsewhere, proxied: false)]
        world.routes = [.init(pattern: "example.com/*", script: "news")]
        var found = try await findings(world)
        #expect(found.map(\.title) == ["example.com isn't connected to your site"])
        #expect(found.first?.detail.contains(Self.elsewhere) == true)
        #expect(found.first?.detail.contains("turn on its proxy") == true)

        world.routes = [.init(pattern: "example.com/*", script: "shop")]
        found = try await findings(world)
        #expect(found.map(\.title) == ["example.com isn't connected to your site"])
        #expect(found.first?.detail.contains(Self.elsewhere) == true)
        #expect(found.first?.detail.contains("shop") == false)
    }

    @Test("the steps back leave nothing in the way of the site's own connection")
    func stepsBack() async throws {
        // A route's record stays when the route goes. A custom domain's goes with it.
        var world = World()
        world.routes = [.init(pattern: "example.com/*", script: "blog")]
        world.records = [Self.record("CNAME", "old.example.net")]
        #expect(try await findings(world).first?.detail.contains("remove the DNS record for example.com") == true)
        // The route's Worker runs first, and both have to go.
        world.workers = ["example.com": "shop"]
        world.records = [Self.record("AAAA", "100::")]
        let detail = try #require(try await findings(world).first?.detail)
        #expect(detail.contains("(blog)") && detail.contains("from “blog” and “shop”"))
        #expect(!detail.contains("DNS record"))
        // A `*` record can serve other addresses too.
        world = World()
        world.config = Self.attached + "SITE_URL=https://www.example.com\n"
        world.records = [Self.record("A", Self.elsewhere, name: "*.example.com")]
        #expect(try await findings(world).first?.detail.contains("DNS record") == false)
    }

    @Test("an owner who made www the main address in the dashboard gets no alarm here")
    func movedToWWW() async throws {
        #expect(try await titles {
            $0.landing = Landing(hosts: ["example.com": "www.example.com"])
        }.isEmpty)
        // The same when the redirect couldn't be followed.
        #expect(try await titles { $0.workers = ["www.example.com": "news"] }.isEmpty)
        // But not when a page of another host shows at the address.
        #expect(try await titles {
            $0.workers = ["www.example.com": "news"]
            $0.landing = Landing(hosts: ["example.com": "example.com"])
        } == ["example.com isn't connected to your site"])
    }

    @Test("a site whose links use www is checked there")
    func mainIsWWW() async throws {
        let config = Self.attached + "SITE_URL=https://www.example.com\n"
        #expect(try await titles {
            $0.config = config
            $0.workers = ["www.example.com": "news", "example.com": "shop"]
        }.isEmpty)
        #expect(try await titles {
            $0.config = config
            $0.workers = ["example.com": "news", "www.example.com": "shop"]
        } == ["www.example.com leads to another site"])
        #expect(try await titles {
            $0.config = config
            $0.records = [Self.record("A", Self.elsewhere, name: "*.example.com")]
        } == ["www.example.com isn't connected to your site"])
    }

    @Test("what can't be known is no finding")
    func dontKnow() async throws {
        // Not attached to the site yet, or never published.
        #expect(try await titles { $0.config = "DOMAIN=example.com\nCF_PROJECT_NAME=news\n" }.isEmpty)
        #expect(try await titles { $0.config = "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n" }.isEmpty)
        // The routes can't be read.
        #expect(try await titles { $0.routes = nil }.isEmpty)
        // The account that was asked isn't the one with the site.
        #expect(try await titles { $0.scripts = ["shop"] }.isEmpty)
        #expect(try await titles { $0.scripts = []; $0.workers = ["example.com": "shop"] }.isEmpty)
        // No record: the address leads nowhere, which another check reports.
        #expect(try await titles { $0.records = [Self.record("MX", "mail.example.com")] }.isEmpty)
    }

    @Test("nameservers that left Cloudflare are reported only when the address agrees", arguments: [
        ([elsewhere], ["ns1.host.example", "ns2.host.example"], true),
        // Cloudflare's addresses: a site there, or a company's own nameserver names.
        ([cloudflareAddress], ["ns1.example.com"], false),
        (["2606:4700:3033::6815:709"], ["ns1.host.example"], false),
        ([elsewhere, cloudflareAddress], ["ns1.host.example"], false),
        // Cloudflare's nameservers: an address that the list of ranges doesn't have.
        ([elsewhere], ["ada.ns.cloudflare.com", "bob.ns.cloudflare.com"], false),
        // No answer.
        (nil, ["ns1.host.example"], false),
        ([], ["ns1.host.example"], false),
        ([elsewhere], nil, false),
        ([elsewhere], [], false),
    ] as [([String]?, [String]?, Bool)])
    func nameservers(addresses: [String]?, nameservers: [String]?, reported: Bool) async throws {
        var world = World()
        world.workers = ["example.com": "news"]
        world.dns = DNS(addresses: ["example.com": addresses].compactMapValues(\.self), nameservers: nameservers)
        let found = try await findings(world)
        #expect(found.map(\.title) == (reported ? ["example.com leads to another host"] : []))
        #expect(found.allSatisfy { $0.detail.contains(Self.elsewhere) && $0.detail.contains("ns1.host.example") })
    }

    // MARK: - GitHub Pages

    @Test("a record that leads to GitHub Pages is right", arguments: [
        [record("A", "185.199.108.153"), record("A", "185.199.111.153")],
        [record("AAAA", "2606:50c0:8001::153", proxied: false)],
        [record("CNAME", "someone.github.io")],
        [record("CNAME", "Someone.GitHub.io.")],
        // Through another name, in the zone or outside it.
        [record("CNAME", "pages.example.com"), record("A", "185.199.109.153", name: "pages.example.com")],
        [record("CNAME", "alias.example.net")],
    ])
    func gitHubPages(records: [DNSRecord]) async throws {
        #expect(try await titles {
            $0.gitHubOwner = "someone"
            $0.config = ""
            $0.records = records
            $0.dns.addresses["alias.example.net"] = ["185.199.110.153"]
        }.isEmpty)
    }

    @Test("a record that leads to another host is reported")
    func notGitHubPages() async throws {
        for proxied in [true, false] {
            var world = World()
            world.gitHubOwner = "someone"
            world.config = ""
            world.records = [Self.record("A", Self.elsewhere, proxied: proxied)]
            let found = try await findings(world)
            #expect(found.map(\.title) == ["example.com doesn't lead to your site"])
            #expect(found.first?.detail.contains(Self.elsewhere) == true)
            #expect(found.first?.detail.contains("someone.github.io") == true)
        }
        #expect(try await titles {
            $0.gitHubOwner = "someone"
            $0.records = [Self.record("CNAME", "shops.example.net")]
            $0.dns.addresses["shops.example.net"] = [Self.elsewhere]
        } == ["example.com doesn't lead to your site"])
        // The site moved to GitHub Pages, and its domain stayed on the old Worker.
        #expect(try await titles {
            $0.gitHubOwner = "someone"
            $0.records = [Self.record("AAAA", "100::")]
            $0.workers = ["example.com": "news"]
        } == ["example.com leads to another site"])
    }

    @Test("an address on GitHub Pages that may be right is no finding")
    func gitHubPagesDontKnow() async throws {
        func quiet(_ change: (inout World) -> Void) async throws {
            #expect(try await titles { $0.gitHubOwner = "someone"; change(&$0) }.isEmpty)
        }
        // Not published there yet.
        #expect(try await titles { $0.gitHubOwner = "" }.isEmpty)
        try await quiet { $0.records = [] }
        // An alias that can't be followed, and two that name each other.
        try await quiet { $0.records = [Self.record("CNAME", "alias.example.net")] }
        try await quiet {
            $0.records = [Self.record("CNAME", "a.example.com"), Self.record("CNAME", "example.com", name: "a.example.com")]
        }
        // Cloudflare's own address, which can pass visitors on.
        try await quiet { $0.records = [Self.record("A", Self.cloudflareAddress, proxied: false)] }
        try await quiet {
            $0.records = [Self.record("CNAME", "alias.example.net", proxied: false)]
            $0.dns.addresses["alias.example.net"] = [Self.cloudflareAddress]
        }
        // A Worker or a rule decides.
        try await quiet { $0.routes = [.init(pattern: "example.com/*", script: "front")] }
        try await quiet { $0.routes = nil }
        try await quiet { $0.records = [Self.record("A", "192.0.2.1")] }
        // It sends visitors on, which another check reports.
        try await quiet { $0.landing = Landing(hosts: ["example.com": "www.example.com"]) }
        // Another service stands in front of GitHub.
        try await quiet { $0.headers = ["X-GitHub-Request-Id": "1"] }
    }

    // MARK: - What it reads

    @Test("a route matches hosts and home pages as Cloudflare does", arguments: [
        ("example.com/*", true, true), ("example.com", true, true), ("example.com/", true, true),
        ("example.com*", true, true), ("*example.com/*", true, true), ("*/*", true, true), ("*", true, true),
        ("http://example.com/*", true, true), ("example.com/blog*", true, false),
        ("*.example.com/*", false, false), ("www.example.com/*", false, false),
    ])
    func routes(pattern: String, host: Bool, homePage: Bool) {
        let route = WorkerRoute(pattern: pattern, script: "news")
        #expect(route.matches(host: "example.com") == host)
        #expect(route.matchesHomePage(of: "example.com") == homePage)
    }

    @Test("whose address it is", arguments: [
        ("104.16.0.0", true), ("104.23.255.255", true), ("104.28.0.0", false), ("172.71.3.4", true),
        ("172.72.0.0", false), ("2a06:98c7::1", true), ("2a06:98c8::1", false), ("::ffff:104.16.0.1", false),
        ("example.com", false), ("", false),
    ])
    func addresses(address: String, isCloudflare: Bool) {
        #expect(HostAddress.isAddress(address, in: HostAddress.cloudflare) == isCloudflare)
    }

    @Test("every listed range is read")
    func ranges() {
        #expect(HostAddress.cloudflare.count == 22)
        #expect(HostAddress.gitHubPages.count == 8)
        #expect(HostAddress.placeholder.count == 2)
        for text in ["104.16.0.0", "104.16.0.0/33", "host/8", "2400::/129"] { #expect(HostAddress.Range(text) == nil) }
    }

    private static func dns(status: Int = 200, _ answers: [String: String]) -> PublicDNSLookup {
        PublicDNSLookup(transport: { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/dns-json")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let question = ["name", "type"].compactMap { name in query.first { $0.name == name }?.value }.joined(separator: " ")
            let body = try #require(answers[question], "unexpected question: \(question)")
            return (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
        })
    }

    @Test("the public resolver's answers are read, without the aliases on the way")
    func publicDNS() async {
        let dns = Self.dns([
            "example.com A": #"{"Status":0,"Answer":[{"type":5,"data":"a.example.net."},{"type":1,"data":"203.0.113.7"}]}"#,
            "example.com AAAA": #"{"Status":0}"#,
            "example.com NS": #"{"Status":0,"Answer":[{"type":2,"data":"Ada.NS.cloudflare.com."}]}"#,
            "gone.example A": #"{"Status":3}"#, "gone.example AAAA": #"{"Status":3}"#,
            "half.example A": #"{"Status":0,"Answer":[{"type":1,"data":"203.0.113.7"}]}"#, "half.example AAAA": #"{"Status":2}"#,
        ])
        #expect(await dns.addresses(of: "example.com") == ["203.0.113.7"])
        #expect(await dns.nameservers(of: "example.com") == ["ada.ns.cloudflare.com"])
        #expect(await dns.addresses(of: "gone.example") == [])
        #expect(await dns.addresses(of: "half.example") == nil)
        #expect(await Self.dns(status: 500, ["example.com NS": "{}"]).nameservers(of: "example.com") == nil)
    }

    @Test("the zone's routes are read from Cloudflare, with those that have no Worker")
    func readsRoutes() async throws {
        let client = HTTPCloudflareClient(transport: { request in
            let url = try #require(request.url)
            #expect(url.path.hasSuffix("/zones/z1/workers/routes"))
            let body = #"{"success":true,"errors":[],"result":[{"id":"1","pattern":"example.com/*","script":"news"},{"id":"2","pattern":"example.com/x"}]}"#
            return (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        #expect(try await client.workerRoutes(zoneID: "z1", apiToken: "t") == [
            WorkerRoute(pattern: "example.com/*", script: "news"), WorkerRoute(pattern: "example.com/x", script: nil),
        ])
    }
}
