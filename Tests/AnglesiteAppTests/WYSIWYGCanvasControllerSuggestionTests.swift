import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// Assistant suggestions on the canvas (#2287): a suggestion never changes the page by itself,
/// and accepting it is exactly one ⌘Z step in the window's undo history.
@Suite("WYSIWYGCanvasController suggestions")
@MainActor
struct WYSIWYGCanvasControllerSuggestionTests {
    private static func imageModel(alt: String = "") -> BlockModel {
        let image = BlockNode(
            id: "img1", kind: .astro, componentName: "img",
            props: ["src": .string("/images/door.webp"), "alt": .string(alt)], slots: [:], sourceSpan: [0, 0])
        return BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["img1"], blocks: ["img1": image])
    }

    private static func makeController() -> (WYSIWYGCanvasController, UndoManager) {
        let initial = imageModel()
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager
        return (controller, undoManager)
    }

    @Test("offering a suggestion changes nothing on the page and registers no undo step")
    func offerDoesNotWrite() {
        let (controller, undoManager) = Self.makeController()
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "A red front door", isDecorative: false, in: controller.model)

        controller.offerSuggestion(suggestion)

        #expect(controller.pendingSuggestion(for: "img1") == suggestion)
        #expect(controller.model.blocks["img1"]?.props["alt"] == .string(""))
        #expect(!undoManager.canUndo)
        #expect(!controller.hasUncommittedOps)
    }

    @Test("Use Suggestion writes the text as one undo step, and ⌘Z takes it back")
    func acceptIsOneUndoStep() async {
        let (controller, undoManager) = Self.makeController()
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "A red front door", isDecorative: false, in: controller.model)
        controller.offerSuggestion(suggestion)

        let accepted = await controller.acceptSuggestion(suggestion, text: suggestion.text)

        #expect(accepted)
        #expect(controller.model.blocks["img1"]?.props["alt"] == .string("A red front door"))
        #expect(controller.pendingSuggestion(for: "img1") == nil)
        #expect(undoManager.canUndo)

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value

        #expect(controller.model.blocks["img1"]?.props["alt"] == .string(""))
        // One step: nothing left to undo once the accept is undone.
        #expect(!undoManager.canUndo)
    }

    @Test("accepting the owner's edit writes the edited text")
    func acceptEdited() async {
        let (controller, _) = Self.makeController()
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "A door", isDecorative: false, in: controller.model)
        controller.offerSuggestion(suggestion)

        await controller.acceptSuggestion(suggestion, text: "Our front door, painted red")

        #expect(controller.model.blocks["img1"]?.props["alt"] == .string("Our front door, painted red"))
    }

    @Test("accepting a decorative suggestion over an empty description adds no undo step")
    func decorativeAcceptAddsNoUndoStep() async {
        let (controller, undoManager) = Self.makeController()
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "", isDecorative: true, in: controller.model)
        controller.offerSuggestion(suggestion)

        let accepted = await controller.acceptSuggestion(suggestion, text: suggestion.text)

        #expect(accepted)
        #expect(controller.pendingSuggestion(for: "img1") == nil)
        #expect(controller.model.blocks["img1"]?.props["alt"] == .string(""))
        #expect(!undoManager.canUndo)
        #expect(!controller.hasUncommittedOps)
    }

    @Test("two accepts of the same suggestion at once send only one op")
    func doubleAcceptSendsOneOp() async {
        let (controller, undoManager) = Self.makeController()
        var appliedOps: [Op] = []
        controller.addOpAppliedListener { op, _, _ in appliedOps.append(op) }
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "A red front door", isDecorative: false, in: controller.model)
        controller.offerSuggestion(suggestion)

        async let first = controller.acceptSuggestion(suggestion, text: suggestion.text)
        async let second = controller.acceptSuggestion(suggestion, text: suggestion.text)
        let results = await [first, second]

        #expect(results.filter { $0 }.count == 1)
        #expect(appliedOps.count == 1)
        #expect(controller.acceptingSuggestionIds.isEmpty)
        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(!undoManager.canUndo)
    }

    @Test("Dismiss removes the suggestion without changing the page")
    func dismiss() {
        let (controller, undoManager) = Self.makeController()
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "A door", isDecorative: false, in: controller.model)
        controller.offerSuggestion(suggestion)

        controller.dismissSuggestion(suggestion)

        #expect(controller.pendingSuggestion(for: "img1") == nil)
        #expect(controller.model.blocks["img1"]?.props["alt"] == .string(""))
        #expect(!undoManager.canUndo)
    }

    @Test("a description the owner writes first makes the suggestion go away")
    func ownerEditSupersedesSuggestion() async {
        let (controller, _) = Self.makeController()
        let suggestion = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "A door", isDecorative: false, in: controller.model)
        controller.offerSuggestion(suggestion)

        _ = await controller.submit(.setProp(blockId: "img1", propName: "alt", value: .string("My door"), previousValue: .string("")))

        #expect(controller.pendingSuggestion(for: "img1") == nil)
        #expect(controller.suggestions.isEmpty)
    }

    @Test("a suggestion made against an older version of the block is not offered")
    func staleOfferIgnored() async {
        let (controller, _) = Self.makeController()
        let stale = AssistantSuggestion.imageDescription(
            blockId: "img1", altText: "A door", isDecorative: false, in: controller.model)
        _ = await controller.submit(.setProp(blockId: "img1", propName: "alt", value: .string("My door"), previousValue: .string("")))

        controller.offerSuggestion(stale)

        #expect(controller.pendingSuggestion(for: "img1") == nil)
    }
}
