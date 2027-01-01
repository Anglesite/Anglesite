import Foundation
import Testing
@testable import AnglesiteCore

/// The starters step of the New Site window, with the app's own template.
@MainActor
struct NewSiteStartersTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    private func model(kindsWithPages: Set<String>? = nil) throws -> NewSiteWizardModel {
        let kinds = try SiteKindCatalog.load(templateDirectory: Self.template)
        return NewSiteWizardModel(
            catalog: try ThemeCatalog.load(templateURL: Self.template), kindCatalog: kinds,
            kindsWithPages: kindsWithPages ?? Set(kinds.kinds.map(\.id)),
            isNameTaken: { _ in false })
    }

    @Test("the kinds with pages are the ones that the template has files for")
    func kindsWithPages() throws {
        let kinds = try SiteKindCatalog.load(templateDirectory: Self.template)
        let withPages = try StarterPages.kinds(of: kinds, templateDirectory: Self.template)
        #expect(withPages.contains("food-truck"))
        #expect(withPages.isSubset(of: kinds.kinds.map(\.id)))
    }

    @Test("starts on the blank site with the default theme")
    func startsBlank() throws {
        let model = try model()
        #expect(model.category == .blank)
        #expect(model.choice == .blank)
        #expect(model.choices == [.blank])
        #expect(model.draft.starter == nil)
        #expect(model.draft.themeID == "neon")
        #expect(model.canCreate)
    }

    @Test("a starter shows its kinds and chooses the first")
    func starter() throws {
        let model = try model()
        model.select(.starter("food"))
        let kinds = model.choices.compactMap { if case .kind(let id) = $0 { model.kind(id: id) } else { nil } }
        #expect(kinds.contains { $0.id == "food-truck" })
        #expect(kinds.allSatisfy { $0.starter == "food" })
        #expect(model.choice == model.choices.first)
        #expect(model.draft.starter == kinds.first)
        #expect(model.draft.siteType == .blank)
        model.choose(.kind("food-truck"))
        #expect(model.draft.starter?.id == "food-truck")
        model.select(.blank)
        #expect(model.draft.starter == nil)
    }

    @Test("only the kinds with pages are offered, and a starter with nothing to offer is left out")
    func onlyKindsWithPages() throws {
        let model = try model(kindsWithPages: ["bakery"])
        // The other three have a ready-made design.
        #expect(model.starters.map(\.id) == ["food", "digital", "organization", "personal"])
        model.select(.starter("food"))
        #expect(model.choices == [.kind("bakery")])
        model.choose(.kind("food-truck"))
        #expect(model.choice == .kind("bakery"))
        model.query = "food truck"
        #expect(!model.choices.contains(.kind("food-truck")))
    }

    @Test("a search looks in every starter, and a choice moves the sidebar")
    func search() throws {
        let model = try model()
        model.select(.starter("retailer"))
        model.query = "plumber"
        #expect(model.choices.first == .kind("plumber"))
        #expect(model.choice == .kind("plumber"), "the first result, because the earlier choice is hidden")
        #expect(model.draft.starter?.id == "plumber")
        #expect(model.category == .starter("trades"))
        #expect(model.query == "plumber")
        model.query = "cactus"
        #expect(model.choices.contains(.design("cactus")))
        model.query = "zzzz"
        #expect(model.choices.isEmpty)
        #expect(!model.canCreate)
        model.query = ""
        #expect(model.choice == .design("cactus"))
        #expect(model.canCreate)
        model.select(.blank)
        #expect(model.query.isEmpty)
    }

    @Test("each kind's name, typed letter by letter, chooses that kind")
    func typedNames() throws {
        let kinds = try SiteKindCatalog.load(templateDirectory: Self.template).kinds
        for kind in kinds {
            let model = try model()
            for length in 1...kind.name.count { model.query = String(kind.name.prefix(length)) }
            #expect(model.choice == .kind(kind.id), "\(kind.name)")
        }
    }

    /// What owners type first, and the kind that has to be chosen.
    @Test("a word of a name, or its beginning, finds the kinds with that name", arguments: [
        ("hair", "hair-salon"), ("dog", "dog-walker-and-pet-sitter"), ("law", "law-office"), ("roof", "roofer"),
        ("hvac", "hvac-tech"), ("nail", "nail-salon"), ("solar", "solar-installer"), ("car", "car-sharing"),
        ("car w", "car-wash-and-detailing"), ("truck", "trucker"), ("cafe", "cafe"), ("salon", "hair-salon"),
        ("flori", "gifts-and-flowers"), ("dog groomer", "pet-groomer"), ("car repair", "auto-repair"),
    ])
    func firstWords(_ text: String, _ kind: String) throws {
        let model = try model()
        model.query = text
        #expect(model.choice == .kind(kind), "\(model.choices.prefix(5))")
    }

    @Test("the search shows all the kinds with the typed word")
    func allWithWord() throws {
        let model = try model()
        model.query = "truck"
        #expect(model.choices.contains(.kind("food-truck")))
        model.query = "car"
        #expect(Set([.kind("car-wash-and-detailing"), .kind("carpenter"), .kind("auto-repair")]).isSubset(of: model.choices))
        model.query = "salon"
        #expect(model.choices.contains(.kind("nail-salon")))
    }

    @Test("the same text again keeps the result that was clicked")
    func sameText() throws {
        let model = try model()
        model.query = "food"
        let other = try #require(model.choices.last)
        #expect(other != model.choice)
        model.choose(other)
        model.query = "food"
        #expect(model.choice == other)
        model.query = "food t"
        #expect(model.choice == model.choices.first)
    }

    @Test("a ready-made design has its own look, so it skips the themes")
    func design() throws {
        let model = try model()
        model.select(.starter("digital"))
        #expect(model.choices.last == .design("astrowind"))
        model.choose(.design("astrowind"))
        #expect(model.category == .starter("digital"))
        #expect(model.draft.starter == nil)
        #expect(model.draft.themeID == "astrowind")
        #expect(model.draft.siteType == .business)
        #expect(!model.asksForTheme)
        model.showThemes()
        #expect(model.step == .chooser)
        #expect(model.canCreate)

        model.choose(.kind("food-truck"))
        #expect(model.draft.themeID == "neon")
        #expect(model.draft.siteType == .blank)
    }

    @Test("each design is in one starter, and the themes hold none")
    func everyDesign() throws {
        let model = try model()
        let designs = model.catalog.offered.filter { $0.category != nil }.map(\.id)
        var found: [String] = []
        for starter in model.starters {
            model.select(.starter(starter.id))
            found += model.choices.compactMap { if case .design(let id) = $0 { id } else { nil } }
        }
        #expect(found.sorted() == designs.sorted())
        #expect(model.themes.allSatisfy { $0.category == nil })
    }

    @Test("the theme step keeps the starter and its theme in both directions")
    func themeStep() throws {
        let model = try model()
        model.choose(.kind("bakery"))
        model.showThemes()
        #expect(model.step == .theme)
        #expect(model.themes.count > 1)
        model.chooseTheme(id: "friendly")
        model.chooseTheme(id: "")
        #expect(!model.canCreate, "a search with no result chooses no theme")
        model.back()
        #expect(model.draft.themeID == "neon")
        #expect(model.canCreate)
        model.showThemes()
        model.chooseTheme(id: "friendly")
        model.back()
        #expect(model.step == .chooser)
        #expect(model.draft.starter?.id == "bakery")
        #expect(model.draft.themeID == "friendly")
        model.choose(.kind("food-truck"))
        #expect(model.draft.themeID == "friendly")
    }

    @Test("only the newsroom makes an EmDash site, with no starter pages and any design")
    func newsroom() throws {
        let model = try model()
        #expect(model.draft.siteKind == .anglesite)
        model.choose(.kind("bakery"))
        model.select(.newsroom)
        #expect(model.category == .newsroom && model.choice == .newsroom)
        #expect(model.choices == [.newsroom])
        #expect(model.draft.siteKind == .emdash)
        #expect(model.draft.starter == nil)
        #expect(model.canCreate && model.asksForTheme)
        model.showThemes()
        #expect(model.step == .theme)
        #expect(model.themes.contains { $0.id == "astropaper" })
        model.chooseTheme(id: "astropaper")
        model.back()
        model.select(.newsroom)
        #expect(model.draft.themeID == "astropaper", "the same row again changes nothing")

        // Any other choice is an Anglesite site again, and the design doesn't go with a starter.
        model.select(.starter("food"))
        #expect(model.draft.siteKind == .anglesite)
        #expect(model.draft.themeID == "neon")
        model.select(.newsroom)
        model.select(.blank)
        #expect(model.draft.siteKind == .anglesite)
    }

    @Test("a design is built as itself after a theme was picked for a newsroom")
    func designAfterNewsroom() throws {
        let model = try model()
        model.select(.newsroom)
        model.showThemes()
        model.chooseTheme(id: "friendly")
        model.back()
        model.choose(.design("cactus"))
        #expect(model.draft.siteKind == .anglesite)
        #expect(model.canCreate && !model.asksForTheme)
        #expect(model.draft.themeID == "cactus")
        #expect(model.draft.siteType == SiteType(rawValue: try #require(model.catalog.theme(id: "cactus")?.category)))
    }

    @Test("a search for news shows the newsroom but chooses a starter for one writer", arguments: [
        "news", "newspaper", "Local newspaper", "newsroom", "newspap", "magazine", "I run a news site",
        "journalis", "journalist",
    ])
    func newsroomSearch(_ text: String) throws {
        let model = try model()
        model.query = text
        #expect(model.choices.last == .newsroom, "\(model.choices)")
        #expect(model.choice == .kind("blogger"), "\(model.choices)")
        #expect(model.draft.siteKind == .anglesite)
        #expect(model.canCreate)

        // A press opens the newsroom's page, which the search would hide.
        model.choose(.newsroom)
        #expect(model.query.isEmpty)
        #expect(model.category == .newsroom && model.choice == .newsroom)
        #expect(model.draft.siteKind == .emdash)
    }

    @Test("a search that finds only the newsroom waits for a press")
    func onlyNewsroomFound() throws {
        let model = try model()
        model.query = "EmDash"
        #expect(model.choices == [.newsroom])
        #expect(model.choice == .blank && model.draft.siteKind == .anglesite)
        #expect(!model.canCreate)
        model.query = ""
        #expect(model.choice == .blank && model.canCreate)
    }

    @Test("other words don't bring up the newsroom", arguments: ["newsletter", "new", "team", "a team of writers", "bakery", "  "])
    func notNewsroom(_ text: String) throws {
        let model = try model()
        model.query = text
        #expect(!model.choices.contains(.newsroom))
    }

    @Test("words from Siri leave an open newsroom")
    func siriLeavesNewsroom() throws {
        for (words, choice) in [("plumber", NewSiteWizardModel.Choice.kind("plumber")), ("zzzz", .blank), ("EmDash", .blank)] {
            let model = try model()
            model.select(.newsroom)
            model.search(for: words)
            #expect(model.choice == choice)
            #expect(model.draft.siteKind == .anglesite)
        }
    }

    @Test("with no kinds the window offers the blank site and the newsroom")
    func noKinds() throws {
        let model = NewSiteWizardModel(
            catalog: ThemeCatalog(themes: [Theme(id: "classic", name: "Classic", blurb: "", swatch: [], cssVars: [:])]),
            isNameTaken: { _ in false })
        #expect(model.starters.isEmpty)
        #expect(model.choices == [.blank])
        #expect(model.canCreate)
        model.select(.newsroom)
        #expect(model.draft.siteKind == .emdash && model.canCreate, "it needs no file of kinds")
    }
}
