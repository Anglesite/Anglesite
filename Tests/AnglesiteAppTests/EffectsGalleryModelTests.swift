import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// The gallery's "Closest matches" fallback (#2171): when it asks, and what a late answer does.
@Suite("Effects gallery closest matches (#2171)")
@MainActor
struct EffectsGalleryModelTests {
    private func makeModel() -> EffectsGalleryModel {
        EffectsGalleryModel(catalog: EffectCatalog(entries: ["Glow", "Blob"].map {
            EffectCatalogEntry(
                component: $0, title: $0, ownerDescription: "d", category: .generativeArt, keyProps: [:], snippet: "s")
        }))
    }

    @Test("shows and selects the closest match when search finds nothing")
    func fallsBack() async {
        let model = makeModel()
        model.query = "squishy"
        model.queryDidChange()
        await model.findClosestMatches(using: EffectClosestMatcher(choose: { _, _, _ in ["Blob"] }))
        #expect(model.closestMatches.map(\.component) == ["Blob"])
        #expect(model.selectedComponent == "Blob")
        #expect(!model.isFindingClosestMatches)
    }

    @Test("never asks when search has results, or before there is enough text", arguments: ["glow", "", "zq"])
    func doesNotAsk(query: String) async {
        let model = makeModel()
        model.query = query
        model.queryDidChange()
        await model.findClosestMatches(using: EffectClosestMatcher(choose: { _, options, _ in
            Issue.record("asked the model")
            return options
        }))
        #expect(model.closestMatches.isEmpty)
    }

    @Test("an answer for text the owner has since changed is dropped")
    func lateAnswerIsDropped() async {
        let model = makeModel()
        model.query = "squishy"
        await model.findClosestMatches(using: EffectClosestMatcher(choose: { _, _, _ in
            await MainActor.run {
                model.query = "squishy thing"
                model.queryDidChange()
            }
            return ["Blob"]
        }))
        #expect(model.closestMatches.isEmpty)
    }

    @Test("a cancelled request is dropped even when the text is the same again")
    func cancelledAnswerIsDropped() async {
        let model = makeModel()
        model.query = "squishy"
        await Task {
            await model.findClosestMatches(using: EffectClosestMatcher(choose: { _, _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return ["Blob"]
            }))
        }.value
        #expect(model.closestMatches.isEmpty)
    }

    @Test("typing on clears the matches")
    func typingClears() async {
        let model = makeModel()
        model.query = "squishy"
        await model.findClosestMatches(using: EffectClosestMatcher(choose: { _, _, _ in ["Blob"] }))
        model.query = "squishy thing"
        model.queryDidChange()
        #expect(model.closestMatches.isEmpty)
    }
}
