import Testing
import AppKit
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// Move Up / Move Down and keyboard palette insert (#2293): the non-drag alternatives WCAG 2.2
/// SC 2.5.7 asks for, on the page canvas and in the Component Editor outline.
@Suite("Block and outline Move Up / Move Down (#2293)")
@MainActor
struct BlockMoveTests {
    // MARK: - Page canvas

    private func block(_ id: String, slots: [String: [BlockId]] = [:]) -> BlockNode {
        BlockNode(id: id, kind: slots.isEmpty ? .text : .astro, componentName: slots.isEmpty ? "p" : "Container",
                  props: [:], slots: slots, sourceSpan: [0, 0])
    }

    /// Root: [a, b, c]; b holds [b1, b2] in its "main" slot.
    private func controller() -> WYSIWYGCanvasController {
        let initial = BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["a", "b", "c"],
            blocks: ["a": block("a"), "b": block("b", slots: ["main": ["b1", "b2"]]), "c": block("c"),
                     "b1": block("b1"), "b2": block("b2")])
        return WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
    }

    @Test("Move Down swaps a root block with its next sibling and keeps it selected")
    func canvasMoveDown() async {
        let controller = controller()
        controller.selectedBlockId = "a"

        await controller.moveSelectedBlock(.down)

        #expect(controller.model.rootIds == ["b", "a", "c"])
        #expect(controller.selectedBlockId == "a")
    }

    @Test("Move Up moves a nested block within its own parent slot")
    func canvasMoveUpNested() async {
        let controller = controller()
        controller.selectedBlockId = "b2"

        await controller.moveSelectedBlock(.up)

        #expect(controller.model.blocks["b"]?.slots["main"] == ["b2", "b1"])
        #expect(controller.model.rootIds == ["a", "b", "c"])
        #expect(controller.selectedBlockId == "b2")
    }

    @Test("the first block can't move up and the last can't move down")
    func canvasEdges() async {
        let controller = controller()
        controller.selectedBlockId = "a"
        #expect(!controller.canMoveSelectedBlock(.up))
        #expect(controller.canMoveSelectedBlock(.down))

        controller.selectedBlockId = "b2"
        #expect(!controller.canMoveSelectedBlock(.down))

        controller.selectedBlockId = nil
        #expect(!controller.canMoveSelectedBlock(.up))

        controller.selectedBlockId = "a"
        await controller.moveSelectedBlock(.up)
        #expect(controller.model.rootIds == ["a", "b", "c"])
        #expect(controller.model.version == "v0")
    }

    @Test("Move Down is undoable like a drag")
    func canvasMoveUndoes() async {
        let controller = controller()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager
        controller.selectedBlockId = "a"

        await controller.moveSelectedBlock(.down)
        #expect(controller.model.rootIds == ["b", "a", "c"])
        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value

        #expect(controller.model.rootIds == ["a", "b", "c"])
    }

    @Test("the block context menu has Move Up / Move Down, disabled at the edges")
    func contextMenuItems() {
        let controller = controller()

        let first = WYSIWYGBlockContextMenu.build(for: "a", controller: controller)
        let up = first.items.first { $0.title == "Move Up" }
        let down = first.items.first { $0.title == "Move Down" }
        #expect(up?.isEnabled == false)
        #expect(down?.isEnabled == true)

        let last = WYSIWYGBlockContextMenu.build(for: "c", controller: controller)
        #expect(last.items.first { $0.title == "Move Down" }?.isEnabled == false)
    }

    @Test("choosing Move Down in the context menu selects the target block first")
    func contextMenuSelectsTarget() {
        let controller = controller()
        controller.selectedBlockId = nil

        let menu = WYSIWYGBlockContextMenu.build(for: "a", controller: controller)
        let item = menu.items.first { $0.title == "Move Down" }
        _ = item?.target?.perform(item?.action, with: item)

        #expect(controller.selectedBlockId == "a")
    }

    @Test("the announcement names the direction and the new place, counted from 1")
    func announcementText() {
        #expect(BlockMoveAnnouncement.text(direction: .up, newIndex: 0, siblingCount: 3) == "Moved up. Position 1 of 3.")
        #expect(BlockMoveAnnouncement.text(direction: .down, newIndex: 2, siblingCount: 3) == "Moved down. Position 3 of 3.")
    }

    // MARK: - Component Editor outline

    final class RecordingRouter: EditRouter {
        var lastMessage: EditMessage?
        func apply(_ message: EditMessage) async -> EditReply {
            lastMessage = message
            return EditReply(id: "x", status: .applied, message: nil)
        }
    }

    /// Fixture: n0 → [n1 section → [n2 p, n3 span], n4 aside, n5 Badge].
    private func loadedModel(router: EditRouter) async -> ComponentEditorModel {
        let json = ComponentEditorModelDraftStateTests.fixtureJSON
        let client = ComponentModelClient(toolCaller: { _, _ in
            MCPClient.ToolCallResult(content: [.init(type: "text", text: json)], isError: false)
        })
        let context = ComponentEditorContext(
            baseURL: nil, modelClient: client,
            sourceRoot: URL(fileURLWithPath: "/tmp/anglesite-blockmove-tests-\(UUID().uuidString)"),
            editRouter: router)
        let file = FileRef(url: URL(fileURLWithPath: "/tmp/site/src/components/Card.astro"), group: .components, name: "Card.astro")
        let model = ComponentEditorModel(file: file, context: context)
        await model.load()
        return model
    }

    private func payload(_ message: EditMessage?) -> [String: JSONValue]? {
        guard case .object(let obj)? = message?.component else { return nil }
        return obj
    }

    @Test("outline Move Down sends move-node to the next place under the same parent")
    func outlineMoveDown() async throws {
        let router = RecordingRouter()
        let model = await loadedModel(router: router)

        let applied = await model.moveNode("n2", .down)

        #expect(applied)
        #expect(router.lastMessage?.op == EditMessage.Op.moveNode)
        let obj = try #require(payload(router.lastMessage))
        #expect(obj["nodeId"] == .string("n2"))
        #expect(obj["newParentId"] == .string("n1"))
        #expect(obj["newIndex"] == .int(1))
        // Ids are positional, so the moved node is reselected by its new place (n1's child 1).
        #expect(model.selectedNodeID == "n3")
    }

    @Test("outline Move Up at the first place sends nothing and is disabled")
    func outlineEdge() async {
        let router = RecordingRouter()
        let model = await loadedModel(router: router)

        #expect(!model.canMoveNode("n1", .up))
        #expect(model.canMoveNode("n1", .down))
        #expect(!model.canMoveNode("n5", .down))
        #expect(!model.canMoveNode(nil, .down))

        let applied = await model.moveNode("n1", .up)
        #expect(!applied)
        #expect(router.lastMessage == nil)
    }

    @Test("a palette tile inserts after the selected node, or at the end with no selection")
    func paletteInsert() async throws {
        let router = RecordingRouter()
        let model = await loadedModel(router: router)

        model.selectedNodeID = "n2"
        await model.insertFromPalette(.element(tag: "h2"))
        var obj = try #require(payload(router.lastMessage))
        #expect(router.lastMessage?.op == EditMessage.Op.insertNode)
        #expect(obj["parentId"] == .string("n1"))
        #expect(obj["index"] == .int(1))

        model.selectedNodeID = nil
        await model.insertFromPalette(.element(tag: "h2"))
        obj = try #require(payload(router.lastMessage))
        #expect(obj["parentId"] == .string("n0"))
        #expect(obj["index"] == .int(3))
    }
}
