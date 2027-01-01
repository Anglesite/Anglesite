import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The theme chooser's search field")
@MainActor
struct ThemeSearchTests {
    private static func catalog() throws -> ThemeCatalog {
        try ThemeCatalog.load(templateURL: SiteKindDescriptions.templateDirectory)
    }

    private static func finder(choose: ThemeFinder.Chooser? = nil) throws -> ThemeFinder {
        ThemeFinder(
            catalog: try catalog(),
            words: try ThemeWordList.load(templateDirectory: SiteKindDescriptions.templateDirectory), choose: choose)
    }

    /// Types `text`, and waits for the answer as the view does.
    private static func type(
        _ text: String, in search: ThemeSearch, themes: [Theme], current: ThemeChoice?
    ) async -> ThemeChoice? {
        search.query = text
        let choice = search.queryDidChange(in: themes, current: current)
        return await search.findSuggestion(in: themes) ?? choice
    }

    @Test("a name finds the theme as it is, with no suggestion")
    func name() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch(finder: try Self.finder())
        let choice = await Self.type("glassmor", in: search, themes: themes, current: ThemeChoice(id: "neon"))
        #expect(choice == ThemeChoice(id: "glass"))
        #expect(search.suggestion == nil && !search.isLooking)
    }

    @Test("a description gives a pick with its colors, and two others at most")
    func description() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch(finder: try Self.finder())
        search.query = "An old library in green"
        #expect(search.queryDidChange(in: themes, current: ThemeChoice(id: "neon")) == nil)
        #expect(search.isLooking)
        let choice = try #require(await search.findSuggestion(in: themes))
        #expect(choice.id == "formal" && choice.colors.main != nil)
        #expect(!search.isLooking)
        let suggestion = try #require(search.suggestion)
        #expect(suggestion.theme == themes.first { $0.id == "formal" }?.recolored(choice.colors))
        #expect(suggestion.others.count <= 2)
        // The view asks again when it comes back, and must not undo what the owner chose meanwhile.
        #expect(await search.findSuggestion(in: themes) == nil)
    }

    @Test("a color alone keeps the theme that the owner had")
    func colorOnly() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch(finder: try Self.finder())
        search.didChoose(ThemeChoice(id: "structured"))
        // Letter by letter, as an owner types: a search for "p" or "pu" shows other themes.
        var choice: ThemeChoice? = ThemeChoice(id: "structured")
        for length in 1...6 {
            choice = await Self.type(String("purple".prefix(length)), in: search, themes: themes, current: choice)
        }
        #expect(choice?.id == "structured" && choice?.colors.main != nil)
    }

    @Test("a color works with no theme chosen before, pasted or typed, and choosing nothing stays possible")
    func colorWithNothingChosen() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let pasted = ThemeSearch(finder: try Self.finder()), typed = ThemeSearch(finder: try Self.finder())
        let first = await Self.type("purple", in: pasted, themes: themes, current: nil)
        #expect(first?.colors.main != nil && pasted.suggestion?.others.count == 2)
        var choice: ThemeChoice?
        for length in 1...6 {
            choice = await Self.type(String("purple".prefix(length)), in: typed, themes: themes, current: choice)
        }
        #expect(choice == first && typed.suggestion == pasted.suggestion)
        #expect(await Self.type("", in: typed, themes: themes, current: choice) == nil)
    }

    @Test("a theme that the owner presses stays, also when an answer comes later")
    func pressWhileLooking() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let (asked, didAsk) = AsyncStream<Void>.makeStream()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let search = ThemeSearch(finder: try Self.finder { _, options, _ in
            didAsk.finish()
            for await _ in gate {}
            return Array(options.prefix(1))
        })
        search.query = "An old library in green"
        _ = search.queryDidChange(in: themes, current: nil)
        let answer = Task { await search.findSuggestion(in: themes) }
        for await _ in asked {}
        search.didChoose(ThemeChoice(id: "structured"))
        #expect(!search.isLooking)
        open.finish()
        #expect(await answer.value == nil && search.suggestion == nil)
        #expect(await search.findSuggestion(in: themes) == nil, "nor does one that starts later")
    }

    @Test("an empty field goes back to the theme that the owner had, as it is")
    func clearing() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch(finder: try Self.finder())
        let described = await Self.type("An old library in green", in: search, themes: themes, current: ThemeChoice(id: "neon"))
        #expect(described?.id == "formal")
        #expect(await Self.type("", in: search, themes: themes, current: described) == ThemeChoice(id: "neon"))
        #expect(search.suggestion == nil)
    }

    @Test("words that fit nothing choose nothing, and the field says so")
    func nothing() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch(finder: try Self.finder())
        #expect(await Self.type("qwertz uiop", in: search, themes: themes, current: ThemeChoice(id: "neon")) == nil)
        #expect(search.suggestion == nil && !search.isLooking)
    }

    @Test("without a finder the field searches names only")
    func namesOnly() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch()
        #expect(!search.readsDescriptions)
        #expect(await Self.type("An old library in green", in: search, themes: themes, current: nil) == nil)
        #expect(!search.isLooking)
    }

    @Test("an answer that comes after more typing is dropped")
    func lateAnswer() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let (asked, didAsk) = AsyncStream<Void>.makeStream()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let search = ThemeSearch(finder: try Self.finder { _, options, _ in
            didAsk.finish()
            for await _ in gate {}
            return Array(options.prefix(1))
        })
        search.query = "An old library in green"
        _ = search.queryDidChange(in: themes, current: nil)
        let answer = Task { await search.findSuggestion(in: themes) }
        for await _ in asked {}
        search.query = "An old library in greenish"
        _ = search.queryDidChange(in: themes, current: nil)
        open.finish()
        #expect(await answer.value == nil)
        #expect(search.suggestion == nil && search.isLooking)
    }

    // MARK: - With a logo

    /// A copy of a logo, as a real file.
    private nonisolated static func copy() -> LogoCopy {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("theme-logo-test-\(UUID().uuidString).png")
        FileManager.default.createFile(atPath: url.path, contents: Data("logo".utf8))
        return LogoCopy(url: url)
    }

    /// Reads `known.png` as a well-known logo, `empty.png` as no picture, and any other as `look`.
    private static func reader(look: LogoLook) throws -> ThemeSearch.LogoReader {
        let known = try finder { _, options, _ in options.contains("well-known") ? ["well-known"] : [] }
        let plain = try finder()
        return { url in
            switch url.lastPathComponent {
            case "empty.png": nil
            case "known.png": ThemeSearch.Logo(copy: copy(), look: look, finder: known)
            default: ThemeSearch.Logo(copy: copy(), look: look, finder: plain)
            }
        }
    }

    private nonisolated static let orange = LogoLook(colors: ["#d2500a", "#141414"], shape: .straight, weight: .heavy, palettes: [.mono])

    @Test("a logo suggests themes that fit, gives its colors to all, and goes away again")
    func logo() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch(finder: try Self.finder(), readLogo: try Self.reader(look: Self.orange))
        let before = ThemeChoice(id: "neon")
        #expect(await search.useLogo(URL(fileURLWithPath: "/logo.png")))
        let shown = search.queryDidChange(in: themes, current: before)
        #expect(shown == ThemeChoice(id: "neon", colors: Self.orange.themeColors) && search.isLooking)
        let pick = try #require(await search.findSuggestion(in: themes))
        #expect(pick == ThemeChoice(id: "structured", colors: Self.orange.themeColors))
        #expect(search.isSuggested(pick) && !search.isSuggested(ThemeChoice(id: "structured")))
        // A name still finds its theme, in the logo's colors.
        #expect(await Self.type("friendly", in: search, themes: themes, current: pick)?.colors == Self.orange.themeColors)

        search.query = ""
        search.removeLogo()
        #expect(search.queryDidChange(in: themes, current: pick) == before)
        #expect(search.suggestion == nil && !search.isLooking && search.colors.isEmpty)
    }

    @Test("a file with no picture and a well-known logo change nothing, and the chooser says why")
    func logoProblems() async throws {
        let search = ThemeSearch(finder: try Self.finder(), readLogo: try Self.reader(look: Self.orange))
        #expect(await !search.useLogo(URL(fileURLWithPath: "/empty.png")))
        #expect(search.logoProblem == .unreadable)
        #expect(await !search.useLogo(URL(fileURLWithPath: "/known.png")))
        #expect(search.logoProblem == .wellKnown && search.logoURL == nil && !search.isReadingLogo)
        #expect(await search.useLogo(URL(fileURLWithPath: "/logo.png")))
        #expect(search.logoProblem == nil)
    }

    @Test("a logo that is removed or replaced while the app reads it isn't taken")
    func lateLogo() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let (asked, didAsk) = AsyncStream<Void>.makeStream()
        let finder = try Self.finder()
        let search = ThemeSearch(finder: finder) { _ in
            didAsk.finish()
            for await _ in gate {}
            return ThemeSearch.Logo(copy: Self.copy(), look: Self.orange, finder: finder)
        }
        let answer = Task { await search.useLogo(URL(fileURLWithPath: "/logo.png")) }
        for await _ in asked {}
        search.removeLogo()
        open.finish()
        #expect(await !answer.value)
        #expect(search.logoURL == nil && !search.isReadingLogo)
    }

    @Test("a theme that the owner presses while the app reads the logo stays, in the logo's colors")
    func pressWhileReading() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let (gate, open) = AsyncStream<Void>.makeStream()
        let (asked, didAsk) = AsyncStream<Void>.makeStream()
        let finder = try Self.finder()
        let search = ThemeSearch(finder: finder) { _ in
            didAsk.finish()
            for await _ in gate {}
            return ThemeSearch.Logo(copy: Self.copy(), look: Self.orange, finder: finder)
        }
        let taken = Task { await search.useLogo(URL(fileURLWithPath: "/logo.png")) }
        for await _ in asked {}
        let pressed = ThemeChoice(id: "glass")
        search.didChoose(pressed)
        open.finish()
        #expect(await taken.value)
        let kept = ThemeChoice(id: "glass", colors: Self.orange.themeColors)
        #expect(search.queryDidChange(in: themes, current: pressed) == kept)
        #expect(await search.findSuggestion(in: themes) == kept)
        // The themes that fit the logo come next to it.
        #expect(search.suggestion?.others.map(\.id).contains("structured") == true)
        #expect(search.suggestion?.others.count == 2)
    }

    @Test("words that name only colors recolor a pressed theme, and choose again after a logo's pick")
    func colorsWithLogo() async throws {
        let themes = try Self.catalog().offeredForExistingSite
        let search = ThemeSearch(finder: try Self.finder(), readLogo: try Self.reader(look: Self.orange))
        #expect(await search.useLogo(URL(fileURLWithPath: "/logo.png")))
        _ = search.queryDidChange(in: themes, current: ThemeChoice(id: "neon"))
        let pick = try #require(await search.findSuggestion(in: themes))
        #expect(await Self.type("make it purple", in: search, themes: themes, current: pick)?.id == "structured")

        let pressed = ThemeChoice(id: "glass", colors: search.colors)
        search.didChoose(pressed)
        let purple = await Self.type("make it all purple", in: search, themes: themes, current: pressed)
        #expect(purple?.id == "glass" && purple?.colors.main == "#6d28d9")
        // A look is a new question.
        #expect(await Self.type("an old library", in: search, themes: themes, current: purple)?.id == "formal")
    }

    @Test("the copy of a logo goes away with the logo, and with the window")
    func logoCopy() async throws {
        func use(_ search: ThemeSearch) async throws -> String {
            #expect(await search.useLogo(URL(fileURLWithPath: "/logo.png")))
            let path = try #require(search.logoURL).path
            #expect(FileManager.default.fileExists(atPath: path))
            return path
        }
        var search: ThemeSearch? = ThemeSearch(finder: try Self.finder(), readLogo: try Self.reader(look: Self.orange))
        let first = try await use(try #require(search))
        let second = try await use(try #require(search))
        #expect(!FileManager.default.fileExists(atPath: first))
        search?.reset()
        #expect(!FileManager.default.fileExists(atPath: second))
        let third = try await use(try #require(search))
        search = nil
        #expect(!FileManager.default.fileExists(atPath: third))
    }

    // MARK: - In the New Site window

    private static func newSite() throws -> NewSiteWizardModel {
        NewSiteWizardModel(catalog: try catalog(), isNameTaken: { _ in false }, themeSearch: ThemeSearch(finder: try finder()))
    }

    @Test("the new site gets the colors of a description, and loses them with another theme")
    func newSiteColors() async throws {
        let model = try Self.newSite()
        model.showThemes()
        model.themeChoice = await Self.type(
            "An old library in green", in: model.themeSearch, themes: model.themes, current: model.themeChoice)
        #expect(model.draft.themeID == "formal" && model.draft.themeColors.main != nil)
        #expect(model.canCreate)
        model.back()
        #expect(model.themeSearch.suggestion != nil && model.themeChoice?.colors.isEmpty == false)
        model.chooseTheme(id: "friendly")
        #expect(model.draft.themeColors.isEmpty)
    }

    @Test("back from words that fit nothing gives the default theme and an empty field")
    func newSiteBack() async throws {
        let model = try Self.newSite()
        let first = model.themeChoice
        model.showThemes()
        model.themeChoice = await Self.type(
            "qwertz uiop", in: model.themeSearch, themes: model.themes, current: model.themeChoice)
        #expect(model.themeChoice == nil && !model.canCreate)
        model.back()
        #expect(model.themeChoice == first && model.themeSearch.query.isEmpty)
    }

    @Test("the finder for this Mac needs the template's word list")
    func onThisMac() throws {
        let folder = FileManager.default.temporaryDirectory
        #expect(ThemeFinder.onThisMac(catalog: try Self.catalog(), siteID: "s", siteDirectory: folder, log: { _ in }) != nil)
        let old = ThemeCatalog(themes: [Theme(id: "a", name: "A", blurb: "", swatch: [], cssVars: [:])])
        #expect(ThemeFinder.onThisMac(catalog: old, siteID: "s", siteDirectory: folder, log: { _ in }) == nil)
    }
}
