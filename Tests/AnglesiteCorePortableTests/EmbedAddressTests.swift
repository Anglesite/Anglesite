import AnglesiteCore
import Foundation
import Testing

/// #2944: what the owner pastes for an Embed block. `src/lib/embed-frame.test.ts` in the template has the
/// same rules for the site's own build.
struct EmbedAddressTests {
    private static func parse(_ text: String, siteHost: String? = nil) -> Result<EmbedAddress, EmbedAddress.Problem> {
        EmbedAddress.parse(text, siteHost: siteHost)
    }

    @Test("takes an address as it is", arguments: [
        ("https://calendar.example.com/embed?src=a%40b&mode=week", "https://calendar.example.com/embed?src=a%40b&mode=week"),
        ("  https://calendar.example.com/embed\n", "https://calendar.example.com/embed"),
        ("//calendar.example.com/embed", "https://calendar.example.com/embed"),
        ("calendar.example.com/embed", "https://calendar.example.com/embed"),
    ])
    func address(text: String, expected: String) throws {
        let address = try Self.parse(text).get()
        #expect(address.url.absoluteString == expected)
        #expect(address.host == "calendar.example.com")
        #expect(address.title == nil)
    }

    @Test("keeps only the address and the title of an embed code")
    func embedCode() throws {
        let code = """
            <div style="width:100%"><!-- calendar --><IFRAME width="800" data-src="https://other.example/"
              onload="if (a > b) track()" title='Classes &amp; events' allow="camera"
              src="https://calendar.example.com/embed?a=1&amp;b=2" frameborder=0></IFRAME>
            <script src="https://calendar.example.com/resize.js"></script></div>
            """
        let address = try Self.parse(code).get()
        #expect(address.url.absoluteString == "https://calendar.example.com/embed?a=1&b=2")
        #expect(address.title == "Classes & events")
        #expect(try Self.parse("<iframe src=//maps.example.com/embed></iframe>").get().host == "maps.example.com")
    }

    @Test("says why it can't use the text", arguments: [
        ("", EmbedAddress.Problem.notAnAddress), ("our calendar", .notAnAddress), ("calendar", .notAnAddress),
        ("webcal://calendar.example.com/a.ics", .notAnAddress), ("javascript:alert(1)", .notAnAddress),
        ("https://localhost/", .notAnAddress), ("https://127.0.0.1/", .notAnAddress), ("https://calendar.example.com:8443/", .notAnAddress),
        ("https://me:secret@calendar.example.com/", .notAnAddress), ("https://calendar.example.com\\@evil.example/", .notAnAddress),
        ("<iframe></iframe>", .notAnAddress), ("<iframe src=\"javascript:alert(1)\"></iframe>", .notAnAddress), ("<iframe src=\"", .notAnAddress),
        ("<iframes src=\"https://calendar.example.com/\">", .notAnAddress),
        ("http://calendar.example.com/", .notSecure), ("<iframe src='http://calendar.example.com/'></iframe>", .notSecure),
        ("<script src=\"https://calendar.example.com/widget.js\"></script><div data-id=\"1\"></div>", .scriptOnly),
        ("<blockquote>A post</blockquote><script async src=\"https://social.example/embed.js\"></script>", .scriptOnly),
        ("https://shop.example/classes", .ownSite),
    ])
    func problems(text: String, expected: EmbedAddress.Problem) {
        #expect(Self.parse(text, siteHost: "Shop.example") == .failure(expected))
    }

    @Test("another host of the same domain is another site")
    func subdomain() throws {
        #expect(try Self.parse("https://calendar.shop.example/", siteHost: "shop.example").get().host == "calendar.shop.example")
    }

    @Test("only a host name can go into the security policy")
    func hosts() {
        for host in ["calendar.example.com", "xn--bcher-kva.example", "a-b.example.co.uk"] {
            #expect(EmbedAddress.isHost(host), "\(host)")
        }
        for host in ["", "*", "*.example.com", "example", "example.com;", "example.com *", "-a.example.com", "a..com", "example.c", "1.2.3.4", "Example.com"] {
            #expect(!EmbedAddress.isHost(host), "\(host)")
        }
    }

    // MARK: - .site-config

    @Test("allows a service once, next to the site's other settings")
    func allow() {
        let one = SiteConfigFile.allowFrameHost("Calendar.example.com", in: "SITE_NAME=Shop\nSCRIPT_ALLOW=js.example.com\n")
        #expect(one == "SITE_NAME=Shop\nSCRIPT_ALLOW=js.example.com\nFRAME_ALLOW=calendar.example.com\n")
        #expect(SiteConfigFile.allowFrameHost("calendar.example.com", in: one) == one)
        let two = SiteConfigFile.allowFrameHost("maps.example.com", in: one)
        #expect(SiteConfigFile.frameHosts(in: two) == ["calendar.example.com", "maps.example.com"])
        #expect(SiteConfigFile.allowFrameHost("example.com; script-src *", in: two) == two)
    }

    @Test("takes the permission back, and the setting with the last one")
    func disallow() {
        let two = "FRAME_ALLOW=calendar.example.com, maps.example.com\nSITE_NAME=Shop\n"
        let one = SiteConfigFile.disallowFrameHost("calendar.example.com", in: two)
        #expect(one == "FRAME_ALLOW=maps.example.com\nSITE_NAME=Shop\n")
        #expect(SiteConfigFile.disallowFrameHost("maps.example.com", in: one) == "SITE_NAME=Shop\n")
        #expect(SiteConfigFile.disallowFrameHost("other.example.com", in: two) == two)
    }

    @Test("a comment in the settings allows nothing")
    func comment() {
        #expect(SiteConfigFile.frameHosts(in: "# FRAME_ALLOW=calendar.example.com\n").isEmpty)
    }
}
