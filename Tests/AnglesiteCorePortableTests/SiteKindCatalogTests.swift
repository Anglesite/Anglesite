// Portable target because the search is pure Foundation, so the Linux CI leg runs it.
import Foundation
import Testing
@testable import AnglesiteCore

/// What owners may write, and the kinds that count as a right first pick.
enum SiteKindDescriptions {
    static let all: [(text: String, right: Set<String>)] = [
        ("Piano tuner", ["home-repair", "appliance-repair"]),
        ("Mobile dog groomer", ["pet-groomer"]),
        ("Beekeeper who sells honey", ["csa-farm-share", "grocery", "online-store", "working-farm"]),
        ("Church", ["faith-group"]),
        ("Notary", ["law-office", "tax-preparer"]),
        ("Dive bar", ["bar"]),
        ("I fix old clocks", ["jeweler", "appliance-repair", "home-repair"]),
        ("We teach kids to swim", ["tutor-or-music-teacher", "personal-trainer", "sports-team"]),
        ("Tamales from a cart", ["food-truck"]),
        ("I paint pets in watercolor", ["visual-artist"]),
        ("Wedding cakes from my kitchen", ["bakery", "caterer"]),
        ("Tax help for freelancers", ["tax-preparer", "bookkeeper"]),
        ("Our street fights a new freeway", ["campaign", "neighborhood-group"]),
        ("Used vinyl records", ["thrift-and-vintage"]),
        ("I walk dogs at noon", ["dog-walker-and-pet-sitter"]),
        ("Little museum of telephones", ["museum", "roadside-attraction"]),
        ("Bat boxes and owl houses", ["woodworker", "online-store", "carpenter", "hardware-store"]),
        ("Our wedding in June", ["wedding"]),
        ("A place for my recipes", ["hobby", "blogger"]),
        ("Water district", ["utility"]),
        ("A falconer who keeps birds off vineyards", ["pest-control"]),
        ("Afinador de pianos", ["home-repair", "appliance-repair"]),
        ("Punk band from Fremont", ["performer", "theater-music"]),
        ("Doula", ["home-care", "doctor", "physical-therapist", "therapist"]),
    ]

    static func templateCatalog() throws -> SiteKindCatalog {
        try SiteKindCatalog.load(templateDirectory: templateDirectory)
    }

    static let templateDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)
}

@Suite("SiteKindCatalog")
struct SiteKindCatalogTests {
    private static let catalog = SiteKindCatalog(
        starters: [.init(id: "food", name: "Food"), .init(id: "trades", name: "Trades")],
        kinds: [
            SiteKind(id: "bar", name: "Bar", starter: "food", also: ["wine bar", "brewpub"]),
            SiteKind(id: "food-truck", name: "Food truck", starter: "food", also: ["street food"]),
            SiteKind(id: "bakery", name: "Bakery", starter: "food"),
            SiteKind(id: "repair", name: "Home repair", starter: "trades"),
        ],
        entries: [
            .init(words: ["piano tuner"], kinds: ["repair", "bar"]),
            .init(words: ["cupcakes"], kinds: ["gone", "bakery"]),
        ])

    private func ids(_ text: String) -> [String] { Self.catalog.search(text).map(\.kind.id) }

    @Test("a phrase from the word file finds its kinds in their order")
    func phrases() {
        #expect(ids("I am a piano tuner in Reno") == ["repair", "bar"])
        #expect(ids("tuner for a piano").isEmpty)
    }

    @Test("a name and its other names match, without case, accents and plurals")
    func names() {
        #expect(ids("BAKERIES").first == "bakery")
        #expect(ids("a Bàkery").first == "bakery")
        #expect(ids("brewpub") == ["bar"])
        #expect(ids("food truck").first == "food-truck")
    }

    @Test("words that say nothing about the kind find nothing")
    func stopWords() {
        #expect(ids("a website for my small business").isEmpty)
        #expect(ids("  ").isEmpty)
        #expect(ids("🎹 ???").isEmpty)
    }

    @Test("only the kind's own name counts as the whole name")
    func wholeName() {
        #expect(Self.catalog.search("my bakery").first?.isWholeName == true)
        #expect(Self.catalog.search("a bakery for dogs").first?.isWholeName == false)
    }

    @Test("a word entry skips a kind that the catalog doesn't have")
    func unknownKind() {
        #expect(ids("cupcakes") == ["bakery"])
    }

    // MARK: - The template's own files

    @Test("the template's kinds and words refer to each other correctly")
    func templateFiles() throws {
        let catalog = try SiteKindDescriptions.templateCatalog()
        let ids = catalog.kinds.map(\.id)
        #expect(catalog.kinds.count > 100)
        #expect(Set(ids).count == ids.count)
        let starters = catalog.starters.map(\.id)
        #expect(Set(starters).count == starters.count)
        #expect(Set(catalog.kinds.map(\.starter)) == Set(starters))

        struct Words: Decodable { let entries: [SiteKindCatalog.WordEntry] }
        let file = SiteKindDescriptions.templateDirectory.appendingPathComponent("integrations/site-kinds/words.json")
        let entries = try JSONDecoder().decode(Words.self, from: Data(contentsOf: file)).entries
        let unknown = entries.flatMap(\.kinds).filter { !ids.contains($0) }
        #expect(unknown.isEmpty, "words.json names kinds that kinds.json doesn't have: \(unknown)")
        let phrases = entries.flatMap(\.words)
        #expect(Set(phrases).count == phrases.count, "a phrase is in words.json twice")
        for description in SiteKindDescriptions.all {
            #expect(description.right.isSubset(of: ids), "\(description.text)")
        }
    }

    @Test("each kind is the first match for its own name")
    func templateNames() throws {
        let catalog = try SiteKindDescriptions.templateCatalog()
        for kind in catalog.kinds {
            let first = try #require(catalog.search(kind.name).first, "\(kind.name)")
            #expect(first.kind == kind && first.isWholeName, "\(kind.name)")
        }
    }

    /// The word search alone. The rest of the list needs the model: see `SiteKindModelTests`.
    @Test("the word search finds at least 15 of the 24 descriptions")
    func templateDescriptions() throws {
        let catalog = try SiteKindDescriptions.templateCatalog()
        let missed = SiteKindDescriptions.all.filter { description in
            guard let first = catalog.search(description.text).first else { return true }
            return !description.right.contains(first.kind.id)
        }
        #expect(SiteKindDescriptions.all.count == 24)
        #expect(missed.count <= 9, "missed: \(missed.map(\.text))")
    }
}
