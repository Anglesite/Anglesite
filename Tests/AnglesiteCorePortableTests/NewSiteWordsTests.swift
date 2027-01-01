import Foundation
import Testing
@testable import AnglesiteCore

/// "What is your website for?" in the owner's own words, with a model that gives fixed answers.
@Suite("The owner's words in New Site")
@MainActor
struct NewSiteWordsTests {
    private static func model(
        kindsWithPages: Set<String>? = nil, choose: SiteKindFinder.Chooser?
    ) throws -> NewSiteWizardModel {
        let directory = SiteKindDescriptions.templateDirectory
        let kinds = try SiteKindCatalog.load(templateDirectory: directory)
        return NewSiteWizardModel(
            catalog: try ThemeCatalog.load(templateURL: directory), kindCatalog: kinds,
            kindsWithPages: kindsWithPages ?? Set(kinds.kinds.map(\.id)),
            makeKindFinder: { SiteKindFinder(catalog: $0, choose: choose) },
            isNameTaken: { _ in false })
    }

    /// A model that chooses `kinds`, from any starter.
    private nonisolated static func answers(_ kinds: String...) -> SiteKindFinder.Chooser {
        { _, options, _ in
            let known = kinds.filter(options.contains)
            return known.isEmpty ? Array(options.prefix(3)) : known
        }
    }

    @Test("the model's kinds come first, then the matches of the word search")
    func modelFirst() async throws {
        let model = try Self.model(choose: Self.answers("tutor-or-music-teacher"))
        model.query = "I tune pianos"
        #expect(model.isReadingWords)
        let words = model.choices
        #expect(model.choice == words.first && words.count > 1)
        #expect(await model.findKinds()?.id == "tutor-or-music-teacher")
        #expect(model.choice == .kind("tutor-or-music-teacher") && model.choices.first == model.choice)
        #expect(Set(words).isSubset(of: model.choices) && Set(model.choices).count == model.choices.count)
        #expect(model.draft.starter?.id == "tutor-or-music-teacher" && !model.isReadingWords)
        model.query = ""
        #expect(!model.choices.isEmpty && !model.isReadingWords)
    }

    @Test("the newsroom's name doesn't go to the model, which doesn't know it", arguments: ["EmDash", "emda", "Newsroom"])
    func newsroomName(_ text: String) async throws {
        let model = try Self.model(choose: Self.answers("bakery"))
        model.query = text
        let choice = model.choice
        #expect(!model.isReadingWords)
        #expect(await model.findKinds() == nil)
        #expect(model.choice == choice && model.choices.last == .newsroom)
        #expect(model.canCreate == (text == "Newsroom"))
    }

    @Test("the model reads a description of a news site, and the newsroom stays a card to press")
    func newsDescription() async throws {
        let model = try Self.model(choose: Self.answers("writer"))
        model.query = "I run a news site"
        #expect(await model.findKinds()?.id == "writer")
        #expect(model.choice == .kind("writer") && model.choices.last == .newsroom)
        #expect(model.draft.siteKind == .anglesite)
    }

    @Test("the model is offered only the kinds that have pages")
    func onlyOffered() async throws {
        let model = try Self.model(kindsWithPages: ["bakery", "cafe"]) { _, options, _ in
            #expect(Set(options).isSubset(of: ["food", "bakery", "cafe"]))
            return Array(options.prefix(1))
        }
        model.query = "etwas mit Brot"
        #expect(model.choices.isEmpty && !model.canCreate)
        #expect(await model.findKinds() != nil)
        #expect(model.canCreate)
    }

    @Test("a card that the owner presses stays, also when an answer comes later")
    func press() async throws {
        let (asked, didAsk) = AsyncStream<Void>.makeStream()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = try Self.model { _, options, _ in
            didAsk.finish()
            for await _ in gate {}
            return Array(options.prefix(1))
        }
        model.query = "I tune pianos"
        let answer = Task { await model.findKinds() }
        for await _ in asked {}
        let pressed = try #require(model.choices.last)
        model.choose(pressed)
        open.finish()
        #expect(await answer.value == nil)
        #expect(await model.findKinds() == nil)
        #expect(model.choice == pressed)
    }

    @Test("without a model the word search answers alone, and a name is not a description")
    func noQuestion() async throws {
        let plain = try Self.model(choose: nil)
        plain.query = "I tune pianos"
        #expect(!plain.isReadingWords && plain.choices.count > 1)
        #expect(await plain.findKinds() == nil)

        let model = try Self.model { _, _, _ in Issue.record("asked the model"); return [] }
        model.query = "cactus"
        #expect(!model.isReadingWords)
        #expect(await model.findKinds() == nil)
        #expect(model.choice == .design("cactus"))
        // Half a name, as the owner types it.
        model.query = "nail sal"
        #expect(!model.isReadingWords)
        #expect(await model.findKinds() == nil)
        #expect(model.choice == .kind("nail-salon"))
    }

    @Test("words from Siri or Shortcuts search like typed ones, on the first step only")
    func wordsFromShortcuts() async throws {
        let model = try Self.model(choose: Self.answers("tutor-or-music-teacher"))
        model.search(for: "  ")
        #expect(model.query.isEmpty && model.choice == .blank)
        model.search(for: " I tune pianos\n")
        #expect(model.query == "I tune pianos" && model.isReadingWords)
        #expect(await model.findKinds()?.id == "tutor-or-music-teacher")
        model.showThemes()
        #expect(model.step == .theme)
        model.search(for: "A nail salon")
        #expect(model.query == "I tune pianos")
    }
}
