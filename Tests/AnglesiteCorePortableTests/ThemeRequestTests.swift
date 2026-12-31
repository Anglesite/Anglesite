import Foundation
import Testing
@testable import AnglesiteCore

/// The owner's words for a site's look, as the chat and Siri pass them on.
@Suite("ThemeRequest")
struct ThemeRequestTests {
    private static let catalog = try! ThemeCatalog.load(templateURL: SiteKindDescriptions.templateDirectory)
    private static let words = try! ThemeWordList.load(templateDirectory: SiteKindDescriptions.templateDirectory)

    private static func theme(_ id: String) throws -> Theme { try #require(catalog.theme(id: id)) }

    /// The template's own stylesheet.
    private static let templateCSS = try! String(
        contentsOf: SiteKindDescriptions.templateDirectory.appendingPathComponent(DesignApplyService.globalCSSRelativePath),
        encoding: .utf8)

    /// A site folder with the template's stylesheet, or another one, for one test.
    private static func withSite<T>(css: String = templateCSS, _ body: (URL) async throws -> T) async throws -> T {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("theme-request-\(UUID().uuidString)")
        let file = site.appendingPathComponent(DesignApplyService.globalCSSRelativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        try css.write(to: file, atomically: true, encoding: .utf8)
        return try await body(site)
    }

    private static func request(_ site: URL, choose: ThemeFinder.Chooser? = nil) -> ThemeRequest {
        ThemeRequest(
            catalog: catalog, finder: ThemeFinder(catalog: catalog, words: words, choose: choose), sourceDirectory: site)
    }

    private static func answer(to words: String, choose: ThemeFinder.Chooser? = nil) async throws -> ThemeRequest.Answer? {
        try await withSite { await request($0, choose: choose).answer(to: words) }
    }

    /// The template values that `site`'s stylesheet has now.
    private static func values(_ site: URL) throws -> [String: String] {
        DesignApplyService.siteVars(in: try String(
            contentsOf: site.appendingPathComponent(DesignApplyService.globalCSSRelativePath), encoding: .utf8))
    }

    private static func apply(_ answer: ThemeRequest.Answer, to site: URL) throws -> AppliedDesign {
        try DesignApplyService.apply(answer.input(sourceDirectory: site), to: site).get()
    }

    /// A model that must not be asked.
    private static let noModel: ThemeFinder.Chooser = { _, _, _ in
        Issue.record("asked the model")
        return []
    }

    @Test("a name gives that theme as it is, and no model is asked", arguments: [
        ("Cyberpunk", "neon"), ("glass", "glass"), ("friendly", "friendly"),
        ("the Cyberpunk theme, please", "neon"), ("Use Glassmorphism", "glass"),
        ("Apply the Cyberpunk theme", "neon"), ("switch to Cyberpunk", "neon"),
        ("Could you change my site's look to Glassmorphism?", "glass"),
    ])
    func names(words: String, id: String) async throws {
        #expect(try await Self.answer(to: words, choose: Self.noModel) == .theme(Self.theme(id), hasNewColors: false))
    }

    @Test("a name with a color gives that theme in that color", arguments: [
        "Glassmorphism in purple", "change the theme to Glassmorphism in purple", "I'd like a purple Glassmorphism",
    ])
    func nameWithColor(words: String) async throws {
        let expected = try Self.theme("glass").recolored(ThemeColors(main: "#6d28d9"))
        #expect(try await Self.answer(to: words, choose: Self.noModel) == .theme(expected, hasNewColors: true))
    }

    @Test("a description gives the theme that fits, in the colors of the words")
    func description() async throws {
        guard case .theme(let theme, hasNewColors: true) = try await Self.answer(to: "an old library in green") else {
            Issue.record("no theme in new colors")
            return
        }
        #expect(theme.id == "formal")
    }

    @Test("a name inside a description of another look is only one of its words")
    func nameInDescription() async throws {
        let answer = try await Self.answer(to: "a goth bakery", choose: { _, options, _ in
            options.contains("friendly") ? ["friendly"] : []
        })
        guard case .theme(let theme, _) = answer else {
            Issue.record("no theme")
            return
        }
        #expect(theme.id == "friendly")
    }

    @Test("a color alone changes only colors, and no model is asked", arguments: [
        "make it purple", "change the color to purple", "switch to purple", "I'd like purple", "Purple instead, please",
        "make my site's colors purple", "Change the color scheme of my website to purple", "go with purple links",
    ])
    func onlyColors(words: String) async throws {
        guard case .colors(let vars) = try await Self.answer(to: words, choose: Self.noModel) else {
            Issue.record("no colors")
            return
        }
        #expect(vars["color-primary"] == "#6d28d9")
        #expect(Set(vars.keys) == [
            "color-primary", "color-accent", "color-link-dark", "dark-color-primary", "dark-color-accent",
        ])
    }

    @Test("a color that asks for a page changes the page and its text too")
    func pageColors() async throws {
        guard case .colors(let vars) = try await Self.answer(to: "make it cream", choose: Self.noModel) else {
            Issue.record("no colors")
            return
        }
        #expect(vars["color-background"] != nil && vars["dark-color-background"] != nil)
    }

    @Test("a color alone keeps the owner's fonts, corners and page, whichever theme came last")
    func colorsKeepTheDesign() async throws {
        try await Self.withSite { site in
            // A theme, a change by the owner as Design Settings makes it, and another theme.
            _ = try Self.apply(.theme(Self.theme("neon"), hasNewColors: false), to: site)
            func settings(_ vars: [String: String]) throws {
                _ = try DesignApplyService.apply(DesignApplyInput(
                    cssVars: vars, rationaleMarkdown: nil, brandSummary: "", sourceLabel: "Design settings",
                    recordsBrandEntry: false), to: site).get()
                // Design Settings takes the marker out of a document that it changes.
                let design = site.appendingPathComponent("DESIGN.md")
                let text = try String(contentsOf: design, encoding: .utf8)
                try (text + "\nMy own note.\n").write(to: design, atomically: true, encoding: .utf8)
            }
            try settings(["font-heading": "Georgia, serif"])
            _ = try Self.apply(.theme(Self.theme("glass"), hasNewColors: false), to: site)
            try settings(["font-heading": "Futura, sans-serif", "radius-md": "3px", "color-background": "#fffdf5"])
            let before = try Self.values(site)
            let look = try? String(contentsOf: site.appendingPathComponent(ThemeFiles.lookRelativePath), encoding: .utf8)

            let answer = try #require(await Self.request(site, choose: Self.noModel).answer(to: "make it purple"))
            let applied = try Self.apply(answer, to: site)

            let after = try Self.values(site)
            let changed = Set(after.filter { before[$0.key] != $0.value }.keys)
            #expect(changed.isSubset(of: [
                "color-primary", "color-accent", "color-link-dark", "dark-color-primary", "dark-color-accent",
            ]))
            #expect(after["color-primary"] != before["color-primary"] && after["font-heading"] == "Futura, sans-serif")
            #expect(before.keys.allSatisfy { after[$0] != nil })
            #expect(!applied.writtenFiles.contains("docs/brand.md") && !applied.writtenFiles.contains("PRODUCT.md"))
            #expect((try? String(contentsOf: site.appendingPathComponent(ThemeFiles.lookRelativePath), encoding: .utf8)) == look)
        }
    }

    @Test("a stylesheet without readable colors has nothing to change")
    func noColorsToChange() async throws {
        for css in ["", ":root {\n  --brand: red;\n}\n"] {
            let answer = try await Self.withSite(css: css) { await Self.request($0).answer(to: "make it purple") }
            #expect(answer == nil)
        }
    }

    @Test("a color with words that no theme fits changes the colors, not the theme")
    func colorWithUnknownWords() async throws {
        guard case .colors = try await Self.answer(to: "a purple wurble") else {
            Issue.record("replaced the theme")
            return
        }
    }

    @Test("words that ask for no look and no color get the list, and no model is asked", arguments: [
        "use another theme", "make it darker", "change the look of my site", "  ",
    ])
    func saysNothing(words: String) async throws {
        #expect(try await Self.answer(to: words, choose: Self.noModel) == nil)
    }

    @Test("a word that asks for a look is not a filler word")
    func fillerWords() {
        for look in Self.words.looks {
            for phrase in look.words where Self.words.saysNothing(phrase) { Issue.record("\(look.id): \(phrase)") }
        }
        for theme in Self.catalog.offeredForExistingSite {
            for part in theme.name.components(separatedBy: " / ") where Self.words.saysNothing(part) {
                Issue.record("\(theme.id): \(part)")
            }
        }
        for phrase in Self.words.colors.flatMap(\.phrases) + Self.words.pages.flatMap(\.phrases)
        where Self.words.saysNothing(phrase) { Issue.record("\(phrase)") }
    }

    @Test("words that nothing fits, and a site with no word list, get the list of themes")
    func unknown() async throws {
        #expect(try await Self.answer(to: "asdf qwer") == nil)
        let namesOnly = ThemeRequest(catalog: Self.catalog, finder: nil, sourceDirectory: URL(fileURLWithPath: "/nowhere"))
        #expect(await namesOnly.answer(to: "an old library in green") == nil)
        #expect(await namesOnly.answer(to: "Cyberpunk") == .theme(try Self.theme("neon"), hasNewColors: false))
        #expect(namesOnly.unknownReply.hasPrefix("I don't recognize that theme. Available themes: "))
        #expect(namesOnly.unknownReply.contains("Cyberpunk"))
    }

    @Test("the question, the card and the reply say what changes")
    func wording() throws {
        let theme = try Self.theme("neon")
        let plain = ThemeRequest.Answer.theme(theme, hasNewColors: false)
        let colored = ThemeRequest.Answer.theme(theme, hasNewColors: true)
        let colors = ThemeRequest.Answer.colors(["color-primary": "#6d28d9"])
        let done: Result<AppliedDesign, DesignApplyError> = .success(AppliedDesign(updatedVars: [:], writtenFiles: []))
        #expect(plain.question(siteName: "Portfolio") == "Apply the Cyberpunk theme to Portfolio?")
        #expect(colored.question(siteName: "Portfolio")
            == "Apply the Cyberpunk theme, in colors that fit your words, to Portfolio?")
        #expect(colors.question(siteName: "Portfolio") == "Change only the colors of Portfolio, to fit your words?")
        #expect(plain.reply(for: done) == "Applied the Cyberpunk theme.")
        #expect(colored.reply(for: done) == "Applied the Cyberpunk theme. The colors fit your words.")
        #expect(colors.reply(for: done).hasPrefix("Changed the site's colors"))
        for answer in [colored, colors] {
            #expect(!answer.reply(for: .failure(.missingGlobalCSS)).contains("fit your words"))
        }
        #expect(plain.summary == theme.blurb && colored.summary.hasPrefix(theme.blurb))
        #expect(plain.proposalKind == .theme(name: "Cyberpunk") && colors.proposalKind == .siteColors)
    }
}
