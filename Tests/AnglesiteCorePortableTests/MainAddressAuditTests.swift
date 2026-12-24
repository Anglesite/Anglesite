// The other ways to type a site's address lead to the domain its owner declared (#1994).
import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

@Suite("The site's other addresses lead to its main one (#1994)")
struct MainAddressAuditTests {
    @Test("where the main address and www lead", arguments: [
        // Both right, or no answer.
        ("example.com", "example.com", nil),
        ("EXAMPLE.com", "Example.com", nil),
        (nil, nil, nil),
        ("example.com", nil, nil),
        // www keeps the visitor, or sends them to another site.
        ("example.com", "www.example.com", "www.example.com doesn't lead to your main address"),
        (nil, "www.example.com", "www.example.com doesn't lead to your main address"),
        ("example.com", "old.example.net", "www.example.com leads somewhere else"),
        // The main address itself leads away. One finding, not two: www is where it leads.
        ("www.example.com", "www.example.com", "Main address leads somewhere else"),
        ("parked.example.net", nil, "Main address leads somewhere else"),
    ] as [(String?, String?, String?)])
    func leads(landing: String?, wwwLanding: String?, title: String?) {
        let found = MainAddressAudit.evaluate(
            domain: "example.com", main: "example.com", landing: landing, wwwLanding: wwwLanding)
        #expect(found.map(\.title) == [title].compactMap(\.self))
        #expect(found.allSatisfy { $0.remediation == .informational })
    }

    @Test("the finding says that signing in can fail when the two addresses lead to each other (#2688)", arguments: [
        ("example.com", "www.example.com", nil, true),
        ("www.example.com", nil, "example.com", true),
        ("example.com", "parked.example.net", nil, false),
    ] as [(String, String?, String?, Bool)])
    func signInLoop(main: String, landing: String?, wwwLanding: String?, loops: Bool) {
        let found = MainAddressAudit.evaluate(
            domain: "example.com", main: main, landing: landing, wwwLanding: wwwLanding)
        #expect(found.map { $0.detail.contains("signing in with your site's address can fail") } == [loops])
    }

    @Test("a site whose links use www has that as its main address", arguments: [
        ("www.example.com", "www.example.com", nil),
        // Neither redirects: the bare domain should, and not the other way round.
        ("example.com", "www.example.com", "example.com doesn't lead to your main address"),
        ("example.com", "example.com", "Main address leads somewhere else"),
        ("old.example.net", "www.example.com", "example.com leads somewhere else"),
    ] as [(String?, String?, String?)])
    func mainIsWWW(landing: String?, wwwLanding: String?, title: String?) async throws {
        let config = Self.attached + "SITE_URL=https://www.example.com\n"
        #expect(MainAddressAudit.mainAddress(domain: "example.com", config: config) == "www.example.com")
        #expect(MainAddressAudit.mainAddress(domain: "example.com", config: Self.attached) == "example.com")
        let landings = ["example.com": landing, "www.example.com": wwwLanding].compactMapValues(\.self)
        #expect(try await titles(config: config, landing: Landing(hosts: landings)) == [title].compactMap(\.self))
    }

    // MARK: - The whole check

    private struct Landing: LandingAddressProbing {
        var hosts: [String: String] = ["example.com": "example.com", "www.example.com": "www.example.com"]
        func landingHost(from host: String) async -> String? { hosts[host] }
    }

    private struct Certificate: TLSCertificateProbing {
        var results: [String: TLSCertificateResult] = [:]
        func probe(host: String) async -> TLSCertificateResult { results[host] ?? .indeterminate }
    }

    private static let attached = "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n"

    private func titles(
        config: String = attached, www: DomainResolutionResult = .resolved, landing: Landing = Landing(),
        certificate: Certificate = Certificate(), live: CloudflareZoneState = StubCloudflareReader.cleanState,
        declared: DomainConfig = DomainConfig(domain: .init(hostname: "example.com"))
    ) async throws -> [String] {
        let site = try writeSiteTree(prefix: "main-address", [".site-config": config])
        defer { try? FileManager.default.removeItem(at: site) }
        return await MainAddressAudit.findings(
            declared: declared, live: live, domain: "example.com", www: www, sourceDirectory: site,
            landingProbe: landing, certificateProbe: certificate).map(\.title)
    }

    @Test("www is checked only when it resolves")
    func onlyResolvedWWW() async throws {
        #expect(try await titles() == ["www.example.com doesn't lead to your main address"])
        #expect(try await titles(www: .notResolved).isEmpty)
        #expect(try await titles(www: .indeterminate).isEmpty)
    }

    @Test("www with no usable certificate is reported, because it can't redirect anyone")
    func wwwCertificate() async throws {
        #expect(try await titles(
            landing: Landing(hosts: ["example.com": "example.com"]),
            certificate: Certificate(results: ["www.example.com": .problem(.nameMismatch)]))
            == ["Security certificate is for a different address"])
    }

    @Test("nothing is checked until the domain is attached to the site", arguments: [
        "", "DOMAIN=example.com\n", "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=old.example\n",
    ])
    func unattachedDomain(config: String) async throws {
        #expect(try await titles(config: config, live: StubCloudflareReader.defaultState).isEmpty)
    }

    @Test("Always Use HTTPS being off is reported, unless anglesite.json says what it should be")
    func secureRedirect() async throws {
        let good = Landing(hosts: ["example.com": "example.com", "www.example.com": "example.com"])
        let off = StubCloudflareReader.defaultState
        #expect(try await titles(landing: good).isEmpty)
        #expect(try await titles(landing: good, live: off) == ["Visitors aren't always moved to the secure address"])
        for setting in [true, false] {
            #expect(try await titles(landing: good, live: off, declared: DomainConfig(
                domain: .init(hostname: "example.com"), edge: .init(alwaysUseHTTPS: setting))).isEmpty)
        }
    }

    @Test("a site on GitHub Pages has its addresses checked, not Cloudflare's setting")
    func gitHubPages() async throws {
        #expect(try await titles(
            config: "", live: StubCloudflareReader.defaultState,
            declared: DomainConfig(domain: .init(hostname: "example.com"), deployTarget: GitHubPagesDeployTarget.id))
            == ["www.example.com doesn't lead to your main address"])
    }

    // MARK: - The probe

    @Test("a redirect counts whatever it ends in; without one, only a page that loads counts", arguments: [
        ("https://example.com/", 200, "example.com"),
        ("https://example.com/", 403, "example.com"),
        ("https://www.example.com/", 200, "www.example.com"),
        ("https://www.example.com/en/", 200, "www.example.com"),
        ("https://www.example.com/", 403, nil),
        ("https://www.example.com/", 522, nil),
    ] as [(String, Int, String?)])
    func probe(landed: String, status: Int, host: String?) async throws {
        let probe = HTTPLandingAddressProbe { request in
            #expect(request.url?.absoluteString == "https://www.example.com/")
            // Checking again after a fix must not repeat a redirect from the cache.
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            let url = try #require(URL(string: landed))
            return (Data(), try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
        }
        #expect(await probe.landingHost(from: "www.example.com") == host)
    }

    @Test("a request that fails is \"don't know\"")
    func probeFailure() async {
        let probe = HTTPLandingAddressProbe { _ in throw URLError(.timedOut) }
        #expect(await probe.landingHost(from: "www.example.com") == nil)
    }
}
