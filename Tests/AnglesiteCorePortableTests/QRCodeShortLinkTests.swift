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

    @Test("a short link must be under /q/ and refuses spaces, queries, fragments, escapes, empty and dot parts")
    func refusesBadPaths() {
        let bad: [String] = ["", "/", "///", "/q", "/q/", "/menu", "/qr/menu", "/q/my menu", "/q/menu?x=1",
                             "/q/menu#top", "/q/%20", "/q//menu", "/q/./menu", "/q/../menu", "/q/menü"]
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

    @Test("the redirects go from the short links to the page with its tags, as temporary redirects")
    func redirectsForEntry() {
        let entry = Entry(name: "Menu", route: "/menu", utm: QRCodeUTMTags(campaign: "spring"), shortPath: "/q/menu",
                          retiredShortPaths: ["/q/old-menu"])
        let rules: [Redirect] = QRCodeShortLinks.redirects(for: entry)
        let destination = "/menu?utm_source=qr&utm_medium=print&utm_campaign=spring"
        let expected: [Redirect] = [
            Redirect(source: "/q/menu", destination: destination, code: .temporary),
            Redirect(source: "/q/old-menu", destination: destination, code: .temporary),
        ]
        #expect(rules == expected)
        #expect(QRCodeShortLinks.redirects(for: Entry(name: "Plain", route: "/menu")).isEmpty)
    }

    @Test("a changed or removed short link is kept as retired, and comes back when used again")
    func retiresChangedShortPaths() {
        let id = UUID()
        let saved = Entry(id: id, name: "Menu", route: "/menu", shortPath: "/q/menu")
        let renamed = QRCodeShortLinks.retiringChangedShortPaths(
            [Entry(id: id, name: "Menu", route: "/menu", shortPath: "/q/menu-2")], previous: [saved])
        #expect(renamed.first?.retiredShortPaths == ["/q/menu"])

        let plain = QRCodeShortLinks.retiringChangedShortPaths(
            [Entry(id: id, name: "Menu", route: "/menu")], previous: renamed)
        #expect(plain.first?.shortPath == nil)
        #expect(plain.first?.retiredShortPaths == ["/q/menu", "/q/menu-2"])

        var back = plain[0]
        back.shortPath = "/q/menu"
        let restored = QRCodeShortLinks.retiringChangedShortPaths([back], previous: plain)
        #expect(restored.first?.retiredShortPaths == ["/q/menu-2"])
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
        let entry = Entry(id: id, name: "Old", route: "/menu", shortPath: "/q/old")
        let existing: [Redirect] = [Redirect(source: "/q/old", destination: "/new")]
        #expect(throws: QRCodeShortLinks.ConflictError.usedByOtherRedirect(id: id, path: "/q/old")) {
            try QRCodeShortLinks.mergedRedirects(existing: existing, previous: [], updated: [entry])
        }
        let about = Entry(id: id, name: "About", route: "/menu", shortPath: "/q/about")
        #expect(throws: QRCodeShortLinks.ConflictError.usedByPage(id: id, path: "/q/about")) {
            try QRCodeShortLinks.mergedRedirects(existing: [], previous: [], updated: [about]) { $0 == "/q/about" }
        }
        // A short link the code already had is not checked again, so a page added later
        // doesn't block every save.
        let owned: [Redirect] = [Redirect(source: "/q/about", destination: "/menu", code: .temporary)]
        #expect((try? QRCodeShortLinks.mergedRedirects(existing: owned, previous: [about], updated: [about]) { _ in true })
                == owned)
    }

    @Test("the saved list refuses a bad, empty, shared or looping short link")
    func storeValidatesShortLinks() {
        let id = UUID()
        #expect(throws: QRCodesStore.ValidationError.invalidShortPath(id)) {
            try QRCodesStore.validate([Entry(id: id, name: "A", route: "/", shortPath: "/q/a b")])
        }
        // An emptied field stays a changeable code with no short link, which is refused, so
        // it can't drop a live redirect.
        let emptied = QRCodesStore.normalized([Entry(id: id, name: "A", route: "/", shortPath: "  ")])
        #expect(emptied.first?.shortPath == "")
        #expect(throws: QRCodesStore.ValidationError.invalidShortPath(id)) {
            try QRCodesStore.validate(emptied)
        }
        #expect(throws: QRCodesStore.ValidationError.duplicateShortPath(id)) {
            try QRCodesStore.validate([Entry(name: "A", route: "/", retiredShortPaths: ["/q/a"]),
                                       Entry(id: id, name: "B", route: "/", shortPath: "/q/a")])
        }
        #expect(throws: QRCodesStore.ValidationError.routeIsShortLink(id)) {
            try QRCodesStore.validate([Entry(name: "A", route: "/x", shortPath: "/q/a"),
                                       Entry(id: id, name: "B", route: "/q/a/", shortPath: "/q/b")])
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

    @Test("a short link may not be a page, a [slug] page, a collection's page or a file of the site")
    func siteUsesShortLinks() throws {
        let dir = try Self.makeSourceDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let pages = dir.appendingPathComponent("src/pages", isDirectory: true)
        try fm.createDirectory(at: pages.appendingPathComponent("q", isDirectory: true), withIntermediateDirectories: true)
        try Data("---\n---\n".utf8).write(to: pages.appendingPathComponent("q/about.astro"))
        let context = GateContext.build(fromSourceDirectory: dir)
        #expect(QRCodeShortLinks.siteUses("/q/about", sourceDirectory: dir, context: context))
        #expect(!QRCodeShortLinks.siteUses("/q/menu", sourceDirectory: dir, context: context))

        let entry = Entry(name: "About", route: "/menu", shortPath: "/q/about")
        #expect(throws: QRCodeShortLinks.ConflictError.usedByPage(id: entry.id, path: "/q/about")) {
            try QRCodeShortLinks.save([entry], previous: [], sourceDirectory: dir)
        }

        try Data("---\n---\n".utf8).write(to: pages.appendingPathComponent("q/[slug].astro"))
        let dynamic = GateContext.build(fromSourceDirectory: dir)
        #expect(QRCodeShortLinks.siteUses("/q/menu", sourceDirectory: dir, context: dynamic))

        let rootDynamic = GateContext(resolvedTokens: [:], internalRoutes: [], assetRoot: dir,
                                      dynamicRouteDirectories: [GateContext.rootLevelDynamicSentinel])
        #expect(!QRCodeShortLinks.siteUses("/q/menu", sourceDirectory: dir, context: rootDynamic))
        try fm.createDirectory(at: dir.appendingPathComponent("src/content/q", isDirectory: true),
                               withIntermediateDirectories: true)
        #expect(QRCodeShortLinks.siteUses("/q/menu", sourceDirectory: dir, context: rootDynamic))

        let empty = GateContext(resolvedTokens: [:], internalRoutes: [], assetRoot: dir)
        try fm.createDirectory(at: dir.appendingPathComponent("public/q", isDirectory: true), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("public/q/logo.png"))
        #expect(QRCodeShortLinks.siteUses("/q/logo.png", sourceDirectory: dir, context: empty))
    }

    @Test("changing or turning off a saved short link keeps its redirect; deleting the code removes it")
    func keepsRedirectsForPrintedCopies() throws {
        let dir = try Self.makeSourceDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let first = try QRCodeShortLinks.save([Entry(id: id, name: "Menu", route: "/menu", shortPath: "/q/menu")],
                                              previous: [], sourceDirectory: dir)
        var plain = first[0]
        plain.shortPath = nil
        let second = try QRCodeShortLinks.save([plain], previous: first, sourceDirectory: dir)
        #expect(second.first?.retiredShortPaths == ["/q/menu"])
        let kept: [Redirect] = [Redirect(source: "/q/menu", destination: "/menu", code: .temporary)]
        #expect(try RedirectsStore(sourceDirectory: dir).load() == kept)

        try QRCodeShortLinks.save([], previous: second, sourceDirectory: dir)
        #expect(try RedirectsStore(sourceDirectory: dir).load().isEmpty)
    }

    // MARK: - Site file

    @Test("a code saved into the site goes in public/qr, is served at /qr, and has its own file")
    func writesSiteAsset() throws {
        let dir = try Self.makeSourceDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = try #require(UUID(uuidString: "1A2B3C4D-0000-4000-8000-000000000000"))
        let entry = Entry(id: id, name: "Table Menü")
        #expect(QRCodeSiteAsset.servedPath(for: entry) == "/qr/table-men-qr-1a2b3c4d.svg")
        #expect(QRCodeSiteAsset.fileName(for: Entry(name: "Table Menü")) != QRCodeSiteAsset.fileName(for: entry))
        #expect(!QRCodeSiteAsset.exists(for: entry, sourceDirectory: dir))
        let url = try QRCodeSiteAsset.write(svg: "<svg/>", for: entry, sourceDirectory: dir)
        #expect(QRCodeSiteAsset.exists(for: entry, sourceDirectory: dir))
        #expect(url.path.hasSuffix("/public/qr/table-men-qr-1a2b3c4d.svg"))
        #expect(try String(contentsOf: url, encoding: .utf8) == "<svg/>")
        try QRCodeSiteAsset.write(svg: "<svg></svg>", for: entry, sourceDirectory: dir)
        #expect(try String(contentsOf: url, encoding: .utf8) == "<svg></svg>")
    }
}
