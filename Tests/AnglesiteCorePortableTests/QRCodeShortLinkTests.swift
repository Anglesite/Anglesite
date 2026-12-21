import Foundation
import Testing
@testable import AnglesiteCore

/// #2556 later parts: codes the owner can change after printing (a short link and a redirect in
/// `redirects.json`), and a code saved into the site's `public/` folder.
@Suite("QR code short links and site files")
struct QRCodeShortLinkTests {
    typealias Entry = QRCodesStore.Entry
    typealias Redirect = RedirectsStore.RedirectEntry

    static func makeSourceDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QRCodeShortLinkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Paths

    @Test("a short link is normalized to a slash-rooted path with no slash at its end")
    func normalizesPaths() {
        #expect(QRCodeShortLinks.normalizedPath("q/menu/") == "/q/menu")
        #expect(QRCodeShortLinks.normalizedPath("  /q/Menu-2_a.b~c ") == "/q/Menu-2_a.b~c")
        #expect(QRCodeShortLinks.isValidPath("/q/menu"))
        #expect(!QRCodeShortLinks.isValidPath("/q/menu/"))
    }

    @Test("a short link refuses spaces, queries, fragments, escapes, empty and dot parts")
    func refusesBadPaths() {
        let bad: [String] = ["", "/", "///", "/q/my menu", "/q/menu?x=1", "/q/menu#top", "/q/%20",
                             "/q//menu", "/q/./menu", "/q/../menu", "/q/menü"]
        for text in bad {
            #expect(QRCodeShortLinks.normalizedPath(text) == nil, "\(text)")
        }
    }

    @Test("a suggested short link comes from the name and skips links in use")
    func suggestsPaths() {
        let entry = Entry(name: "Table Menu: Spring!")
        #expect(QRCodeShortLinks.suggestedPath(for: entry) == "/q/table-menu-spring")
        let taken: Set<String> = ["/q/table-menu-spring", "/q/table-menu-spring-2"]
        #expect(QRCodeShortLinks.suggestedPath(for: entry, taken: taken) == "/q/table-menu-spring-3")
        #expect(QRCodeShortLinks.suggestedPath(for: Entry(name: "Café")) == "/q/caf")
        #expect(QRCodeShortLinks.suggestedPath(for: Entry(name: "  ")) == "/q/code")
    }

    // MARK: - Target

    @Test("a changeable code holds its short link, without tags")
    func targetUsesShortLink() throws {
        let entry = Entry(name: "Menu", route: "/menu", utm: QRCodeUTMTags(campaign: "spring"), shortPath: "/q/menu")
        let url = try BrandedQRCodeMaker.targetURL(siteURL: "https://example.com", entry: entry)
        #expect(url.absoluteString == "https://example.com/q/menu")
    }

    @Test("the site path keeps the route's query and fragment and adds the tags")
    func sitePath() {
        let tags = QRCodeUTMTags(campaign: "spring")
        #expect(QRCodeTarget.sitePath(route: "/menu", tags: tags)
                == "/menu?utm_source=qr&utm_medium=print&utm_campaign=spring")
        #expect(QRCodeTarget.sitePath(route: "menu?table=4#drinks") == "/menu?table=4#drinks")
        #expect(QRCodeTarget.sitePath(route: "") == "/")
    }

    @Test("the redirect goes from the short link to the page with its tags, as a temporary redirect")
    func redirectForEntry() {
        let entry = Entry(name: "Menu", route: "/menu", utm: QRCodeUTMTags(campaign: "spring"), shortPath: "/q/menu")
        let redirect: Redirect? = QRCodeShortLinks.redirect(for: entry)
        #expect(redirect?.source == "/q/menu")
        #expect(redirect?.destination == "/menu?utm_source=qr&utm_medium=print&utm_campaign=spring")
        #expect(redirect?.code == .temporary)
        #expect(QRCodeShortLinks.redirect(for: Entry(name: "Plain", route: "/menu")) == nil)
    }

    // MARK: - Merge

    @Test("merging adds new redirects, changes the code's own in place and keeps other redirects")
    func mergesRedirects() throws {
        let menuID = UUID()
        let other = Redirect(source: "/old", destination: "/new")
        let previousMenu = Entry(id: menuID, name: "Menu", route: "/menu", shortPath: "/q/menu")
        let oldRule = Redirect(source: "/q/menu", destination: "/menu", code: .temporary)
        let existing: [Redirect] = [oldRule, other]

        let movedMenu = Entry(id: menuID, name: "Menu", route: "/spring-menu", shortPath: "/q/menu")
        let poster = Entry(name: "Poster", route: "/events", shortPath: "/q/poster")
        let merged = try QRCodeShortLinks.mergedRedirects(existing: existing, previous: [previousMenu],
                                                          updated: [movedMenu, poster])
        let expected: [Redirect] = [
            Redirect(source: "/q/menu", destination: "/spring-menu", code: .temporary),
            other,
            Redirect(source: "/q/poster", destination: "/events", code: .temporary),
        ]
        #expect(merged == expected)
    }

    @Test("a code that stops using its short link removes its redirect")
    func removesUnusedRedirects() throws {
        let id = UUID()
        let previous = Entry(id: id, name: "Menu", route: "/menu", shortPath: "/q/menu")
        let existing: [Redirect] = [Redirect(source: "/q/menu", destination: "/menu", code: .temporary)]
        let plain = Entry(id: id, name: "Menu", route: "/menu")
        let merged = try QRCodeShortLinks.mergedRedirects(existing: existing, previous: [previous], updated: [plain])
        #expect(merged.isEmpty)
    }

    @Test("a code can't take a short link that another redirect or a page already uses")
    func refusesConflicts() {
        let id = UUID()
        let entry = Entry(id: id, name: "Old", route: "/menu", shortPath: "/old")
        let existing: [Redirect] = [Redirect(source: "/old", destination: "/new")]
        #expect(throws: QRCodeShortLinks.ConflictError.usedByOtherRedirect(id: id, path: "/old")) {
            try QRCodeShortLinks.mergedRedirects(existing: existing, previous: [], updated: [entry])
        }
        let about = Entry(id: id, name: "About", route: "/menu", shortPath: "/about")
        let routes: Set<String> = ["/about"]
        #expect(throws: QRCodeShortLinks.ConflictError.usedByPage(id: id, path: "/about")) {
            try QRCodeShortLinks.mergedRedirects(existing: [], previous: [], updated: [about], pageRoutes: routes)
        }
    }

    @Test("the saved list refuses a bad, shared or looping short link")
    func storeValidatesShortLinks() {
        let id = UUID()
        #expect(throws: QRCodesStore.ValidationError.invalidShortPath(id)) {
            try QRCodesStore.validate([Entry(id: id, name: "A", route: "/", shortPath: "/q/a b")])
        }
        #expect(throws: QRCodesStore.ValidationError.duplicateShortPath(id)) {
            try QRCodesStore.validate([Entry(name: "A", route: "/", shortPath: "/q/a"),
                                       Entry(id: id, name: "B", route: "/", shortPath: "/q/a")])
        }
        #expect(throws: QRCodesStore.ValidationError.shortPathIsRoute(id)) {
            try QRCodesStore.validate([Entry(id: id, name: "A", route: "/q/a/", shortPath: "/q/a")])
        }
    }

    @Test("older saved lists without short links still load")
    func decodesOldFiles() throws {
        let json = #"[{"id":"7C9F7A0E-6E1B-4C6B-9B1A-2B8C1F0D3E4A","name":"Menu","route":"/menu","showsLogo":true}]"#
        let entries = try JSONDecoder().decode([Entry].self, from: Data(json.utf8))
        #expect(entries.first?.shortPath == nil)
    }

    // MARK: - Save

    @Test("saving writes the redirect before the saved list, and a damaged redirects file stops it")
    func savesBothFiles() throws {
        let dir = try Self.makeSourceDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = Entry(name: "Menu", route: "/menu", shortPath: "q/menu/")

        let saved = try QRCodeShortLinks.save([entry], previous: [], sourceDirectory: dir)
        #expect(saved.first?.shortPath == "/q/menu")
        let redirects = try RedirectsStore(sourceDirectory: dir).load()
        #expect(redirects == [Redirect(source: "/q/menu", destination: "/menu", code: .temporary)])
        #expect(try QRCodesStore(sourceDirectory: dir).load() == saved)

        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("redirects.json"))
        var moved = saved[0]
        moved.route = "/spring"
        #expect(throws: (any Error).self) {
            try QRCodeShortLinks.save([moved], previous: saved, sourceDirectory: dir)
        }
        #expect(try QRCodesStore(sourceDirectory: dir).load() == saved)
    }

    @Test("plain codes never read or write the redirects file")
    func plainCodesSkipRedirects() throws {
        let dir = try Self.makeSourceDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("redirects.json"))
        let saved = try QRCodeShortLinks.save([Entry(name: "Menu", route: "/menu")], previous: [], sourceDirectory: dir)
        #expect(saved.count == 1)
        let text = try String(contentsOf: dir.appendingPathComponent("redirects.json"), encoding: .utf8)
        #expect(text == "{ not json")
    }

    @Test("a short link may not be a page of the site")
    func savesRefusePageRoutes() throws {
        let dir = try Self.makeSourceDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pages = dir.appendingPathComponent("src/pages", isDirectory: true)
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        try Data("---\n---\n".utf8).write(to: pages.appendingPathComponent("about.astro"))
        let entry = Entry(name: "About", route: "/menu", shortPath: "/about")
        #expect(throws: QRCodeShortLinks.ConflictError.usedByPage(id: entry.id, path: "/about")) {
            try QRCodeShortLinks.save([entry], previous: [], sourceDirectory: dir)
        }
    }

    // MARK: - Site file

    @Test("a code saved into the site goes in public/qr and is served at /qr")
    func writesSiteAsset() throws {
        let dir = try Self.makeSourceDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = Entry(name: "Table Menu")
        #expect(QRCodeSiteAsset.servedPath(for: entry) == "/qr/table-menu-qr.svg")
        let url = try QRCodeSiteAsset.write(svg: "<svg/>", for: entry, sourceDirectory: dir)
        #expect(url.path.hasSuffix("/public/qr/table-menu-qr.svg"))
        #expect(try String(contentsOf: url, encoding: .utf8) == "<svg/>")
        try QRCodeSiteAsset.write(svg: "<svg></svg>", for: entry, sourceDirectory: dir)
        #expect(try String(contentsOf: url, encoding: .utf8) == "<svg></svg>")
    }
}
