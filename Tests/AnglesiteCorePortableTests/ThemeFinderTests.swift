// The model is a fake here: `FoundationModelAssistant.choose` needs Apple Intelligence.
import Foundation
import Testing
@testable import AnglesiteCore

/// What owners may write about a look, and the themes that count as a right first pick.
enum ThemeDescriptions {
    static let all: [(text: String, right: Set<String>)] = [
        ("A concert hall at night: dark wood, brass and red velvet", ["formal"]),
        ("Calm and cheap to read, like a good manual", ["formal", "structured"]),
        ("A surf shop in 1969", ["playful"]),
        ("Neon signs in the rain", ["neon"]),
        ("Soft pink clouds", ["glass", "friendly"]),
        ("A Swiss poster with one red square", ["structured"]),
        ("My grandmother's kitchen garden", ["friendly"]),
        ("Black and white, very clean, much empty space", ["structured"]),
        ("Like a candy store for kids", ["playful"]),
        ("An old library", ["formal"]),
        ("Cheerful 3D people for our startup", ["memphis"]),
        ("Frozen lake in the morning", ["glass"]),
        ("Una panadería de pueblo, cálida y sencilla", ["friendly"]),
        ("Haunted mansion", ["neon", "formal", "goth"]),
        ("Plain HTML, I bring my own CSS", ["blank-css"]),
        ("Serious enough for a bank", ["formal", "structured"]),
    ]
}

@Suite("ThemeFinder")
struct ThemeFinderTests {
    private actor Recorder {
        var requests: [(prompt: String, options: [String], limit: Int)] = []
        var lines: [String] = []
        func record(_ prompt: String, _ options: [String], _ limit: Int) { requests.append((prompt, options, limit)) }
        func log(_ line: String) { lines.append(line) }
    }

    private struct Boom: Error {}

    private static func template() throws -> (catalog: ThemeCatalog, words: ThemeWordList) {
        let directory = SiteKindDescriptions.templateDirectory
        return (try ThemeCatalog.load(templateURL: directory), try ThemeWordList.load(templateDirectory: directory))
    }

    /// A finder on the template's data whose model answers from `answers`, by the kind of question.
    private static func finder(
        themes: [String] = [], colors: [String] = [], pages: [String] = [], recorder: Recorder = Recorder()
    ) throws -> ThemeFinder {
        let (catalog, words) = try template()
        return ThemeFinder(catalog: catalog, words: words, choose: { prompt, options, limit in
            await recorder.record(prompt, options, limit)
            if options.contains("formal") { return themes }
            return options.contains("navy") ? colors : pages
        })
    }

    private static func wordsOnly() throws -> ThemeFinder {
        let (catalog, words) = try template()
        return ThemeFinder(catalog: catalog, words: words, choose: nil)
    }

    @Test("the words give a theme, its colors in their order, and the page")
    func words() async throws {
        let result = try #require(await Self.wordsOnly().suggestion(for: ThemeDescriptions.all[0].text))
        #expect(result.theme.id == "formal")
        #expect(result.colors == ThemeColors(main: "#6b3f22", accent: "#b8862d", paper: "#f6ecdc", night: "#1d0d0b"))
        #expect(result.theme.cssVars["color-background"] == "#f6ecdc")
        #expect(result.others.count <= 2)
        #expect(!result.others.contains { $0.id == "formal" })
    }

    @Test("a longer color name wins over a shorter one in it")
    func longColorNames() throws {
        let words = try Self.template().words
        #expect(words.colors(in: "red velvet").map(\.name) == ["wine red"])
        #expect(words.colors(in: "dark green and red").map(\.name) == ["forest green", "red"])
        #expect(words.colors(in: "no color here").isEmpty)
    }

    @Test("only colors keep the theme that the site has")
    func onlyColors() async throws {
        let catalog = try Self.template().catalog
        let current = try #require(catalog.theme(id: "glass"))
        let result = try #require(await Self.wordsOnly().suggestion(for: "make it purple", current: current))
        #expect(result.theme.id == "glass")
        #expect(result.colors == ThemeColors(main: "#6d28d9"))
        #expect(result.theme.cssVars["color-primary"] != current.cssVars["color-primary"])
        #expect(result.others.isEmpty)
    }

    @Test("a model that answers all the same can't replace the theme for a color", arguments: [
        "make it purple", "Navy and gold, please", "a darker scarlet", "cream", "black and white",
    ])
    func onlyColorsWithModel(text: String) async throws {
        let current = try #require(Self.template().catalog.theme(id: "glass"))
        let recorder = Recorder()
        let finder = try Self.finder(themes: ["neon", "formal"], pages: ["mist and navy"], recorder: recorder)
        let result = try #require(await finder.suggestion(for: text, current: current))
        #expect(result.theme.id == "glass" && result.others.isEmpty && !result.colors.isEmpty)
        #expect(await recorder.requests.isEmpty)
    }

    @Test("a thing or a place that has a color says something about a look", arguments: [
        "a pine forest", "red velvet", "purple and very serious", "surf", "light",
    ])
    func notOnlyColors(text: String) throws {
        #expect(!(try Self.template().words.namesOnlyColors(text)))
    }

    @Test("with no theme to keep, a color gives the first themes in that color")
    func onlyColorsWithoutTheme() async throws {
        let result = try #require(await Self.finder(themes: ["formal"]).suggestion(for: "make it purple"))
        #expect(result.theme.id == "neon" && result.others.count == 2)
        #expect(result.colors == ThemeColors(main: "#6d28d9"))
    }

    @Test("nothing that fits gives nothing")
    func nothing() async throws {
        #expect(await (try Self.wordsOnly()).suggestion(for: "asdf qwer") == nil)
        #expect(await (try Self.wordsOnly()).suggestion(for: "  \n") == nil)
    }

    @Test("the model's theme comes first, and it isn't asked for what the words say")
    func modelFirst() async throws {
        let recorder = Recorder()
        let finder = try Self.finder(themes: ["friendly", "casino"], pages: ["mist and navy"], recorder: recorder)
        let result = try #require(await finder.suggestion(for: "A law journal in purple"))
        #expect(result.theme.id == "friendly")
        #expect(result.others.map(\.id) == ["formal"])
        #expect(result.colors == ThemeColors(main: "#6d28d9", paper: "#eaf2f8", night: "#0b1a30"))
        let requests = await recorder.requests
        #expect(requests.count == 2)
        #expect(requests.first?.prompt.hasSuffix("A law journal in purple") == true)
    }

    @Test("the model reads what the words don't have, and an invented color is dropped")
    func modelOnly() async throws {
        let finder = try Self.finder(themes: ["playful"], colors: ["url(evil)", "teal"], pages: ["void"])
        let result = try #require(await finder.suggestion(for: "asdf"))
        #expect(result.theme.id == "playful")
        #expect(result.colors == ThemeColors(main: "#0b7285"))
    }

    @Test("an unlisted theme and a pack are never suggested, and the site's own theme can stay")
    func offeredOnly() async throws {
        let (catalog, words) = try Self.template()
        let looks = ["community", "cactus", "formal"].map { ThemeWordList.Look(
                id: $0, letters: "serif", shape: .straight, weight: .thin, palettes: [.deep], words: ["old library"]) }
        let list = ThemeWordList(looks: looks, colors: words.colors, pages: [])
        let finder = ThemeFinder(catalog: catalog, words: list, choose: nil)
        let result = try #require(await finder.suggestion(for: "An old library"))
        #expect(result.theme.id == "formal" && result.others.isEmpty)
        let community = try #require(catalog.theme(id: "community"))
        #expect(community.isUnlisted)
        #expect(await finder.suggestion(for: "purple", current: community)?.theme.id == "community")
    }

    @Test("a failure leaves the words' answer and a line in the log")
    func failure() async throws {
        let recorder = Recorder()
        let (catalog, words) = try Self.template()
        let finder = ThemeFinder(
            catalog: catalog, words: words, choose: { _, _, _ in throw Boom() }, log: { await recorder.log($0) })
        #expect(await finder.suggestion(for: "An old library")?.theme.id == "formal")
        #expect(await recorder.lines.count == 1)
    }

    @Test("a cancel gives nothing, and asks nothing more")
    func cancel() async throws {
        let recorder = Recorder()
        let (catalog, words) = try Self.template()
        let finder = ThemeFinder(catalog: catalog, words: words, choose: { prompt, options, limit in
            await recorder.record(prompt, options, limit)
            withUnsafeCurrentTask { $0?.cancel() }
            return ["formal"]
        }, log: { await recorder.log($0) })
        #expect(await Task { await finder.suggestion(for: "An old library") }.value == nil)
        #expect(await recorder.requests.count == 1)
        #expect(await recorder.lines.isEmpty)
    }

    // MARK: - The template's own words

    @Test("each theme with a style file has words, and each color is a hex color")
    func templateWords() throws {
        let (catalog, words) = try Self.template()
        #expect(Set(words.looks.map(\.id)) == Set(catalog.offeredForExistingSite.map(\.id)))
        for hex in words.colors.map(\.hex) + words.pages.flatMap({ [$0.paper, $0.night] }) {
            #expect(hex.count == 7 && WCAGContrast.hexToRGB(hex) != nil, "\(hex)")
        }
        for names in [words.colors.map(\.name), words.pages.map(\.name)] {
            #expect(Set(names).count == names.count)
        }
        for page in words.pages {
            #expect(WCAGContrast.hexToRGB(page.paper)?.asPage(dark: false).hex == page.paper, "\(page.name)")
            #expect(WCAGContrast.hexToRGB(page.night)?.asPage(dark: true).hex == page.night, "\(page.name)")
        }
    }

    /// The word search alone. The rest of the list needs the model.
    @Test("the word search finds at least 12 of the 16 descriptions")
    func templateDescriptions() async throws {
        let finder = try Self.wordsOnly()
        var missed: [String] = []
        for description in ThemeDescriptions.all {
            let id = await finder.suggestion(for: description.text)?.theme.id
            if !(id.map(description.right.contains) ?? false) { missed.append("\(description.text): \(id ?? "nothing")") }
        }
        #expect(ThemeDescriptions.all.count == 16)
        #expect(missed.count <= 4, "missed: \(missed)")
    }

    @Test("everyday words don't lead to a style of one mood", arguments: [
        "A bakery in the heart of town", "Your dream home", "Raw food and juice",
    ])
    func everydayWords(_ text: String) async throws {
        #expect(await (try Self.wordsOnly()).suggestion(for: text)?.theme.group != .moods)
        #expect(await (try Self.wordsOnly()).suggestion(for: text)?.theme.id != "brutalism")
    }

    /// One description for each theme that came after the first eight, with no name of a theme in it.
    @Test("the word search finds each newer theme", arguments: [
        ("A bungalow with stained glass", "craftsman"),
        ("An art deco movie palace", "raygun"),
        ("A roadside motel with a jukebox", "atompunk"),
        ("Moon landing, in the sixties", "spaceage"),
        ("Tie dye and flower power", "hippie"),
        ("A brutalist website", "brutalism"),
        ("The control panel of a 1980s stereo", "cassette"),
        ("An ad for a personal computer in 1984", "silicon"),
        ("A cafe with an open mic night", "coffeehouse"),
        ("Like a fan page from 1996, with a guestbook", "oldweb"),
        ("A paper cup at the roller rink", "foodcourt"),
        ("Liquid metal for the new millennium", "y2k"),
        ("Rhinestones and glitter for my nail salon", "mcbling"),
        ("Glossy bubbles and a dolphin", "aero"),
        ("A gaming computer with LED lights", "matanero"),
        ("A retro game shop", "webcore"),
        ("A sustainable farm with solar panels", "solarpunk"),
        ("Poetry, tweed and candlelight", "academia"),
        ("A haunted house with bats", "goth"),
        ("Surreal, like a daydream", "dreamcore"),
        ("Strange and unsettling, with glitches", "weirdcore"),
        ("An empty hallway with an exit sign", "liminal"),
        ("Kawaii teddy bears", "cutecore"),
        ("Striped socks and cat ears", "femboy"),
    ])
    func newerThemes(text: String, id: String) async throws {
        #expect(await (try Self.wordsOnly()).suggestion(for: text)?.theme.id == id)
    }

    @Test("a decade gives a theme of that decade", arguments: [
        ("a 1920s look", "raygun"), ("a 1950s look", "atompunk"), ("a 1960s look", "spaceage"),
        ("a 1970s look", "hippie"), ("a 1980s look", "cassette"), ("a 1990s look", "coffeehouse"),
        ("a 2000s look", "y2k"),
    ])
    func decades(text: String, id: String) async throws {
        #expect(await (try Self.wordsOnly()).suggestion(for: text)?.theme.id == id)
    }

    @Test("ordinary words of a business give no theme", arguments: [
        "We take pride in our work", "Open to everybody, every day",
    ])
    func ordinaryWords(text: String) async throws {
        #expect(await (try Self.wordsOnly()).suggestion(for: text) == nil)
    }

    @Test("a word counts once for each theme")
    func wordsCountOnce() throws {
        for look in try Self.template().words.looks {
            let words = look.words.map { PlainWords.words(in: $0) }
            #expect(Set(words).count == words.count, "\(look.id)")
        }
    }

    @Test("each question stays well inside the model's window")
    func promptSize() async throws {
        let recorder = Recorder()
        _ = await (try Self.finder(recorder: recorder)).suggestion(for: String(repeating: "x", count: 500))
        let requests = await recorder.requests
        #expect(requests.count == 3)
        for request in requests {
            let text = request.prompt + request.options.joined(separator: "\n")
            #expect(FoundationModelContextBudget.estimatedTokens(for: text) < FoundationModelContextBudget.onDeviceTokenBudget / 2)
        }
    }
}
