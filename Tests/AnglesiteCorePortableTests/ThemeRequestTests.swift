import Foundation
import Testing
@testable import AnglesiteCore

/// The owner's words for a site's look, as the chat and Siri pass them on.
@Suite("ThemeRequest")
struct ThemeRequestTests {
    private static let catalog = try! ThemeCatalog.load(templateURL: SiteKindDescriptions.templateDirectory)

    /// A site folder with these files, for one test.
    private static func withSite<T>(_ files: [String: String] = [:], _ body: (URL) async throws -> T) async throws -> T {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("theme-request-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        for (name, text) in files {
            try text.write(to: site.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return try await body(site)
    }

    private static func answer(
        to words: String, files: [String: String] = [:], choose: ThemeFinder.Chooser? = nil
    ) async throws -> ThemeRequest.Answer? {
        let list = try ThemeWordList.load(templateDirectory: SiteKindDescriptions.templateDirectory)
        let finder = ThemeFinder(catalog: catalog, words: list, choose: choose)
        return try await withSite(files) {
            await ThemeRequest(catalog: catalog, finder: finder, sourceDirectory: $0).answer(to: words)
        }
    }

    /// The design document that the app writes when it applies `id`.
    private static func design(applied id: String?) -> [String: String] {
        ["DESIGN.md": DesignContextDocument.render(
            axes: nil, cssVars: ["color-primary": "#112233"], brandVoicePreamble: nil, freedesignmdSystem: nil,
            appliedThemeOrPackID: id)]
    }

    /// A model that must not be asked.
    private static let noModel: ThemeFinder.Chooser = { _, _, _ in
        Issue.record("asked the model")
        return []
    }

    @Test("a name gives that theme as it is, and no model is asked", arguments: [
        ("Cyberpunk", "neon"), ("glass", "glass"), ("friendly", "friendly"),
        ("the Cyberpunk theme, please", "neon"), ("Use Glassmorphism", "glass"),
    ])
    func names(words: String, id: String) async throws {
        let answer = try #require(await Self.answer(to: words, choose: Self.noModel))
        #expect(answer.theme == Self.catalog.theme(id: id))
        #expect(!answer.hasNewColors)
    }

    @Test("a name with a color gives that theme in that color, whatever theme the site has")
    func nameWithColor() async throws {
        let answer = try #require(await Self.answer(
            to: "Glassmorphism in purple", files: Self.design(applied: "formal"), choose: Self.noModel))
        let own = try #require(Self.catalog.theme(id: "glass"))
        #expect(answer.theme.id == "glass" && answer.hasNewColors)
        #expect(answer.theme.cssVars["color-primary"] != own.cssVars["color-primary"])
    }

    @Test("a description gives the theme that fits, in the colors of the words")
    func description() async throws {
        let answer = try #require(await Self.answer(to: "an old library in green", files: Self.design(applied: "neon")))
        #expect(answer.theme.id == "formal" && answer.hasNewColors)
    }

    @Test("a name inside a description of another look is only one of its words")
    func nameInDescription() async throws {
        let answer = try #require(await Self.answer(to: "a goth bakery", choose: { _, options, _ in
            options.contains("friendly") ? ["friendly"] : []
        }))
        #expect(answer.theme.id == "friendly")
    }

    @Test("a color alone keeps the theme that was applied last, not the one that the site started with")
    func colorKeepsAppliedTheme() async throws {
        let files = Self.design(applied: "glass").merging([".site-config": "THEME=neon\n"]) { first, _ in first }
        let answer = try #require(await Self.answer(to: "make it purple", files: files, choose: Self.noModel))
        #expect(answer.theme.id == "glass" && answer.hasNewColors)
    }

    @Test("a site with no theme applied since has the one that it started with")
    func colorKeepsFirstTheme() async throws {
        let answer = try #require(await Self.answer(to: "make it purple", files: [".site-config": "THEME=friendly\n"]))
        #expect(answer.theme.id == "friendly")
    }

    @Test("a color alone gives nothing when the site has a design of its own")
    func colorWithoutTheme() async throws {
        // An interview wrote the design after the site started with a theme.
        let interview = Self.design(applied: nil).merging([".site-config": "THEME=neon\n"]) { first, _ in first }
        #expect(try await Self.answer(to: "make it purple", files: interview, choose: Self.noModel) == nil)
        #expect(try await Self.answer(to: "make it purple") == nil)
        let pack = try #require(Self.catalog.themes.first { $0.pack != nil })
        #expect(try await Self.answer(to: "make it purple", files: Self.design(applied: pack.id)) == nil)
    }

    @Test("words that nothing fits, and a site with no word list, get the list of themes")
    func unknown() async throws {
        #expect(try await Self.answer(to: "asdf qwer") == nil)
        #expect(try await Self.answer(to: "  ") == nil)
        let namesOnly = ThemeRequest(catalog: Self.catalog, finder: nil, sourceDirectory: URL(fileURLWithPath: "/nowhere"))
        #expect(await namesOnly.answer(to: "an old library in green") == nil)
        #expect(await namesOnly.answer(to: "Cyberpunk")?.theme.id == "neon")
        #expect(namesOnly.unknownReply.hasPrefix("I don't recognize that theme. Available themes: "))
        #expect(namesOnly.unknownReply.contains("Cyberpunk"))
    }

    @Test("the question and the reply say that the colors fit the words, but only then")
    func wording() throws {
        let theme = try #require(Self.catalog.theme(id: "neon"))
        let plain = ThemeRequest.Answer(theme: theme, hasNewColors: false)
        let colored = ThemeRequest.Answer(theme: theme, hasNewColors: true)
        let done: Result<AppliedDesign, DesignApplyError> = .success(AppliedDesign(updatedVars: [:], writtenFiles: []))
        #expect(plain.question(siteName: "Portfolio") == "Apply the Cyberpunk theme to Portfolio?")
        #expect(colored.question(siteName: "Portfolio")
            == "Apply the Cyberpunk theme, in colors that fit your words, to Portfolio?")
        #expect(plain.reply(for: done) == "Applied the Cyberpunk theme.")
        #expect(colored.reply(for: done) == "Applied the Cyberpunk theme. The colors fit your words.")
        #expect(!colored.reply(for: .failure(.missingGlobalCSS)).contains("fit your words"))
        #expect(plain.summary == theme.blurb && colored.summary.hasPrefix(theme.blurb))
    }

    @Test("the design document gives back the theme that was applied")
    func appliedTheme() {
        #expect(DesignContextDocument.appliedThemeOrPackID(in: Self.design(applied: "glass")["DESIGN.md"]!) == "glass")
        #expect(DesignContextDocument.appliedThemeOrPackID(in: Self.design(applied: nil)["DESIGN.md"]!) == nil)
        #expect(DesignContextDocument.appliedThemeOrPackID(in: "### Applied theme") == nil)
        #expect(DesignContextDocument.appliedThemeOrPackID(in: "### Applied theme\r\n\r\nNo theme.\r\n") == nil)
    }
}
