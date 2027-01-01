import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("The Drawing sheet")
@MainActor
struct DrawingSheetTests {
    /// What the sheet gave at its end. An empty list while it is open.
    private final class Results {
        var all: [DrawingSheetModel.Result?] = []
    }

    private func sheet(_ svg: String? = nil, results: Results = Results()) throws -> DrawingSheetModel {
        let drawing = try svg.map { SVGDrawing(try SVGDocument(source: $0)) }
        return DrawingSheetModel(drawing, theme: .standard) { results.all.append($0) }
    }

    @Test("a new drawing goes to the page one time, and only with a description")
    func insert() throws {
        let results = Results()
        let model = try sheet(results: results)
        #expect(model.isNew)
        model.insert(.rectangle)
        #expect(model.selectionText == "Rectangle, 1 of 1")
        model.finish()
        #expect(results.all.isEmpty)
        model.edit { $0.setDescription("A stand") }
        model.finish()
        model.finish()
        #expect(results.all.count == 1)
        let result = try #require(results.all[0])
        #expect(result.description == "A stand" && !result.isDecorative)
        #expect(result.drawing.parts.map(\.kind) == [.rectangle])
        #expect(result.drawing.svg.contains("<desc>A stand</desc>"))
    }

    @Test("Cancel asks only when there is work to lose")
    func cancel() throws {
        let results = Results()
        let model = try sheet("<svg viewBox='0 0 9 9'><circle r='4'/></svg>", results: results)
        #expect(!model.isNew)
        model.edit { $0.selectAll() }
        model.delete()
        model.cancel()
        #expect(results.all.isEmpty && model.isAskingToDiscard)
        model.discard()
        #expect(results.all == [nil])

        let same = Results()
        try sheet("<svg viewBox='0 0 9 9'><desc>A dot</desc><circle r='4'/></svg>", results: same).finish()
        #expect(same.all == [nil])
    }

    @Test("a new text asks for its words, and another part doesn't")
    func words() throws {
        let model = try sheet()
        model.insert(.ellipse)
        #expect(!model.editWords())
        #expect(model.wordsRequest == 0)
        model.insert(.words)
        #expect(model.wordsRequest == 1)
        model.edit { $0.setWords("Open") }
        #expect(model.selectionText == "Text, Open, 2 of 2")
        #expect(model.editWords())
    }

    @Test("Tab goes through the parts, and then out of the drawing")
    func tab() throws {
        let model = try sheet("<svg viewBox='0 0 9 9'><circle r='4'/><rect/></svg>")
        #expect(model.selectNext(1))
        #expect(model.editor.onlyPart?.kind == .circle)
        #expect(model.selectNext(1))
        #expect(!model.selectNext(1))
        #expect(model.editor.onlyPart?.kind == .rectangle)
    }

    @Test("a locked part says so, and keeps its words")
    func locked() throws {
        let model = try sheet("<svg viewBox='0 0 9 9'><text>Open</text></svg>")
        model.edit { $0.selectAll() }
        model.setLocked(true)
        #expect(model.selectionText == "Text, Open, 1 of 1, Locked")
        #expect(!model.editWords())
        model.setLocked(false)
        #expect(model.editWords())
    }

    @Test("the browser's boxes go to their parts")
    func boxes() throws {
        let model = try sheet("<svg viewBox='0 0 9 9'><circle r='4'/></svg>")
        let id = model.editor.drawing.parts[0].id
        model.measured([String(id): [1, 2, 3, 4], "x": [1, 2, 3, 4], "7": [1]])
        #expect(model.editor.boxes == [id: CGRect(x: 1, y: 2, width: 3, height: 4)])
    }

    @Test("a changed drawing is a new file on the page, and Undo brings the old one back in one step")
    func changeOnThePage() async throws {
        let old: [String: PropValue] = ["src": .string("/images/old.svg"), "description": .string("A stand"), "caption": .string("Ours")]
        let (controller, id) = WYSIWYGInspectorModelTests.makeController(componentName: "Drawing", props: old)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager

        var drawing = SVGDrawing(try SVGDocument(source: "<svg viewBox='0 0 9 9'><circle r='4'/></svg>"))
        drawing.description = "Two stands"
        let change = await controller.show(
            SiteDrawing(assetPath: "/images/new.svg", description: "Two stands", removed: []),
            as: .init(drawing: drawing, isDecorative: false), in: try #require(controller.model.blocks[id]))
        guard case .applied = change else {
            Issue.record("\(change)")
            return
        }
        let props = try #require(controller.model.blocks[id]?.props)
        #expect(props["src"] == .string("/images/new.svg") && props["description"] == .string("Two stands"))
        #expect(props["caption"] == .string("Ours"))
        #expect(undoManager.undoActionName == "Change Drawing")

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.blocks[id]?.props["src"] == .string("/images/old.svg"))
        #expect(controller.model.blocks[id]?.props["description"] == .string("A stand"))
        #expect(!undoManager.canUndo)
    }
}
