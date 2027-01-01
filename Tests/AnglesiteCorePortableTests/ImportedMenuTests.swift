import Foundation
import Testing
@testable import AnglesiteCore

/// The menu of an imported WordPress site (#2945).
@Suite struct ImportedMenuTests {
    /// An export with a page, a post, an unpublished page, a category and the given menu items.
    private static func export(_ items: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8" ?>
        <rss version="2.0"
          xmlns:excerpt="http://wordpress.org/export/1.2/excerpt/"
          xmlns:content="http://purl.org/rss/1.0/modules/content/"
          xmlns:wp="http://wordpress.org/export/1.2/">
        <channel>
          <title>Old site</title>
          <link>https://www.example.com</link>
          <wp:category>
            <wp:term_id>7</wp:term_id>
            <wp:cat_name><![CDATA[News]]></wp:cat_name>
          </wp:category>
          \(page(2, "Programs &amp; events", "https://www.example.com/programs/"))
          \(page(3, "Camp", "https://www.example.com/programs/camp/"))
          \(page(4, "Old draft", "https://www.example.com/?page_id=4", status: "draft"))
          \(page(5, "Hello", "https://www.example.com/2024/05/hello/", type: "post"))
          \(items)
        </channel>
        </rss>
        """.utf8)
    }

    private static func page(
        _ id: Int, _ title: String, _ link: String, status: String = "publish", type: String = "page", content: String = "<p>Text</p>"
    ) -> String {
        """
        <item>
          <title>\(title)</title>
          <link>\(link)</link>
          <content:encoded><![CDATA[\(content)]]></content:encoded>
          <excerpt:encoded><![CDATA[]]></excerpt:encoded>
          <wp:post_id>\(id)</wp:post_id>
          <wp:post_date_gmt>2024-05-01 10:00:00</wp:post_date_gmt>
          <wp:status><![CDATA[\(status)]]></wp:status>
          <wp:post_type><![CDATA[\(type)]]></wp:post_type>
          <category domain="category" nicename="news"><![CDATA[News]]></category>
        </item>
        """
    }

    private static func link(
        _ id: Int, _ title: String = "", under parent: Int = 0, to object: (type: String, name: String, id: Int) = ("custom", "custom", 0),
        url: String = "", menu: String = "Main menu"
    ) -> String {
        let values = [
            "type": object.type, "menu_item_parent": "\(parent)", "object_id": "\(object.id)", "object": object.name, "url": url,
        ]
        let meta = values.map { """
            <wp:postmeta>
              <wp:meta_key><![CDATA[_menu_item_\($0.key)]]></wp:meta_key>
              <wp:meta_value><![CDATA[\($0.value)]]></wp:meta_value>
            </wp:postmeta>
            """ }.joined(separator: "\n")
        return """
        <item>
          <title><![CDATA[\(title)]]></title>
          <link>https://www.example.com/\(id)/</link>
          <wp:post_id>\(id)</wp:post_id>
          <wp:status><![CDATA[publish]]></wp:status>
          <wp:menu_order>\(id)</wp:menu_order>
          <wp:post_type><![CDATA[nav_menu_item]]></wp:post_type>
          <category domain="nav_menu" nicename="menu"><![CDATA[\(menu)]]></category>
          \(meta)
        </item>
        """
    }

    /// The new site's menu in short lines, with a folder's links after two spaces.
    private static func menu(
        _ items: String, routes: Set<String> = [], siteLink: String = "<link>https://www.example.com</link>"
    ) throws -> (lines: [String], leftOut: [String]) {
        let file = String(decoding: export(items), as: UTF8.self)
            .replacingOccurrences(of: "<link>https://www.example.com</link>", with: siteLink)
        let (channel, entries) = try WXRParser.parse(Data(file.utf8))
        guard let menu = ImportedMenu(channel: channel, entries: entries) else { return ([], []) }
        let content = entries.filter { $0.status == "publish" && ["page", "post"].contains($0.postType) }.map {
            ImportItem(
                sourceURL: ImportSnapshot.normalizeURL($0.link), title: $0.title, published: $0.published, markdown: "Text",
                rung: .wxr, hint: $0.postType == "post" ? .wpPost : .wpPage)
        }
        let classified = ContentClassifier.classify(
            ResolvedContent(items: content, homepage: nil, skippedURLs: [], problems: []), now: Date(timeIntervalSince1970: 0))
        let result = menu.resolved(for: classified, routes: routes)
        let lines = result.menu.rows.map { ($0.folder == nil ? "" : "  ") + $0.item.label + ($0.item.isFolder ? ":" : " " + $0.item.path) }
        return (lines, result.leftOut)
    }

    @Test("an export with no menu has none")
    func noMenu() throws {
        let (channel, entries) = try WXRParser.parse(Self.export(""))
        #expect(ImportedMenu(channel: channel, entries: entries) == nil)
        #expect(entries.allSatisfy { $0.menuItem == nil })
    }

    @Test("links get the addresses of the new site, and a link with no words has its page's title")
    func addresses() throws {
        let menu = try Self.menu([
            Self.link(10, "Home", url: "http://example.com"),
            Self.link(11, to: ("post_type", "page", 2)),
            Self.link(12, "First post", to: ("post_type", "post", 5)),
            Self.link(13, "Donate", url: "https://give.example.org/now"),
            Self.link(14, "Write to us", url: "mailto:hello@example.com"),
            Self.link(15, "Camp dates", url: "/programs/camp/#dates"),
        ].joined())
        #expect(menu.lines == [
            "Home /", "Programs & events /programs/", "First post /blog/hello/", "Donate https://give.example.org/now",
            "Write to us mailto:hello@example.com", "Camp dates /programs/camp/#dates",
        ])
        #expect(menu.leftOut.isEmpty)
    }

    @Test("an export without the site's address keeps its menu", arguments: ["", "<link>www.example.com</link>"])
    func noSiteAddress(siteLink: String) throws {
        let menu = try Self.menu([
            Self.link(13, "Donate", url: "https://give.example.org/now"),
            Self.link(14, "Write to us", url: "mailto:hello@example.com"),
            Self.link(15, "Camp dates", url: "/programs/camp/#dates"),
        ].joined(), siteLink: siteLink)
        #expect(menu.lines == [
            "Donate https://give.example.org/now", "Write to us mailto:hello@example.com", "Camp dates /programs/camp/#dates",
        ])
        #expect(menu.leftOut.isEmpty)
    }

    @Test("a link with links under it is a folder, its own page comes first, and deeper levels are in the same folder")
    func folders() throws {
        let menu = try Self.menu([
            Self.link(10, to: ("post_type", "page", 2)),
            Self.link(11, under: 10, to: ("post_type", "page", 3)),
            Self.link(12, "Sign up", under: 11, url: "https://signup.example.org"),
            Self.link(13, "More", url: "#"),
            Self.link(14, "Blog post", under: 13, to: ("post_type", "post", 5)),
        ].joined())
        #expect(menu.lines == [
            "Programs & events:", "  Programs & events /programs/", "  Camp /programs/camp/", "  Sign up https://signup.example.org",
            "More:", "  Blog post /blog/hello/",
        ])
    }

    @Test("a link to a page that isn't in the new site is left out and named")
    func leftOut() throws {
        let items = [
            Self.link(10, "Camp", to: ("post_type", "page", 3)),
            Self.link(11, "Soon", to: ("post_type", "page", 4)),
            Self.link(12, to: ("taxonomy", "category", 7)),
            Self.link(13, "Shop", url: "https://example.com/shop/"),
            Self.link(14, "Script", url: "javascript:void(0)"),
        ].joined()
        let menu = try Self.menu(items)
        #expect(menu.lines == ["Camp /programs/camp/"])
        #expect(menu.leftOut == ["Soon", "News", "Shop", "Script"])
        // A page that the new site has without the import.
        #expect(try Self.menu(items, routes: ["/shop/"]).lines == ["Camp /programs/camp/", "Shop /shop/"])
    }

    @Test("a folder with no links left is a link to its own page")
    func emptyFolder() throws {
        let menu = try Self.menu([
            Self.link(10, "Camp", to: ("post_type", "page", 3)),
            Self.link(11, "Shop", under: 10, url: "/shop/"),
        ].joined())
        #expect(menu.lines == ["Camp /programs/camp/"])
        #expect(menu.leftOut == ["Shop"])
    }

    @Test("the menu with the name of a main menu wins, and then the longest one")
    func choosesTheMainMenu() throws {
        let footer = [Self.link(10, "A", url: "/#a", menu: "Footer navigation"), Self.link(11, "B", url: "/#b", menu: "Footer navigation")]
        let other = [Self.link(12, "C", url: "/#c", menu: "Volunteers")]
        let main = [Self.link(13, "D", url: "/#d", menu: "Primary")]
        #expect(try Self.menu((footer + other + main).joined()).lines == ["D /#d"])
        #expect(try Self.menu((footer + other).joined()).lines == ["C /#c"])
        #expect(try Self.menu(footer.joined()).lines == ["A /#a", "B /#b"])
    }

    @Test("a block theme's menu comes from its blocks")
    func blocks() throws {
        let navigation = """
        <!-- wp:home-link {"label":"Start"} /-->
        <!-- wp:navigation-submenu {"label":"\\u003cstrong\\u003ePrograms\\u003c/strong\\u003e","type":"page","id":2,"url":"https://www.example.com/before/","kind":"post-type"} -->
        <!-- wp:navigation-link {"label":"Camp","type":"page","id":3,"url":"https://www.example.com/programs/camp/","kind":"post-type"} /-->
        <!-- /wp:navigation-submenu -->
        <!-- wp:page-list /-->
        <!-- wp:navigation-link {"label":"Donate","url":"https://give.example.org","kind":"custom"} /-->
        """
        let menu = try Self.menu(
            Self.page(20, "Navigation", "https://www.example.com/navigation/", type: "wp_navigation", content: navigation)
                + Self.link(10, "Old", url: "/#old"))
        #expect(menu.lines == [
            "Start /", "Programs:", "  Programs /programs/", "  Camp /programs/camp/", "Donate https://give.example.org",
        ])
    }
}
