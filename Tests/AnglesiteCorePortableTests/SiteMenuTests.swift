// The navigation menu: links and folders, the file, and a site from before folders (#2945).
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

private typealias Item = SiteMenu.Item

@Suite("The menu editor's changes (#2945)")
struct SiteMenuTests {
    private let news = Item(label: "News", path: "/news/")
    private let hours = Item(label: "Hours", path: "/hours/")
    private let prices = Item(label: "Prices", path: "/prices/")
    private let shop = Item(label: "Shop", path: "/shop/")

    /// News, Visit (Hours, Prices), Shop.
    private var visit: Item { Item(label: "Visit", links: [hours, prices], id: Self.visitID) }
    private static let visitID = UUID()
    private var menu: SiteMenu { SiteMenu([news, visit, shop]) }

    /// The menu in one line: `News Visit(Hours Prices) Shop`.
    private func outline(_ menu: SiteMenu) -> String {
        menu.items.map { item in
            item.links.map { "\(item.label)(\($0.map(\.label).joined(separator: " ")))" } ?? item.label
        }.joined(separator: " ")
    }

    @Test("a new link goes after the selected one, or into the selected folder")
    func add() {
        let new = Item(label: "New", path: "/new/")
        for (selection, expected) in [
            (nil, "News Visit(Hours Prices) Shop New"),
            (news.id, "News New Visit(Hours Prices) Shop"),
            (Self.visitID, "News Visit(Hours Prices New) Shop"),
            (hours.id, "News Visit(Hours New Prices) Shop"),
        ] as [(UUID?, String)] {
            var menu = menu
            menu.add(new, after: selection)
            #expect(outline(menu) == expected)
        }
        var withFolder = menu
        withFolder.add(Item(label: "More", links: []), after: hours.id)
        #expect(outline(withFolder) == "News Visit(Hours Prices) More() Shop")
    }

    @Test("a removed line leaves its neighbor selected, and a folder goes with its links")
    func remove() {
        var menu = menu
        #expect(menu.remove(prices.id) == hours.id)
        #expect(menu.remove(hours.id) == Self.visitID)
        #expect(outline(menu) == "News Visit() Shop")
        #expect(menu.remove(Self.visitID) == shop.id)
        #expect(menu.remove(shop.id) == news.id)
        #expect(menu.remove(news.id) == nil)
        #expect(menu.items.isEmpty)
    }

    @Test("Move Down takes a link through a folder, and Move Up takes it back the same way")
    func moveThroughFolder() {
        let steps = [
            "News Visit(Hours Prices) Shop",
            "Visit(News Hours Prices) Shop",
            "Visit(Hours News Prices) Shop",
            "Visit(Hours Prices News) Shop",
            "Visit(Hours Prices) News Shop",
            "Visit(Hours Prices) Shop News",
        ]
        var menu = menu
        for step in steps.dropFirst() {
            #expect(menu.canMove(news.id, .down))
            menu.move(news.id, .down)
            #expect(outline(menu) == step)
        }
        #expect(!menu.canMove(news.id, .down))
        for step in steps.dropLast().reversed() {
            menu.move(news.id, .up)
            #expect(outline(menu) == step)
        }
        #expect(!menu.canMove(news.id, .up))
    }

    @Test("a folder moves past the lines next to it, and never into another folder")
    func moveFolder() {
        var menu = menu
        menu.move(Self.visitID, .up)
        #expect(outline(menu) == "Visit(Hours Prices) News Shop")
        menu.items.insert(Item(label: "More", links: []), at: 1)
        menu.move(Self.visitID, .down)
        #expect(outline(menu) == "More() Visit(Hours Prices) News Shop")
    }

    @Test("a dragged line lands where it is dropped", arguments: [
        // Lines: 0 News, 1 Visit, 2 Hours, 3 Prices, 4 Shop.
        (0, 2, "Visit(News Hours Prices) Shop"),
        (0, 3, "Visit(Hours News Prices) Shop"),
        (0, 5, "Visit(Hours Prices) Shop News"),
        (4, 0, "Shop News Visit(Hours Prices)"),
        (4, 1, "News Shop Visit(Hours Prices)"),
        (2, 0, "Hours News Visit(Prices) Shop"),
        (3, 2, "News Visit(Prices Hours) Shop"),
        (1, 0, "Visit(Hours Prices) News Shop"),
        (1, 5, "News Shop Visit(Hours Prices)"),
        (1, 3, "News Visit(Hours Prices) Shop"),
        (2, 2, "News Visit(Hours Prices) Shop"),
        (2, 3, "News Visit(Hours Prices) Shop"),
    ])
    func drag(source: Int, destination: Int, expected: String) {
        var menu = menu
        menu.moveRow(from: source, to: destination)
        #expect(outline(menu) == expected)
    }

    @Test("an address is whole when it is saved", arguments: [
        ("/hours/", "/hours/"), ("#hours", "#hours"), ("hours", "/hours"),
        ("example.com/tickets", "https://example.com/tickets"), ("example.com:8080", "https://example.com:8080"),
        ("http://example.com/", "http://example.com/"), ("hello@example.com", "mailto:hello@example.com"),
        ("tel:+15555550100", "tel:+15555550100"),
        ("javascript:alert(1)", nil), ("//example.com", nil), ("two words", nil),
    ] as [(String, String?)])
    func addresses(typed: String, address: String?) {
        #expect(SiteMenu.address(from: typed) == address)
    }

    @Test("an empty line is left out, and a line that isn't complete stops the save")
    func completed() throws {
        let empty = SiteMenu([Item(label: " ", path: ""), Item(label: " News ", path: " /news/ "), Item(label: "", links: [])])
        #expect(try empty.completed().items.map { [$0.label, $0.path] } == [["News", "/news/"]])
        for (item, problem) in [
            (Item(label: "", path: "/news/"), .noLabel(address: "/news/")),
            (Item(label: "News", path: ""), .noAddress(label: "News")),
            (Item(label: "News", path: "javascript:alert(1)"), .badAddress(label: "News")),
            (Item(label: "", links: [hours]), .noLabel(address: "")),
            (Item(label: "Visit", links: [Item(label: "Hours", path: "")]), .noAddress(label: "Hours")),
        ] as [(Item, SiteMenu.Problem)] {
            #expect(throws: problem) { try SiteMenu([item]).completed() }
        }
    }
}

@Suite("The menu file, and a site from before folders (#2945)")
struct SiteMenuStoreTests {
    private let template: URL
    private let source: URL

    init() throws {
        template = try templateRoot()
        source = FileManager.default.temporaryDirectory.appendingPathComponent("SiteMenu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for page in ["index.astro", "about.astro", "blog/index.astro", "blog/[slug].astro", "blog/rss.xml.ts", "404.astro", "opening-hours.md"] {
            try write("", to: "src/pages/\(page)")
        }
    }

    private var store: SiteMenuStore { SiteMenuStore(sourceDirectory: source, templateDirectory: template) }

    private func write(_ contents: String, to path: String) throws {
        let url = source.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String, in directory: URL? = nil) throws -> String {
        try String(contentsOf: (directory ?? source).appendingPathComponent(path), encoding: .utf8)
    }

    /// Puts the template's file at the same place in the site.
    private func copy(_ paths: String...) throws {
        for path in paths { try write(read(path, in: template), to: path) }
    }

    @Test("the pages that a link can open")
    func pages() {
        #expect(SiteMenuPages.pages(in: source).map { "\($0.name) \($0.path)" }
            == ["Home /", "About /about/", "Blog /blog/", "Opening hours /opening-hours/"])
    }

    @Test("the editor starts with what the site shows now")
    func firstMenu() throws {
        #expect(try store.load().items.isEmpty)
        try write(#"[{"path":"/blog/","label":"Blog"},{"path":"/gone/","label":"Gone"},{"path":"/about/","label":"About","needs":"notes"}]"#, to: "src/data/first-links.json")
        #expect(try store.load().items.map(\.label) == ["Blog"])
        try write("", to: "src/content/notes/first.md")
        #expect(try store.load().items.map(\.label) == ["Blog", "About"])
        try write("SITE_NAME=Test\nMENU_ITEM_1_LABEL=Home\nMENU_ITEM_1_PATH=/\nMENU_ITEM_2_LABEL=No address\nMENU_ITEM_3_LABEL=Prices\nMENU_ITEM_3_PATH=/prices\n", to: ".site-config")
        #expect(try store.load().items.map(\.path) == ["/", "/prices"])
        try write("[]", to: SiteMenuStore.path)
        #expect(try store.load().items.isEmpty)
        try write("{", to: SiteMenuStore.path)
        #expect(throws: (any Error).self) { try store.load() }
    }

    @Test("a saved menu reads back, with the file in the form of the template's README")
    func roundTrip() throws {
        try copy("src/components/SiteHeader.astro", "src/components/SiteMenu.astro", "src/lib/site-menu.ts",
                 "src/lib/site-menu-astro.ts", "src/lib/site-pages.ts")
        let menu = SiteMenu([Item(label: "News", path: "/news/"), Item(label: "Visit", links: [Item(label: "Hours", path: "hours/")])])
        #expect(try store.save(menu) == [SiteMenuStore.path])
        let file = try #require(try JSONSerialization.jsonObject(with: Data(read(SiteMenuStore.path).utf8)) as? [[String: Any]])
        #expect(file[0] as? [String: String] == ["label": "News", "path": "/news/"])
        #expect(file[1]["links"] as? [[String: String]] == [["label": "Hours", "path": "/hours/"]])
        #expect(try !read(SiteMenuStore.path).contains(#"\/"#))
        #expect(try store.load().rows.map(\.item.label) == ["News", "Visit", "Hours"])
    }

    @Test("a menu that can't be saved writes nothing")
    func notSaved() throws {
        #expect(throws: SiteMenu.Problem.noAddress(label: "News")) { try store.save(SiteMenu([Item(label: "News", path: "")])) }
        // No layout, so no place for the menu.
        #expect(throws: SiteMenuStore.InstallError.noPlace("// anglesite:imports")) {
            try store.save(SiteMenu([Item(label: "News", path: "/news/")]))
        }
        #expect(!FileManager.default.fileExists(atPath: source.appendingPathComponent(SiteMenuStore.path).path))
        #expect(!FileManager.default.fileExists(atPath: source.appendingPathComponent("src/components").path))
    }

    @Test("a header of the owner's own stays, and the menu goes at Anglesite's mark in the layout")
    func ownersHeader() throws {
        let header = "<header><a href=\"/\">Mine</a><slot /></header>"
        try write(header, to: "src/components/SiteHeader.astro")
        try copy(SiteMenuInstaller.layoutPath)
        #expect(store.showsBesideOwnHeader)
        let changed = try store.save(SiteMenu([Item(label: "News", path: "/news/")]))
        #expect(Set(changed) == ["src/components/SiteMenu.astro", "src/lib/site-menu.ts", "src/lib/site-menu-astro.ts",
                                 "src/lib/site-pages.ts", SiteMenuInstaller.layoutPath, SiteMenuStore.path])
        #expect(try read("src/components/SiteHeader.astro") == header)
        let layout = try read(SiteMenuInstaller.layoutPath)
        #expect(layout.contains("<SiteMenu links={ownMenu ?? []} />"))
        #expect(layout.contains("import { ownMenu } from \"../lib/site-menu-astro.ts\";"))
        // The next save changes the menu only.
        #expect(try store.save(SiteMenu([Item(label: "Shop", path: "/shop/")])) == [SiteMenuStore.path])
        #expect(try read(SiteMenuInstaller.layoutPath) == layout)
    }

    @Test("beside a header of the owner's own, the older settings' menu shows the new one")
    func ownersHeaderWithOlderMenu() throws {
        try write("<header><slot /></header>", to: "src/components/SiteHeader.astro")
        try write(read("integrations/components/Nav.astro", in: template), to: "src/components/Nav.astro")
        let layout = "---\n// anglesite:imports\n---\n<SiteHeader><Nav item1Label=\"News\" /><!-- anglesite:nav --></SiteHeader>\n"
        try write(layout, to: SiteMenuInstaller.layoutPath)
        let changed = try store.save(SiteMenu([Item(label: "News", path: "/news/")]))
        #expect(!changed.contains(SiteMenuInstaller.layoutPath))
        #expect(try read(SiteMenuInstaller.layoutPath) == layout)
    }

    @Test("the headers of today show the menu, each at the place where the app looks for it")
    func headersOfToday() throws {
        for path in ["src/components/SiteHeader.astro", "packs/astropaper/src/components/SiteHeader.astro",
                     "packs/astroplate/src/components/SiteHeader.astro", "packs/astrowind/src/components/SiteHeader.astro",
                     "packs/cactus/src/components/SiteHeader.astro", "packs/starfolio/src/components/SiteDock.astro"] {
            #expect(try read(path, in: template).contains("headerMenu("), "\(path)")
        }
    }

    @Test("an older site's style file gets the rules for the title of a folder")
    func styleFile() {
        let look = "  .site-header {\n    nav a {\n      color: red;\n    }\n  }\n"
        let updated = "  .site-header {\n    nav a:not(.nav-folder a),\n    nav .nav-item {\n      color: red;\n    }\n  }\n"
        #expect(SiteMenuInstaller.stylingFolders(look) == updated)
        #expect(SiteMenuInstaller.stylingFolders(updated) == updated)
    }
}
