import Foundation
import Testing
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// What the block editor asks of the app around it and of the web view, which is different on each system.
@Suite("Block editor and the app around it")
@MainActor
struct WYSIWYGShellTests {
    private let shell = FakeWYSIWYGShell()
    private let page = FakeWYSIWYGPage()

    private func node(_ id: String, _ tag: String = "p", slots: [String: [BlockId]] = [:]) -> BlockNode {
        BlockNode(
            id: id, kind: slots.isEmpty ? .text : .element, componentName: tag, props: [:], slots: slots, sourceSpan: [0, 0],
            richText: slots.isEmpty ? [RichTextRun(kind: .text, text: "Text \(id)")] : nil)
    }

    private func makeController() -> WYSIWYGCanvasController {
        let model = BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["a", "b", "c"],
            blocks: ["a": node("a"), "b": node("b", "div", slots: ["main": ["b1", "b2"]]), "c": node("c"),
                     "b1": node("b1"), "b2": node("b2")])
        let controller = WYSIWYGCanvasController(
            initialModel: model, transport: StubWYSIWYGHostTransport(model: model), shell: shell)
        controller.page = page
        return controller
    }

    @Test("Cut puts the block, its HTML and its text on the pasteboard, and Paste puts it after the selected block")
    func cutAndPaste() async {
        let controller = makeController()
        let pasteboard = FakeWYSIWYGPasteboard()
        controller.siteID = "site-a"
        #expect(!controller.canPasteBlock(from: pasteboard))

        controller.selectedBlockId = "a"
        await controller.cutSelectedBlock(to: pasteboard)
        #expect(controller.model.rootIds == ["b", "c"])
        #expect(pasteboard.plainText == "Text a")
        #expect(pasteboard.html?.contains("Text a") == true)

        controller.selectedBlockId = "b1"
        await controller.pasteBlock(from: pasteboard)
        let slot = controller.model.blocks["b"]?.slots["main"] ?? []
        #expect(slot.count == 3)
        #expect(controller.selectedBlockId == slot[1])
        #expect(shell.news == [.pasted(newIndex: 1, siblingCount: 3)])

        controller.siteID = "site-b"
        #expect(!controller.canPasteBlock(from: pasteboard), "a block of another site")
    }

    @Test("Cut, Paste and an ordinary edit are undo steps with their own names, and Redo does them again")
    func undoNames() async {
        let controller = makeController()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager
        let pasteboard = FakeWYSIWYGPasteboard()

        controller.selectedBlockId = "a"
        await controller.cutSelectedBlock(to: pasteboard)
        #expect(undoManager.undoActionName == "Cut")
        await controller.pasteBlock(from: pasteboard)
        #expect(undoManager.undoActionName == "Paste")
        await controller.moveSelectedBlock(.up)
        #expect(undoManager.undoActionName == "Edit")

        for _ in 0..<3 {
            undoManager.undo()
            await controller.undoCoordinator.pendingPerform?.value
        }
        #expect(controller.model.rootIds.count == 3)
        #expect(!undoManager.canUndo)
        #expect(undoManager.redoActionName == "Cut")

        undoManager.redo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.rootIds == ["b", "c"])
        #expect(undoManager.undoActionName == "Cut")
    }

    @Test("a move selects the block on the page too, and the screen reader says its new place")
    func move() async {
        let controller = makeController()
        controller.selectedBlockId = "a"
        await controller.moveSelectedBlock(.down)
        #expect(shell.news == [.moved(.down, newIndex: 1, siblingCount: 3)])
        #expect(page.scripts.last == #"window.__anglesiteWysiwygEngine?.selection.select("a")"#)
    }

    @Test("Find says when the page doesn't have the words, with a sound only when the bar is closed")
    func find() {
        let controller = makeController()
        controller.find()
        #expect(controller.isFindBarPresented)
        #expect(page.searches.isEmpty)

        page.hasMatch = false
        controller.findQuery = "bridge"
        controller.find()
        #expect(controller.findFoundNothing)
        #expect(shell.calls.isEmpty)

        controller.isFindBarPresented = false
        controller.find(backwards: true)
        #expect(page.searches == ["bridge", "bridge"])
        #expect(shell.calls == [.beep])
        #expect(shell.news == [.notFound(query: "bridge"), .notFound(query: "bridge")])
    }

    @Test("the engine starts with the shell's words, and the panels close first")
    func mount() throws {
        let controller = makeController()
        controller.mountEngine()
        #expect(shell.calls == [.closeSlashMenu, .closeTextBar])
        let script = try #require(page.scripts.first)
        #expect(script.hasPrefix("window.__anglesiteWysiwygMount?.mount("))
        #expect(script.contains(#""selectionToolbar.accept":"Use""#))
        #expect(script.contains("\"\(WYSIWYGBlockPalette.formComponent)\":\"Form\""))
    }

    @Test("the / list gets the blocks that the page got, and closes when the page is gone")
    func slashMenu() {
        let controller = makeController()
        let update = WYSIWYGSlashMenu.Update(revision: 1, state: nil)
        controller.updateSlashMenu(update)
        #expect(shell.calls == [.slashMenu(["p", "h2", "img"])])
        controller.page = nil
        controller.updateSlashMenu(update)
        #expect(shell.calls.last == .closeSlashMenu)
    }

    @Test("Add Link and a phrase value close the bar over the text and ask over the page")
    func askOverText() {
        let controller = makeController()
        controller.presentLinkEditor()
        controller.presentValueEditor(.time)
        #expect(shell.calls == [.closeTextBar, .askForLink, .closeTextBar, .askForValue(.time)])
    }

    @Test("a new formula with no text being edited is a new paragraph, and Cancel changes nothing")
    func equation() async {
        let controller = makeController()
        var markup: [String?] = []
        controller.addOpAppliedListener { op, _, _ in
            if case .insertBlock(_, _, _, _, let block) = op { markup.append(block.markup) }
        }
        await controller.editEquation()
        #expect(controller.model.version == "v0")

        shell.formula = "x^2"
        await controller.editEquation()
        #expect(page.focusCount == 2)
        #expect(controller.model.rootIds.count == 4)
        #expect(controller.selectedBlockId == controller.model.rootIds.last)
        #expect(markup == ["<p>x^2</p>"])
    }

    @Test("a command that the page can't do makes a sound")
    func beeps() async {
        let controller = makeController()
        page.reply = false
        // The command doesn't say when it ends, so the sound does.
        await withCheckedContinuation { beeped in
            shell.onBeep = { beeped.resume() }
            controller.selectParent()
        }
        #expect(shell.calls == [.beep])
        #expect(page.calls.map(\.world) == [.page])
    }

    @Test("a refused insert has the shell's words, which the screen reader says")
    func refusedInsert() async {
        let controller = makeController()
        controller.forceTargetVersion = "stale"
        await controller.insertBlock(.paragraph, logCenter: LogCenter())
        #expect(controller.dropFailure?.summary == "refused: version-mismatch")
        #expect(shell.news == [.failure("refused: version-mismatch")])
    }
}
