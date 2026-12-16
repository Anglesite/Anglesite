import Foundation
import Testing
@testable import AnglesiteCore

@Suite("AssistantSuggestion")
struct AssistantSuggestionTests {
    private func model(alt: PropValue? = .string(""), version: String = "v1") -> BlockModel {
        var props: [String: PropValue] = ["src": .string("/images/hero.webp")]
        if let alt { props["alt"] = alt }
        let image = BlockNode(id: "img1", kind: .astro, componentName: "img", props: props, slots: [:], sourceSpan: [0, 0])
        return BlockModel(path: "src/pages/index.astro", version: version, rootIds: ["img1"], blocks: ["img1": image])
    }

    @Test("accepting writes exactly one setProp op on alt, with the old value as its inverse")
    func acceptIsOneOp() {
        let current = model()
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "  A red door on a craftsman porch ", isDecorative: false, in: current)

        let op = suggestion.acceptOp(text: suggestion.text, in: current)

        #expect(op == .setProp(blockId: "img1", propName: "alt", value: .string("A red door on a craftsman porch"), previousValue: .string("")))
    }

    @Test("accepting the owner's edit writes the edited text, not the suggestion")
    func acceptEditedText() {
        let current = model()
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A door", isDecorative: false, in: current)

        let op = suggestion.acceptOp(text: "The front door, painted red in 2024", in: current)

        #expect(op == .setProp(blockId: "img1", propName: "alt", value: .string("The front door, painted red in 2024"), previousValue: .string("")))
    }

    @Test("a decorative suggestion is empty, and accepting it over an empty alt changes nothing")
    func decorativeOverEmptyAltIsNoOp() {
        let current = model()
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "ignored", isDecorative: true, in: current)

        #expect(suggestion.text.isEmpty)
        #expect(suggestion.isDecorative)
        #expect(suggestion.acceptOp(text: suggestion.text, in: current) == nil)
    }

    @Test("an image with no alt prop gets null as the inverse value")
    func missingAltUsesNullBaseline() {
        let current = model(alt: nil)
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: current)

        #expect(suggestion.acceptOp(text: "A cat", in: current) == .setProp(blockId: "img1", propName: "alt", value: .string("A cat"), previousValue: .null))
    }

    @Test("the suggestion goes out of date when the owner writes their own description first")
    func staleAfterOwnerEdit() {
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: model())
        let edited = model(alt: .string("My cat, Pixel"), version: "v2")

        #expect(!suggestion.isCurrent(in: edited))
        #expect(suggestion.acceptOp(text: "A cat", in: edited) == nil)
    }

    @Test("the suggestion goes out of date when its block is deleted")
    func staleAfterDelete() {
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: model())
        let empty = BlockModel(path: "src/pages/index.astro", version: "v2", rootIds: [], blocks: [:])

        #expect(!suggestion.isCurrent(in: empty))
    }

    @Test("the suggestion goes out of date when its block id now holds a different image")
    func staleWhenIdHoldsDifferentImage() {
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: model())
        let other = BlockNode(
            id: "img1", kind: .astro, componentName: "img",
            props: ["src": .string("/images/other.webp"), "alt": .string("")], slots: [:], sourceSpan: [0, 0])
        let renumbered = BlockModel(path: "src/pages/index.astro", version: "v2", rootIds: ["img1"], blocks: ["img1": other])

        #expect(!suggestion.isCurrent(in: renumbered))
        #expect(suggestion.acceptOp(text: "A cat", in: renumbered) == nil)
    }

    @Test("the suggestion goes out of date when its block id now holds a different kind of block")
    func staleWhenIdHoldsDifferentKind() {
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: model())
        let paragraph = BlockNode(
            id: "img1", kind: .text, componentName: "p",
            props: ["src": .string("/images/hero.webp"), "alt": .string("")], slots: [:], sourceSpan: [0, 0])
        let renumbered = BlockModel(path: "src/pages/index.astro", version: "v2", rootIds: ["img1"], blocks: ["img1": paragraph])

        #expect(!suggestion.isCurrent(in: renumbered))
    }

    @Test("a suggestion made for a block that does not exist never applies")
    func missingBlockNeverApplies() {
        let empty = BlockModel(path: "src/pages/index.astro", version: "v1", rootIds: [], blocks: [:])
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: empty)

        // Even when a block with that id and no alt prop shows up later.
        #expect(!suggestion.isCurrent(in: model(alt: nil)))
    }

    @Test("the queue keeps one suggestion per block and hides out-of-date ones")
    func queue() {
        let current = model()
        var queue = AssistantSuggestionQueue()
        let first = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: current)
        let second = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A grey cat", isDecorative: false, in: current)

        queue.offer(first)
        queue.offer(second)
        #expect(queue.suggestion(for: "img1", in: current) == second)

        // Removing an id that was already replaced leaves the newer one in place.
        queue.remove(id: first.id)
        #expect(queue.suggestion(for: "img1", in: current) == second)

        let edited = model(alt: .string("Pixel"), version: "v2")
        #expect(queue.suggestion(for: "img1", in: edited) == nil)
        queue.prune(against: edited)
        #expect(queue.isEmpty)
    }

    @Test("dismissing removes the suggestion")
    func dismiss() {
        let current = model()
        var queue = AssistantSuggestionQueue()
        let suggestion = AssistantSuggestion.imageDescription(blockId: "img1", altText: "A cat", isDecorative: false, in: current)
        queue.offer(suggestion)
        queue.remove(id: suggestion.id)
        #expect(queue.suggestion(for: "img1", in: current) == nil)
    }
}
