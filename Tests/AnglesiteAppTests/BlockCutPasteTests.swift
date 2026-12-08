import Testing
import AppKit
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// Block Cut / Paste on the page canvas (#2316): the keyboard way to move a block far, or into
/// another container, without a drag (WCAG 2.2 SC 2.5.7).
@Suite("Canvas block Cut / Paste (#2316)")
@MainActor
struct BlockCutPasteTests {
    private func block(_ id: String, slots: [String: [BlockId]] = [:]) -> BlockNode {
        BlockNode(id: id, kind: slots.isEmpty ? .text : .astro, componentName: slots.isEmpty ? "p" : "Container",
                  props: [:], slots: slots, sourceSpan: [0, 0],
                  richText: slots.isEmpty ? [RichTextRun(kind: .text, text: "Text \(id)")] : nil)
    }

    /// Root: [a, b, c]; b holds [b1, b2] in its "main" slot.
    private func initialModel() -> BlockModel {
        BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["a", "b", "c"],
            blocks: ["a": block("a"), "b": block("b", slots: ["main": ["b1", "b2"]]), "c": block("c"),
                     "b1": block("b1"), "b2": block("b2")])
    }

    private func controller(siteID: String? = "site-a") -> WYSIWYGCanvasController {
        let initial = initialModel()
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        controller.siteID = siteID
        return controller
    }

    private let blockType = NSPasteboard.PasteboardType(WYSIWYGBlockClipboardPayload.pasteboardType)

    @Test("Cut removes the block, clears the selection, and writes text, HTML and the block")
    func cutWritesPasteboard() async throws {
        let controller = controller()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.selectedBlockId = "a"

        await controller.cutSelectedBlock(pasteboard: pasteboard)

        #expect(controller.model.rootIds == ["b", "c"])
        #expect(controller.selectedBlockId == nil)
        #expect(pasteboard.string(forType: .string) == "Text a")
        #expect(pasteboard.data(forType: .html) != nil)
        let payload = try #require(pasteboard.data(forType: blockType).flatMap(WYSIWYGBlockClipboardPayload.decode))
        #expect(payload.siteID == "site-a")
        #expect(payload.content.componentName == "p")
    }

    @Test("Paste puts the block after the selection, in the same slot, and selects it")
    func pasteAfterSelectionNested() async {
        let controller = controller()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.selectedBlockId = "a"
        await controller.cutSelectedBlock(pasteboard: pasteboard)

        controller.selectedBlockId = "b1"
        #expect(controller.canPasteBlock(pasteboard: pasteboard))
        await controller.pasteBlock(pasteboard: pasteboard)

        let slot = controller.model.blocks["b"]?.slots["main"] ?? []
        #expect(slot.count == 3)
        #expect(slot.first == "b1")
        #expect(slot.last == "b2")
        #expect(controller.selectedBlockId == slot[1])
        #expect(controller.model.blocks[slot[1]]?.richText == [RichTextRun(kind: .text, text: "Text a")])
    }

    @Test("with no selection, Paste puts the block at the end of the page")
    func pasteAtEnd() async {
        let controller = controller()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.selectedBlockId = "a"
        await controller.cutSelectedBlock(pasteboard: pasteboard)

        controller.selectedBlockId = nil
        await controller.pasteBlock(pasteboard: pasteboard)

        #expect(controller.model.rootIds.count == 3)
        #expect(Array(controller.model.rootIds.prefix(2)) == ["b", "c"])
        #expect(controller.selectedBlockId == controller.model.rootIds.last)
    }

    @Test("Paste refuses a block cut from another site, and an empty pasteboard")
    func pasteIsSiteScoped() async throws {
        let source = controller(siteID: "site-a")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        source.selectedBlockId = "a"
        await source.cutSelectedBlock(pasteboard: pasteboard)

        let other = controller(siteID: "site-b")
        #expect(!other.canPasteBlock(pasteboard: pasteboard))
        await other.pasteBlock(pasteboard: pasteboard)
        #expect(other.model.rootIds == ["a", "b", "c"])
        #expect(other.model.version == "v0")

        let empty = NSPasteboard.withUniqueName()
        defer { empty.releaseGlobally() }
        #expect(!other.canPasteBlock(pasteboard: empty))
    }

    @Test("Cut and Paste are undo steps named Cut and Paste")
    func undoNames() async {
        let controller = controller()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        controller.selectedBlockId = "a"
        await controller.cutSelectedBlock(pasteboard: pasteboard)
        #expect(undoManager.undoActionName == "Cut")

        await controller.pasteBlock(pasteboard: pasteboard)
        #expect(undoManager.undoActionName == "Paste")

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.rootIds == ["b", "c"])
        #expect(undoManager.undoActionName == "Cut")

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.rootIds.count == 3)
    }

    @Test("an ordinary op keeps the Edit undo name")
    func otherOpsStayEdit() async {
        let controller = controller()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        controller.undoCoordinator.undoManager = undoManager
        controller.selectedBlockId = "a"

        await controller.moveSelectedBlock(.down)

        #expect(undoManager.undoActionName == "Edit")
    }

    /// Wraps the stub transport and holds each op until the test releases it.
    actor GatedTransport: WYSIWYGHostTransport {
        let inner: StubWYSIWYGHostTransport
        private(set) var sent = 0
        private var gate: CheckedContinuation<Void, Never>?
        private var arrived: CheckedContinuation<Void, Never>?
        init(model: BlockModel) { inner = StubWYSIWYGHostTransport(model: model) }
        func waitForArrival() async {
            if gate != nil { return }
            await withCheckedContinuation { arrived = $0 }
        }
        func release() { gate?.resume(); gate = nil }
        func sendOp(_ envelope: OpEnvelope) async -> OpResult {
            sent += 1
            await withCheckedContinuation { continuation in
                gate = continuation
                arrived?.resume(); arrived = nil
            }
            return await inner.sendOp(envelope)
        }
        func onModelUpdate(_ listener: @escaping @Sendable (BlockModel) -> Void) async -> () -> Void {
            await inner.onModelUpdate(listener)
        }
    }

    @Test("a second Cut while one is in flight is dropped, and Cut disables")
    func cutInFlightGuard() async {
        let initial = initialModel()
        let transport = GatedTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.selectedBlockId = "a"

        let first = Task { await controller.cutSelectedBlock(pasteboard: pasteboard) }
        await transport.waitForArrival()
        #expect(controller.isTransferringBlock)
        #expect(!controller.canCutSelectedBlock)

        await controller.cutSelectedBlock(pasteboard: pasteboard)

        await transport.release()
        await first.value
        #expect(await transport.sent == 1)
        #expect(controller.model.rootIds == ["b", "c"])
        #expect(!controller.isTransferringBlock)
    }

    @Test("the block context menu starts with Cut, Copy, Paste")
    func contextMenuItems() {
        let controller = controller()
        let menu = WYSIWYGBlockContextMenu.build(for: "a", controller: controller)
        #expect(menu.items.prefix(3).map(\.title) == ["Cut", "Copy", "Paste"])
        #expect(menu.items[0].isEnabled)
        #expect(menu.items[2].isEnabled == controller.canPasteBlock())
        #expect(menu.items[3].isSeparatorItem)
    }

    @Test("the paste announcement gives the new place, counted from 1")
    func announcementText() {
        #expect(BlockMoveAnnouncement.pastedText(newIndex: 1, siblingCount: 3) == "Pasted. Position 2 of 3.")
    }
}
