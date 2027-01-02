import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Use the drawing sheet")
struct DrawingEditorTests {
    private static let start = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 400">"#

    /// An editor in which each part that `boxes` names is measured.
    private func editor(_ content: String = "", boxes: [CGRect] = []) throws -> DrawingEditor {
        var editor = DrawingEditor(SVGDrawing(try SVGDocument(source: Self.start + content + "</svg>")), theme: .standard, newWords: "Text")
        for (part, box) in zip(editor.drawing.parts, boxes) { editor.boxes[part.id] = box }
        return editor
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    private func drag(_ editor: inout DrawingEditor, on target: DrawingEditor.Target = .nothing, _ points: CGPoint..., keys: DrawingEditor.Keys = []) {
        editor.press(at: points[0], on: target)
        for point in points.dropFirst() { editor.move(to: point, keys: keys) }
        editor.release(keys: keys)
    }

    private let box = #"<rect x="10" y="20" width="100" height="50"/>"#

    // MARK: - Tools

    @Test("A tool makes a part on the grid, selects it, and gives the place to Select", arguments: [
        (DrawingEditor.Tool.rectangle, SVGDrawing.Kind.rectangle, #"x="100" y="50" width="200" height="100""#),
        (.ellipse, .ellipse, #"cx="200" cy="100" rx="100" ry="50""#),
        (.line, .line, #"x1="100" y1="50" x2="300" y2="150""#),
        (.arrow, .arrow, "M100 50L300 150"),
    ])
    func make(tool: DrawingEditor.Tool, kind: SVGDrawing.Kind, numbers: String) throws {
        var editor = try editor()
        editor.tool = tool
        drag(&editor, point(101, 49), point(200, 90), point(298, 152))
        #expect(editor.onlyPart?.kind == kind)
        #expect(editor.drawing.svg.contains(numbers))
        #expect(editor.tool == .select)
        #expect(editor.sketch == nil)
        editor.undo()
        #expect(editor.drawing.parts.isEmpty)
        #expect(!editor.canUndo)
    }

    @Test("Shift makes a square and a level line, and Command leaves the grid")
    func keys() throws {
        var editor = try editor()
        editor.tool = .rectangle
        drag(&editor, point(300, 200), point(200, 180), keys: .shift)
        #expect(editor.drawing.svg.contains(#"x="200" y="100" width="100" height="100""#))
        editor.tool = .line
        drag(&editor, point(100, 100), point(200, 110), keys: .shift)
        #expect(editor.drawing.svg.contains(#"y1="100" x2="200.5" y2="100""#))
        editor.tool = .ellipse
        drag(&editor, point(1, 1), point(21, 31), keys: .command)
        #expect(editor.drawing.svg.contains(#"cx="11" cy="16" rx="10" ry="15""#))
    }

    @Test("While the pointer is down, there is a sketch and no change")
    func sketch() throws {
        var editor = try editor()
        editor.tool = .rectangle
        editor.press(at: point(100, 100), on: .nothing)
        editor.move(to: point(101, 101))
        #expect(editor.sketch == nil)
        editor.move(to: point(200, 150))
        #expect(editor.sketch == .rectangle(CGRect(x: 100, y: 100, width: 100, height: 50)))
        #expect(!editor.canUndo)
        editor.cancel()
        editor.release()
        #expect(editor.sketch == nil && !editor.hasChanges)
        #expect(editor.tool == .rectangle)
    }

    @Test("A press without a drag makes a part of the usual size that is all in the drawing")
    func press() throws {
        var editor = try editor()
        editor.tool = .rectangle
        drag(&editor, point(799, 2))
        #expect(editor.drawing.svg.contains(#"x="600" y="0" width="200" height="100""#))
        editor.tool = .arrow
        editor.insert()
        #expect(editor.drawing.svg.contains("M300 200L500 200"))
    }

    @Test("The tool for drawing by hand stays, and each line is a part")
    func freehand() throws {
        var editor = try editor()
        editor.tool = .freehand
        drag(&editor, point(10, 10), point(30, 14), point(50, 10))
        drag(&editor, point(10, 50), point(30, 54), point(50, 50))
        #expect(editor.drawing.parts.map(\.kind) == [.shape, .shape])
        #expect(editor.tool == .freehand)
        let other = editor.insert()
        #expect(other == nil)
        #expect(editor.drawing.parts.count == 2)
    }

    @Test("A new text says which one it is, so that its words can be typed")
    func words() throws {
        var editor = try editor()
        editor.tool = .words
        editor.press(at: point(40, 90), on: .nothing)
        let id = editor.release()
        #expect(id != nil && id == editor.onlyPart?.id)
        #expect(editor.onlyPart?.words == "Text")
        for words in ["O", "Op", "Open"] { editor.setWords(words) }
        #expect(editor.onlyPart?.words == "Open")
        editor.undo()
        #expect(editor.onlyPart?.words == "Text")
        editor.undo()
        #expect(editor.drawing.parts.isEmpty)
    }

    @Test("In a small drawing, the grid and the sizes are small too")
    func smallDrawing() throws {
        var editor = DrawingEditor(SVGDrawing(size: CGSize(width: 80, height: 40)), theme: .standard, newWords: "Text")
        editor.tool = .rectangle
        drag(&editor, point(10.1, 4.9), point(30.2, 15.1))
        #expect(editor.drawing.svg.contains(#"x="10" y="5" width="20" height="10""#))
        #expect(editor.onlyPart?.lineWidth == 0.4)
    }

    // MARK: - Select, move and resize

    @Test("A drag moves a part on the grid, as one step for Undo")
    func move() throws {
        var editor = try editor(box)
        let id = editor.drawing.parts[0].id
        drag(&editor, on: .part(id), point(50, 40), point(60, 40), point(81, 62))
        #expect(editor.drawing.svg.contains(#"x="40" y="40""#))
        #expect(editor.selection == [id])
        editor.undo()
        #expect(!editor.hasChanges && !editor.canUndo)
        editor.redo()
        #expect(editor.drawing.svg.contains(#"x="40" y="40""#))
    }

    @Test("A press on a part with a small movement of the hand changes nothing")
    func pressOnly() throws {
        var editor = try editor(box)
        drag(&editor, on: .part(editor.drawing.parts[0].id), point(50, 40), point(51, 41))
        #expect(!editor.hasChanges && !editor.canUndo)
        #expect(editor.selection.count == 1)
    }

    @Test("Shift moves in one direction only, and adds parts to the selection")
    func shift() throws {
        var editor = try editor(box + box)
        let ids = editor.drawing.parts.map(\.id)
        editor.press(at: .zero, on: .part(ids[0]))
        editor.release()
        editor.press(at: .zero, on: .part(ids[1]), keys: .shift)
        editor.release()
        #expect(editor.selection == ids)
        drag(&editor, on: .part(ids[0]), point(50, 40), point(100, 60), keys: .shift)
        #expect(editor.drawing.svg.components(separatedBy: #"x="60" y="20""#).count == 3)
        editor.press(at: .zero, on: .part(ids[1]), keys: .shift)
        #expect(editor.selection == [ids[0]])
        editor.press(at: .zero, on: .nothing)
        #expect(editor.selection.isEmpty)
    }

    @Test("Escape during a drag takes the part back to its place")
    func cancel() throws {
        var editor = try editor(box)
        editor.press(at: point(50, 40), on: .part(editor.drawing.parts[0].id))
        editor.move(to: point(200, 200))
        #expect(editor.hasChanges)
        editor.cancel()
        editor.move(to: point(300, 300))
        #expect(!editor.hasChanges && !editor.canUndo && !editor.canRedo)
    }

    @Test("A corner moves and the other one stays", arguments: [
        (DrawingEditor.Handle.bottomRight, CGPoint(x: 160, y: 120), #"x="10" y="20" width="150" height="100""#),
        (.topLeft, CGPoint(x: 60, y: 10), #"x="60" y="10" width="50" height="60""#),
        (.topRight, CGPoint(x: 210, y: 0), #"x="10" y="0" width="200" height="70""#),
        // Over the other corner: the part gets small, and doesn't turn over.
        (.bottomLeft, CGPoint(x: 300, y: 0), #"x="104" y="20" width="6" height="6""#),
    ])
    func resize(handle: DrawingEditor.Handle, point end: CGPoint, numbers: String) throws {
        var editor = try editor(box, boxes: [CGRect(x: 10, y: 20, width: 100, height: 50)])
        editor.select(editor.drawing.parts[0].id)
        let start = try #require(editor.handles[handle])
        drag(&editor, on: .handle(handle), start, end)
        #expect(editor.drawing.svg.contains(numbers))
    }

    @Test("A text and a resize with Shift keep their proportions")
    func proportions() throws {
        var editor = try editor(box, boxes: [CGRect(x: 10, y: 20, width: 100, height: 50)])
        editor.select(editor.drawing.parts[0].id)
        drag(&editor, on: .handle(.bottomRight), point(110, 70), point(210, 80), keys: .shift)
        #expect(editor.drawing.svg.contains(#"width="200" height="100""#))

        editor = try self.editor(#"<text x="0" y="20" font-size="20">A</text>"#, boxes: [CGRect(x: 0, y: 0, width: 20, height: 24)])
        editor.select(editor.drawing.parts[0].id)
        drag(&editor, on: .handle(.bottomRight), point(20, 24), point(40, 24))
        #expect(editor.drawing.svg.contains(#"font-size="40""#))
    }

    @Test("The ends of a line move one at a time")
    func ends() throws {
        var editor = try editor(#"<line x1="0" y1="0" x2="100" y2="0"/>"#)
        editor.select(editor.drawing.parts[0].id)
        #expect(editor.handles == [.start: .zero, .end: point(100, 0)])
        drag(&editor, on: .handle(.end), point(100, 0), point(102, 48))
        #expect(editor.drawing.svg.contains(#"x1="0" y1="0" x2="100" y2="50""#))
    }

    // MARK: - Commands

    @Test("Arrow keys one after the other are one step, and a press between them starts the next")
    func nudge() throws {
        var editor = try editor(box)
        let id = editor.drawing.parts[0].id
        editor.select(id)
        for _ in 1...3 { editor.nudge(x: 1, y: 0) }
        editor.select(id)
        editor.nudge(x: 0, y: 10)
        #expect(editor.drawing.svg.contains(#"x="13" y="30""#))
        editor.undo()
        #expect(editor.drawing.svg.contains(#"x="13" y="20""#))
        editor.undo()
        #expect(!editor.hasChanges)
    }

    @Test("Delete, Duplicate and the order")
    func commands() throws {
        var editor = try editor(box + #"<circle cx="9" cy="9" r="9"/>"#)
        let ids = editor.drawing.parts.map(\.id)
        editor.delete()
        editor.duplicate()
        #expect(!editor.canUndo)
        editor.select(ids[0])
        let places = [editor.reorder(.forward), editor.reorder(.forward)]
        #expect(places == [2, nil])
        #expect(editor.drawing.parts.map(\.kind) == [.circle, .rectangle])
        editor.duplicate()
        #expect(editor.drawing.parts.count == 3)
        #expect(!ids.contains(editor.selection[0]))
        editor.selectAll()
        editor.delete()
        #expect(editor.drawing.parts.isEmpty && editor.selection.isEmpty)
        for _ in 1...3 { editor.undo() }
        #expect(!editor.canUndo && !editor.hasChanges)
    }

    @Test("A group is one part, and a group with a look of its own stays one")
    func groups() throws {
        var editor = try editor(box + box + #"<g opacity="0.5"><rect/></g>"#)
        let ids = editor.drawing.parts.map(\.id)
        editor.select(ids[0])
        editor.group()
        #expect(!editor.canUndo)
        editor.select(ids[1], isMore: true)
        editor.group()
        #expect(editor.onlyPart?.kind == .group)
        let isApart = editor.ungroup()
        #expect(isApart)
        #expect(editor.selection.count == 2)
        editor.select(ids[2])
        let isStillOne = !editor.ungroup()
        #expect(isStillOne)
        #expect(editor.onlyPart?.kind == .group)
    }

    /// Three squares of 10 in a drawing of 100, with the boxes that a browser would measure.
    private func row() throws -> (editor: DrawingEditor, ids: [Int]) {
        let squares = [0, 12, 50].map { #"<rect x="\#($0)" y="\#($0 / 2)" width="10" height="10"/>"# }.joined()
        var editor = DrawingEditor(
            SVGDrawing(try SVGDocument(source: #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">\#(squares)</svg>"#)), theme: .standard, newWords: "Text")
        let ids = editor.drawing.parts.map(\.id)
        for (id, x) in zip(ids, [0, 12, 50]) { editor.boxes[id] = CGRect(x: x, y: x / 2, width: 10, height: 10) }
        return (editor, ids)
    }

    private func places(_ editor: DrawingEditor, _ name: String) -> [String?] {
        editor.drawing.document.root.elements.filter { $0.name == "rect" }.map { $0[name] }
    }

    @Test("Align puts the parts in a row, and one part alone at the drawing's edge")
    func align() throws {
        var (editor, ids) = try row()
        editor.selectAll()
        editor.align(.end, .horizontal)
        #expect(places(editor, "x") == ["50", "50", "50"] && places(editor, "y") == ["0", "6", "25"])
        editor.undo()
        editor.align(.middle, .vertical)
        #expect(places(editor, "y") == ["12.5", "12.5", "12.5"])
        editor.undo()
        editor.select(ids[1])
        editor.align(.end, .vertical)
        editor.align(.middle, .horizontal)
        #expect(places(editor, "y")[1] == "90" && places(editor, "x")[1] == "45")
    }

    @Test("Distribute makes the spaces equal, and the first and the last part stay")
    func distribute() throws {
        var (editor, ids) = try row()
        editor.select(ids[0])
        editor.select(ids[2], isMore: true)
        #expect(!editor.canDistribute)
        editor.select(ids[1], isMore: true)
        #expect(editor.canDistribute)
        editor.distribute(.horizontal)
        #expect(places(editor, "x") == ["0", "25", "50"])
        editor.undo()
        #expect(!editor.canUndo)
    }

    @Test("No command changes a locked part, and it can be unlocked")
    func lock() throws {
        var (editor, ids) = try row()
        editor.select(ids[0])
        editor.setLocked(true)
        let locked = editor.drawing
        #expect(editor.canUnlock && !editor.canLock && !editor.canChange && editor.handles.isEmpty)
        editor.delete()
        editor.nudge(x: 1, y: 1)
        editor.place(in: CGRect(x: 9, y: 9, width: 9, height: 9))
        editor.reorder(.toFront)
        editor.setFill(.none)
        editor.setLineWidth(9)
        editor.press(at: point(5, 5), on: .part(ids[0]))
        editor.move(to: point(60, 60))
        editor.release()
        #expect(editor.drawing == locked && editor.selection == [ids[0]])

        // The others move, and it stays.
        editor.selectAll()
        #expect(editor.canLock && !editor.canDistribute)
        editor.align(.start, .horizontal)
        editor.nudge(x: 8, y: 0)
        #expect(places(editor, "x") == ["0", "1", "1"])
        editor.delete()
        #expect(editor.drawing.parts.map(\.id) == [ids[0]] && editor.selection == [ids[0]])
        editor.setLocked(false)
        editor.delete()
        #expect(editor.drawing.parts.isEmpty)
    }

    @Test("Flip is for parts that look different in a mirror, and not for words")
    func flip() throws {
        var editor = try editor(box + #"<line x1="0" y1="0" x2="9" y2="5"/><text>a</text><g><text>b</text></g>"#)
        let parts = editor.drawing.parts
        for part in parts {
            editor.select(part.id)
            #expect(editor.canFlip == (part.kind == .line))
        }
        editor.boxes[parts[1].id] = CGRect(x: 0, y: 0, width: 9, height: 5)
        editor.selectAll()
        editor.flip(.vertical)
        #expect(editor.drawing.svg.contains(#"<line x1="0" y1="5" x2="9" y2="0"/>"#))
        editor.undo()
        #expect(!editor.canUndo)
    }

    @Test("A look goes to all selected parts and to the next one")
    func look() throws {
        var editor = try editor(box + ##"<line x1="0" y1="0" x2="9" y2="0" stroke="#111111"/>"##)
        editor.selectAll()
        editor.setFill(.theme(.accent))
        editor.setStroke(.theme(.primary))
        editor.setLineWidth(8)
        #expect(editor.selectedParts.map(\.fill) == [.theme(.accent), .fixed("#000000")])
        #expect(editor.selectedParts.map(\.stroke) == [.theme(.primary), .theme(.primary)])
        #expect(editor.selectedParts.map(\.lineWidth) == [8, 8])
        editor.setStroke(.none)
        #expect(editor.selectedParts.map(\.stroke) == [DrawingColor.none, .theme(.primary)])
        editor.select(nil)
        editor.setStroke(.fixed("#d62828"))
        editor.tool = .rectangle
        editor.insert()
        #expect(editor.onlyPart?.fill == .theme(.accent))
        #expect(editor.onlyPart?.stroke == .fixed("#d62828"))
        #expect(editor.onlyPart?.lineWidth == 8)
    }

    @Test("Numbers for the place and the size")
    func place() throws {
        var editor = try editor(box, boxes: [CGRect(x: 10, y: 20, width: 100, height: 50)])
        editor.select(editor.drawing.parts[0].id)
        editor.place(in: CGRect(x: 33, y: 20, width: 100, height: 50))
        #expect(editor.drawing.svg.contains(#"x="33" y="20" width="100" height="50""#))
        editor.undo()
        editor.place(in: CGRect(x: 10, y: 20, width: 40, height: 50))
        #expect(editor.drawing.svg.contains(#"x="10" y="20" width="40" height="50""#))
    }

    // MARK: - Done

    @Test("A drawing needs a description, or has to be only decoration")
    func finish() throws {
        var editor = try editor(box)
        #expect(!editor.canFinish)
        for text in ["A", "A stand"] { editor.setDescription(text) }
        #expect(editor.canFinish)
        #expect(editor.finished.description == "A stand")
        editor.setDecorative(true)
        #expect(editor.finished.description == "")
        editor.undo()
        #expect(editor.finished.description == "A stand")
        editor.undo()
        #expect(!editor.canFinish && !editor.hasChanges)
        editor.setDecorative(true)
        #expect(editor.canFinish && editor.hasChanges)
    }

    @Test("A color that is hard to see on the page is found, for each mode")
    func contrast() throws {
        let editor = try editor("""
            <rect fill="#ffffff"/><rect fill="#ffffff" stroke="#000000"/><text fill="#8a8a8e">a</text><rect class="f-text" fill="#1e293b"/><use/>
            """)
        #expect(editor.drawing.parts.map { editor.isHardToSee($0, isDark: false) } == [true, false, true, false, false])
        #expect(editor.drawing.parts.map { editor.isHardToSee($0, isDark: true) } == [false, true, false, false, false])
    }

    @Test("The view gets each part with its number, in the colors of the mode")
    func canvas() throws {
        var editor = try editor(##"<desc>D</desc><defs><path/></defs><g><rect class="f-primary" fill="#000000"/></g>"##)
        editor.tool = .line
        editor.insert()
        let ids = editor.drawing.parts.map(\.id)
        let dark = editor.canvas(isDark: true)
        #expect(dark.contains(##"<g data-part="\##(ids[0])"><g><rect class="f-primary" fill="#60a5fa"/></g></g>"##))
        #expect(dark.contains(#"<g data-part="\#(ids[1])"><line "#))
        #expect(dark.contains("<defs><path/></defs>"))
        #expect(!dark.contains("<style>"))
        #expect(editor.canvas(isDark: false).contains(##"fill="#2563eb""##))
        #expect(editor.drawing.svg.contains("<style>"))
        editor.tool = .rectangle
        editor.press(at: .zero, on: .nothing)
        editor.move(to: point(100, 100))
        #expect(editor.canvas(isDark: false).contains(#"<rect x="0" y="0" width="100" height="100""#))
        #expect(editor.drawing.parts.count == 2)
    }

    @Test("A drawing is as large as the view lets it be, and a place in one is a place in the other")
    func placement() {
        let placement = DrawingPlacement(CGRect(x: 10, y: 20, width: 800, height: 400), in: CGSize(width: 440, height: 340), margin: 20)
        #expect(placement.scale == 0.5)
        #expect(placement.frame == CGRect(x: 20, y: 70, width: 400, height: 200))
        #expect(placement.toView(point(10, 20)) == point(20, 70))
        #expect(placement.toDrawing(point(20, 70)) == point(10, 20))
        #expect(placement.toView(CGRect(x: 110, y: 20, width: 40, height: 20)) == CGRect(x: 70, y: 70, width: 20, height: 10))
        #expect(DrawingPlacement(CGRect(x: 0, y: 0, width: 8, height: 8), in: .zero, margin: 20).scale > 0)
    }

    @Test("The colors come from the site's style sheet")
    func siteTheme() {
        let theme = DrawingTheme(css: """
            :root { --color-primary: #A00; --color-text: oklch(0.2 0 0); --color-accent: #00aa00; }
            @media (prefers-color-scheme: dark) { :root { --color-primary: #ff8888; } }
            """)
        #expect(theme.light[.primary] == "#aa0000" && theme.dark[.primary] == "#ff8888")
        #expect(theme.light[.accent] == "#00aa00" && theme.dark[.accent] == "#00aa00")
        #expect(theme.light[.text] == DrawingTheme.standard.light[.text])
        #expect(DrawingTheme(css: "") == .standard)
    }
}
