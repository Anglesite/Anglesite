import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

/// What the Import Website window learns from an address (#1615). All websites here are invented.
@Suite("The old website of an import")
struct OldWebsiteTests {
    private static let pages: [(host: WebsiteHost, url: String, html: String, headers: [String: String])] = [
        (.squarespace, "https://old.example/", #"<!-- This is Squarespace. --><script>Static.SQUARESPACE_CONTEXT = {}</script>"#, [:]),
        (.squarespace, "https://pots.squarespace.com/", "", [:]),
        (.wix, "https://old.example/", #"<META content="Wix.com Website Builder" name="generator"/>"#, [:]),
        (.goDaddy, "https://old.example/", #"<meta name="generator" content="Starfield Technologies; Go Daddy Website Builder 8.0">"#, [:]),
        (.webflow, "https://old.example/", #"<html data-wf-site="1a2b">"#, [:]),
        (.shopify, "https://old.example/", #"<script src="//cdn.shopify.com/shopifycloud/storefront.js"></script>"#, [:]),
        (.blogger, "https://old.example/", "<meta content='blogger' name='generator'/>", [:]),
        (.ghost, "https://old.example/", #"<meta name="generator" content="Ghost 5.80">"#, [:]),
        (.substack, "https://old.substack.com/", "", [:]),
        (.wordPress, "https://old.example/", #"<meta name="generator" content="WordPress 6.5">"#, [:]),
        (.wordPress, "https://old.example/", #"<link href="/wp-content/themes/a.css">"#, [:]),
        (.wordPress, "https://old.example/", "", ["link": #"<https://old.example/wp-json/>; rel="https://api.w.org/""#]),
        (.wordPressCom, "https://old.example/", #"<link href="/wp-content/themes/a.css">"#, ["host-header": "WordPress.com"]),
        (.other, "https://old.example/", #"<p>We moved from <a href="https://www.squarespace.com">Squarespace</a>.</p><img src="https://images.squarespace-cdn.com/a.jpg">"#, [:]),
    ]

    @Test("The home page shows the host", arguments: pages.indices)
    func hosts(index: Int) {
        let page = Self.pages[index]
        #expect(WebsiteHost.detect(url: URL(string: page.url)!, html: page.html, headers: page.headers) == page.host)
    }

    @Test("Each host with a file has a help page on its own domain")
    func help() {
        for host in WebsiteHost.allCases { #expect((host.exportHelp != nil) == host.hasExportFile) }
    }

    @Test("An address with and without https, and text that isn't one")
    func addresses() {
        #expect(OldWebsite.address(from: " old.example ")?.absoluteString == "https://old.example/")
        #expect(OldWebsite.address(from: "http://www.old.example/about?x=1#y")?.absoluteString == "https://www.old.example/")
        for text in ["", "my website", "localhost", "https://192.168.1.1", "ftp://old.example", "https://me:secret@old.example", "old"] {
            #expect(OldWebsite.address(from: text) == nil, "\(text)")
        }
    }

    private static func transport(_ answers: [String: (Int, String)]) -> OldWebsite.Transport {
        { request, _ in
            guard let answer = answers[request.url!.absoluteString] else { throw URLError(.cannotFindHost) }
            return (Data(answer.1.utf8), HTTPURLResponse(url: request.url!, statusCode: answer.0, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test("A website that answers is found, and one that doesn't is a problem")
    func find() async throws {
        let transport = Self.transport([
            "https://old.example/": (200, "<!-- This is Squarespace. -->"), "https://gone.example/": (404, "Not found"),
        ])
        #expect(try await OldWebsite.find("old.example", transport: transport).host == .squarespace)
        await #expect(throws: OldWebsite.Problem.noAnswer("status 404")) { try await OldWebsite.find("gone.example", transport: transport) }
        await #expect(throws: OldWebsite.Problem.notAnAddress) { try await OldWebsite.find("my site", transport: transport) }
    }

    private static let site = OldWebsite(url: URL(string: "https://old.example/")!, host: .squarespace)

    @Test("The public pages are in the site map and the maps that it points to")
    func siteMap() async {
        let paths = await Self.site.publicPaths(transport: Self.transport([
            "https://old.example/sitemap.xml": (200, "<sitemapindex><sitemap><loc>https://old.example/a.xml?x=1&amp;y=2</loc></sitemap></sitemapindex>"),
            "https://old.example/a.xml?x=1&y=2": (200, "<urlset><url><loc> https://old.example/About/ </loc></url><url><loc><![CDATA[https://old.example/]]></loc></url></urlset>"),
        ]))
        #expect(paths == ["/about", "/"])
    }

    @Test("A site map with a part that can't be read says nothing")
    func brokenSiteMap() async {
        let index = "<sitemapindex><sitemap><loc>https://old.example/a.xml</loc></sitemap><sitemap><loc>https://old.example/b.xml</loc></sitemap></sitemapindex>"
        let some = "<urlset><url><loc>https://old.example/about</loc></url></urlset>"
        for answers in [["https://old.example/sitemap.xml": (200, index), "https://old.example/a.xml": (200, some)],
                        ["https://old.example/sitemap.xml": (200, index.replacingOccurrences(of: "old.example/a", with: "else.example/a"))],
                        ["https://old.example/sitemap.xml": (200, "<html></html>")], [:]] {
            #expect(await Self.site.publicPaths(transport: Self.transport(answers)) == nil)
        }
    }

    private static func entry(_ link: String, _ title: String?, type: String = "page", status: String = "publish", password: Bool = false) -> WXREntry {
        WXREntry(title: title, link: link, postType: type, status: status, published: nil, contentEncoded: "<p>x</p>",
                 excerptEncoded: nil, hasPassword: password)
    }

    @Test("The page at /home is in the question, unless the home page shows its text", arguments: [
        ("<h1>Pots from our kiln &amp; garden</h1><p>Open on <b>Saturdays</b></p>", false), ("<h1>Welcome to the new shop</h1>", true), ("", true),
        ("<script>\"Pots from our kiln & garden\"</script>", true),
    ])
    func homePage(shown: String, isAsked: Bool) {
        var home = Self.entry("/home", "Home")
        home.contentEncoded = "<div><h2>Pots from our\n kiln &amp; garden</h2></div>"
        let export = (channel: WXRChannel(title: "Pots", link: "https://old.example"), entries: [home, Self.entry("/welcome", "Welcome")])
        let pages = SwitchedOffPage.find(in: [export], publicPaths: ["/", "/welcome"], homePage: "<html><body>\(shown)</body></html>")
        #expect(pages == (isAsked ? [SwitchedOffPage(id: "old.example/home", title: "Home")] : []))
    }

    @Test("An address is on the website with and without www")
    func containsAddress() {
        #expect(Self.site.contains("http://www.Old.example/about") && Self.site.contains("https://old.example"))
        #expect(!Self.site.contains("https://shop.old.example") && !Self.site.contains("/about"))
    }

    @Test("A file with a switched-off page: it and no other page is in the question")
    func switchedOff() {
        let export = (channel: WXRChannel(title: "Pots", link: "https://old.example"), entries: [
            Self.entry("/home", "Home"), Self.entry("/about", "About"), Self.entry("/old-prices", "Old prices"), Self.entry("/untitled", " "),
            Self.entry("/blog/glaze", "Glaze", type: "post"), Self.entry("/draft", "Draft", status: "draft"),
            Self.entry("/secret", "Secret", password: true), Self.entry("/a.jpg", "Picture", type: "attachment"),
        ])
        let pages = SwitchedOffPage.find(in: [export, export], publicPaths: ["/", "/about", "/blog/glaze"])
        #expect(pages == [
            SwitchedOffPage(id: "old.example/home", title: "Home"),
            SwitchedOffPage(id: "old.example/old-prices", title: "Old prices"),
            SwitchedOffPage(id: "old.example/untitled", title: "/untitled"),
        ])
        // The site map of another website has none of these pages.
        #expect(SwitchedOffPage.find(in: [export], publicPaths: ["/shop"]) == nil)
    }

    @Test("Only a file from Squarespace can have such pages without a mark")
    func squarespaceFile() {
        func isPossible(_ link: String, _ text: String) -> Bool {
            let entry = WXREntry(title: nil, link: "/a", postType: "page", status: "publish", published: nil, contentEncoded: text, excerptEncoded: nil)
            return SwitchedOffPage.isPossible(in: [(WXRChannel(title: nil, link: link), [entry])])
        }
        #expect(isPossible("https://pots.squarespace.com", ""))
        #expect(isPossible("https://old.example", #"<img src="https://images.squarespace-cdn.com/content/a.jpg">"#))
        #expect(!isPossible("https://old.example", #"<a href="https://www.squarespace.com">Squarespace</a>"#))
    }

    private struct Converter: ImportHTMLConverter {
        func convert(html: String) async -> (markdown: String, images: [String]) { ("x", []) }
    }

    @Test("A page that the owner leaves out isn't in the import")
    func leavingOut() async {
        let export = (channel: WXRChannel(title: "Pots", link: "https://old.example"), entries: [
            Self.entry("/about", "About"), Self.entry("/old-prices", "Old prices"),
        ])
        let (items, problems) = await WXRRung.items(
            from: [export], leavingOut: ["old.example/old-prices"], convert: Converter())
        #expect(items.map(\.title) == ["About"] && problems.isEmpty)
    }
}
