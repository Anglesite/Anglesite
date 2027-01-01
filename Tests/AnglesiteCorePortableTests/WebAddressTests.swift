import Foundation
import Testing
@testable import AnglesiteCore

/// ``WebAddress`` against the URL Standard's own test data, which every browser is tested with. The
/// files in `Fixtures/WebPlatformTests` come unchanged from `url/resources` of
/// <https://github.com/web-platform-tests/wpt>; to update, copy them again.
struct WebAddressTests {
    /// The test cases of a file. A lone half of a surrogate pair, which JavaScript strings can hold
    /// and Swift strings can't, becomes U+FFFD, as it does in the standard.
    private static func cases(_ name: String) throws -> [[String: Any]] {
        let file = try #require(Bundle.module.url(
            forResource: name, withExtension: "json", subdirectory: "Fixtures/WebPlatformTests"))
        let pair = #/(\\u[dD][89aAbB]\h\h\\u[dD][c-fC-F]\h\h)|\\u[dD][89a-fA-F]\h\h/#
        let text = try String(contentsOf: file, encoding: .utf8).replacing(pair) { match in
            match.output.1 ?? "\\uFFFD"
        }
        let all = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any])
        return all.compactMap { $0 as? [String: Any] }
    }

    @Test("reads every address of the standard's test data as a browser does")
    func urlTestData() throws {
        let cases = try Self.cases("urltestdata")
        #expect(cases.count > 900)
        for test in cases {
            let input = try #require(test["input"] as? String)
            let base = test["base"] as? String
            let comment = Comment(rawValue: "\(input.debugDescription) on \(base ?? "no base")")
            let baseAddress = base.flatMap { WebAddress($0) }
            let address = base != nil && baseAddress == nil ? nil : WebAddress(input, relativeTo: baseAddress)
            guard test["failure"] as? Bool != true else {
                #expect(address == nil, comment)
                continue
            }
            guard let address else {
                Issue.record("refused \(comment)")
                continue
            }
            func part(_ name: String) -> String? { test[name] as? String }
            func marked(_ mark: String, _ text: String?) -> String { text.flatMap { $0.isEmpty ? nil : mark + $0 } ?? "" }
            #expect(address.href == part("href"), comment)
            #expect(address.scheme + ":" == part("protocol"), comment)
            #expect(address.username == part("username"), comment)
            #expect(address.password == part("password"), comment)
            #expect(address.hostAndPort ?? "" == part("host"), comment)
            #expect(address.host ?? "" == part("hostname"), comment)
            #expect(address.port.map(String.init) ?? "" == part("port"), comment)
            #expect(address.path == part("pathname"), comment)
            #expect(marked("?", address.query) == part("search"), comment)
            #expect(marked("#", address.fragment) == part("hash"), comment)
            if let origin = part("origin"), address.isWeb { #expect(address.origin == origin, comment) }
            // What is written out reads back as the same address.
            #expect(WebAddress(address.href) == address, comment)
        }
    }

    @Test("converts international domain names as a browser does, or refuses them")
    func domainToASCII() throws {
        var refused: [String] = []
        for test in try Self.cases("toascii") {
            guard let input = test["input"] as? String, !input.isEmpty else { continue }
            let host = WebAddress("https://\(input)/x")?.host
            let expected = test["output"] as? String
            if host == nil, expected != nil { refused.append(input) } else { #expect(host == expected, "\(input)") }
        }
        // Foundation is stricter than the standard for a name with other letters than ASCII that also has an
        // empty label, one of more than 63 characters, or a hyphen where no registry allows one.
        #expect(refused.count <= 13, "\(refused)")
    }

    @Test("gives Foundation the same address", arguments: [
        ("https://example.com", "https://example.com/"),
        ("HTTPS://Example.COM:443/A b", "https://example.com/A%20b"),
        ("https:\\\\example.com\\a", "https://example.com/a"),
        // Foundation alone would make `%2520` of the first escape.
        ("https://example.com/a%20b c", "https://example.com/a%20b%20c"),
        ("https://example.com/a|b[1]%zz;c?d[]=^#e|f", "https://example.com/a%7Cb%5B1%5D%25zz;c?d%5B%5D=%5E#e%7Cf"),
        ("https://Bücher.example/é", "https://xn--bcher-kva.example/%C3%A9"),
        ("http://[2001:DB8::0:1]:8080/", "http://[2001:db8::1]:8080/"),
        ("https://me:p%40ss@example.com/", "https://me:p%40ss@example.com/"),
        ("mailto:a@example.com", "mailto:a@example.com"),
    ])
    func foundationURL(text: String, expected: String) {
        #expect(URL(webAddress: text)?.absoluteString == expected)
    }

    @Test("resolves a relative address")
    func relative() throws {
        let page = try #require(URL(string: "https://example.com/blog/post?x=1#top"))
        #expect(URL(webAddress: "../a.png", relativeTo: page)?.absoluteString == "https://example.com/a.png")
        #expect(URL(webAddress: " \n/a\tb.png ", relativeTo: page)?.absoluteString == "https://example.com/ab.png")
        #expect(URL(webAddress: "//cdn.example/a", relativeTo: page)?.absoluteString == "https://cdn.example/a")
        #expect(URL(webAddress: "/\\cdn.example/a", relativeTo: page)?.host == "cdn.example")
        #expect(URL(webAddress: "?y=2", relativeTo: page)?.absoluteString == "https://example.com/blog/post?y=2")
        #expect(URL(webAddress: "a.png") == nil)
        #expect(URL(webAddress: " \n", relativeTo: page) == nil)
    }

    // MARK: - Where the app uses it

    @Test("a web address field takes what a browser opens, and nothing else", arguments: [
        ("https://example.com/post", true), ("https:\\\\example.com\\post", true), ("https:/example.com/post", false), ("https:example.com", false), ("http:/example.com", false), ("https://Bücher.example", true),
        ("https://example.com/a|b", true), ("https://example.com:65535/", true),
        ("https://example.com:65536/", false), ("https://exa mple.com/", false), ("https://example.com/a\nb: c", false),
        ("https://1.2.3.256/", false), ("https://a<b.example/", false), ("mailto:a@example.com", false), ("example.com", false), ("", false),
    ])
    func addressField(text: String, isAddress: Bool) {
        #expect(ContentFieldValidation.isAbsoluteURL(text) == isAddress)
    }

    @Test("a site on an international domain is at its own address in both spellings")
    func internationalDomain() {
        let config = "SITE_URL=https://www.xn--bcher-kva.example\nDOMAIN=Bücher.example\nCF_DOMAIN_ATTACHED=Bücher.example\n"
        #expect(SiteAddress.published(in: config) == "https://www.xn--bcher-kva.example")
        #expect(SiteAddress.homePage(in: config) == "https://www.xn--bcher-kva.example/")
        #expect(LinkArchiveKeeper.siteNames(in: "Bücher.example") == ["xn--bcher-kva.example"])
        #expect(LinkArchiveKeeper.isExcluded("https://blog.bücher.example/", by: ["xn--bcher-kva.example"]))
    }

    @Test("the checks of an international domain accept both spellings")
    func internationalDomainChecks() {
        let domain = "bücher.example", www = "www.bücher.example"
        let config = "SITE_URL=https://www.xn--bcher-kva.example\nDOMAIN=\(domain)\nCF_DOMAIN_ATTACHED=\(domain)\n"
        #expect(MainAddressAudit.mainAddress(domain: domain, config: config) == www)
        #expect(MainAddressAudit.evaluate(
            domain: domain, main: www, landing: "www.xn--bcher-kva.example", wwwLanding: "www.xn--bcher-kva.example").isEmpty)
        #expect(MainAddressAudit.evaluate(
            domain: domain, main: www, landing: "xn--bcher-kva.example", wwwLanding: "www.xn--bcher-kva.example").count == 1)
        #expect(EmbedAddress.parse("https://Bücher.example/classes", siteHost: domain) == .failure(.ownSite))
    }

    @Test("a license keeps only an address that is the same on every page", arguments: [
        ("https://example.com/license", true), ("/license/", true), ("https:/example.com/license", false), ("https:example.com", false),
        ("//example.com/license", false), ("/\\example.com", false), ("license.html", false), ("javascript:alert(1)", false),
    ])
    func license(text: String, isSafe: Bool) {
        #expect(LicenseRef.isSafeLicenseURL(text) == isSafe)
    }

    @Test("an empty feed link isn't a feed")
    func emptyFeedLink() throws {
        let page = try #require(URL(string: "https://example.com/blog/"))
        let html = """
            <link rel="alternate" type="application/rss+xml" href=""><link rel="alternate" type="application/rss+xml" href="feed.xml">
            """
        #expect(FeedEndpointDiscovery.feedURLs(in: html, base: page, types: ["application/rss+xml"]).map(\.absoluteString)
            == ["https://example.com/blog/feed.xml"])
    }

    @Test("an import sees one page behind the ways to write its address")
    func importKeys() {
        for same in ["https://bücher.example/%7Eme/a b/", "HTTPS://XN--bcher-kva.example:443/%7Eme/x/../a%20b#top", "https:\\\\bücher.example\\%7Eme\\a b"] {
            #expect(ImportSnapshot.normalizeURL(same) == "https://xn--bcher-kva.example/%7Eme/a%20b", "\(same)")
        }
        #expect(ImportSnapshot.normalizeURL("https://example.com") == "https://example.com/")
        #expect(ImportSnapshot.normalizeURL("/about/") == "/about")
    }

    @Test("an import downloads only from public addresses")
    func downloads() throws {
        for address in [
            "https://example.com/a.png", "https://fcbarcelona.example/a.png", "https://10.example.com/", "http://8.8.8.8/", "http://172.32.0.1/",
            "http://[2001:db8::1]/", "http://[::ffff:8.8.8.8]/",
        ] { #expect(WXRAssetDownloader.isSafe(try #require(URL(string: address))), "\(address)") }
        for address in [
            "ftp://example.com/", "http://localhost/", "http://LOCALHOST./", "http://a.localhost/", "http://127.0.0.1/", "http://10.1.2.3/", "http://192.168.1.1/",
            "http://172.16.0.1/", "http://169.254.1.1/", "http://0.0.0.0/", "http://[::1]/", "http://[::]/", "http://[fe80::1]/", "http://[fd00::1]/",
            "http://127.1/", "http://[::ffff:127.0.0.1]/", "http://[0:0:0:0:0:0:0:1]/",
        ] { #expect(!WXRAssetDownloader.isSafe(try #require(URL(string: address))), "\(address)") }
    }
}
