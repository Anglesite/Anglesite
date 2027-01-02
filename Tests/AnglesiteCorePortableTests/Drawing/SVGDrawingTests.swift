import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Change a drawing")
struct SVGDrawingTests {
    private static let start = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 450">"#
    private let theme = DrawingTheme.standard

    private func drawing(_ content: String) throws -> SVGDrawing { SVGDrawing(try SVGDocument(source: Self.start + content + "</svg>")) }
    private func content(_ drawing: SVGDrawing) -> String { String(drawing.svg.dropFirst(Self.start.count).dropLast("</svg>".count)) }

    // MARK: - Parts

    @Test("Each element that draws is a part")
    func parts() throws {
        let parts = try drawing("""
            <title>T</title><desc>D</desc><defs><path/></defs><rect/><ellipse/><circle/><line/><path d="M0 0L9 9"/>
            <polygon/><text>a  <tspan>b</tspan></text><text>c</text><g><text>in</text></g><use href="#a"/><image/>
            """).parts
        #expect(parts.map(\.kind) == [.rectangle, .ellipse, .circle, .line, .shape, .shape, .text, .text, .group, .sealed, .sealed])
        #expect(parts.map(\.words) == ["", "", "", "", "", "", "a b", "c", "in", "", ""])
        #expect(parts.map(\.canChangeWords) == [false, false, false, false, false, false, false, true, false, false, false])
        #expect(Set(parts.map(\.id)).count == parts.count)
    }

    @Test("The size comes from the view box, then from the width and height, then from SVG's own")
    func viewBox() throws {
        func box(_ attributes: String) throws -> CGRect { SVGDrawing(try SVGDocument(source: "<svg \(attributes)/>")).viewBox }
        #expect(try box("viewBox='-5,2 30 40.5' width='9'") == CGRect(x: -5, y: 2, width: 30, height: 40.5))
        #expect(try box("width='90px' height='60'") == CGRect(x: 0, y: 0, width: 90, height: 60))
        #expect(try box("width='100%' viewBox='0 0 0 0'") == CGRect(x: 0, y: 0, width: 300, height: 150))
    }

    @Test("A new drawing has each new part on its own line")
    func newDrawing() {
        var drawing = SVGDrawing(size: CGSize(width: 800, height: 450))
        #expect(drawing.viewBox == CGRect(x: 0, y: 0, width: 800, height: 450))
        let none = DrawingShape.Style(fill: .none, stroke: .fixed("#ff0000"), lineWidth: 2)
        let id = drawing.add(.rectangle(CGRect(x: 1, y: 2.04, width: 3.333, height: 4)), style: none, theme: theme)
        #expect(drawing.parts.map(\.id) == [id])
        #expect(drawing.svg == """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 450">
              <rect x="1" y="2" width="3.3" height="4" rx="6" fill="none" stroke="#ff0000" stroke-width="2"/>
            </svg>

            """)
    }

    @Test("The description is kept in the file")
    func description() throws {
        var drawing = try drawing("\n  <rect/>\n")
        drawing.description = "Rows & <stands>"
        #expect(content(drawing) == "\n  <desc>Rows &amp; &lt;stands&gt;</desc>\n  <rect/>\n")
        #expect(drawing.description == "Rows & <stands>")
        drawing.description = ""
        #expect(content(drawing) == "\n  <rect/>\n")
        var titled = try self.drawing("<title>T</title>\n<desc lang='en'>old</desc>")
        titled.description = "new"
        #expect(content(titled) == "<title>T</title>\n<desc lang='en'>new</desc>")
    }

    // MARK: - Geometry

    struct Change: Sendable, CustomTestStringConvertible {
        let before: String
        let after: String
        init(_ before: String, _ after: String) { (self.before, self.after) = (before, after) }
        var testDescription: String { before }
    }

    private static let moves: [Change] = [
        Change(#"<rect x="1" width="5"/>"#, #"<rect x="11" width="5" y="-5"/>"#),
        Change(#"<ellipse cx="1" cy="2" rx="3" ry="4"/>"#, #"<ellipse cx="11" cy="-3" rx="3" ry="4"/>"#),
        Change(#"<line x1="0" y1="0" x2="5.25" y2="5"/>"#, #"<line x1="10" y1="-5" x2="15.3" y2="0"/>"#),
        Change(#"<path d="M1,2L10-20 C1 1 2 2 .5.5Z"/>"#, #"<path d="M11 -3L20 -25C11 -4 12 -3 10.5 -4.5Z"/>"#),
        Change(#"<polygon points="0,0 5,5"/>"#, #"<polygon points="10 -5 15 0"/>"#),
        Change(#"<text x="1" y="9">a</text>"#, #"<text x="11" y="4">a</text>"#),
        // Relative commands, arcs, percentages, placed letters and unknown parts move as they are.
        Change(#"<path d="m1 2l3 4"/>"#, #"<path d="m1 2l3 4" transform="translate(10 -5)"/>"#),
        Change(#"<path d="M1 2A5 5 0 0 1 9 9"/>"#, #"<path d="M1 2A5 5 0 0 1 9 9" transform="translate(10 -5)"/>"#),
        Change(#"<path d="M1e2 2"/>"#, #"<path d="M1e2 2" transform="translate(10 -5)"/>"#),
        Change(#"<rect x="5%"/>"#, #"<rect x="5%" transform="translate(10 -5)"/>"#),
        Change(#"<text><tspan x="1">a</tspan></text>"#, #"<text transform="translate(10 -5)"><tspan x="1">a</tspan></text>"#),
        Change(##"<use href="#a"/>"##, ##"<use href="#a" transform="translate(10 -5)"/>"##),
        Change(#"<rect x="1" clip-path="url(#c)"/>"#, #"<rect x="1" clip-path="url(#c)" transform="translate(10 -5)"/>"#),
        Change(#"<rect x="1" style="fill:URL(#g)"/>"#, #"<rect x="1" style="fill:URL(#g)" transform="translate(10 -5)"/>"#),
        Change(#"<text x="1"><tspan fill="url(#g)">a</tspan></text>"#, #"<text x="1" transform="translate(10 -5)"><tspan fill="url(#g)">a</tspan></text>"#),
        Change(#"<path d="M0 0L50 0M45 -3L50 0L45 3"/>"#, #"<path d="M10 -5L60 -5M55 -8L60 -5L55 -2"/>"#),
        Change(#"<g transform="translate(1)"/>"#, #"<g transform="translate(11 -5)"/>"#),
        Change(#"<g transform="translate(1,2) rotate(45)"/>"#, #"<g transform="translate(11 -3) rotate(45)"/>"#),
        Change(#"<rect x="1" transform="rotate(45)"/>"#, #"<rect x="1" transform="translate(10 -5) rotate(45)"/>"#),
    ]

    @Test("A part moves, and only its own text changes", arguments: moves)
    func move(change: Change) throws {
        let around = ("\n  <!-- one -->\n  <rect   x='7' />\n  ", "\n  <path d='m0,0' />\n")
        var drawing = try drawing(around.0 + change.before + around.1)
        drawing.move([drawing.parts[1].id], x: 10, y: -5)
        #expect(content(drawing) == around.0 + change.after + around.1)
    }

    @Test("A small drawing keeps its form: the numbers are as exact as its view box needs")
    func smallViewBox() throws {
        func moved(_ size: String, _ path: String, by distance: Double) throws -> String? {
            var drawing = SVGDrawing(try SVGDocument(source: "<svg viewBox='0 0 \(size) \(size)'><path d='\(path)'/></svg>"))
            drawing.move([drawing.parts[0].id], x: distance, y: 0)
            return drawing.document.root.elements[0]["d"]
        }
        #expect(try moved("24", "M12.02 2.54C6.47 2.540 2.06 6.99 2.06 12.53Z", by: 1) == "M13.02 2.54C7.47 2.540 3.06 6.99 3.06 12.53Z")
        #expect(try moved("1", "M0.12 0.25L0.37 0.44Z", by: 0.02) == "M0.14 0.25L0.39 0.44Z")

        var icon = SVGDrawing(size: CGSize(width: 1, height: 1))
        let id = icon.add(.words("a", at: CGPoint(x: 0, y: 0.5), size: 0.2), theme: theme)
        icon.resize(id, from: CGRect(x: 0, y: 0.4, width: 0.1, height: 0.1), to: CGRect(x: 0, y: 0.4, width: 0.05, height: 0.05))
        #expect(icon.svg.contains(#"font-size="0.1""#))
        #expect(!icon.svg.contains("e-"))
    }

    private static let sizes: [Change] = [
        Change(#"<rect x="0" y="0" width="10" height="10" rx="6"/>"#, #"<rect x="20" y="30" width="20" height="5" rx="6"/>"#),
        Change(#"<circle cx="5" cy="5" r="5"/>"#, #"<ellipse cx="30" cy="32.5" rx="10" ry="2.5"/>"#),
        Change(#"<path d="M0 0Q10 0 10 10"/>"#, #"<path d="M20 30Q40 30 40 35"/>"#),
        Change(#"<text x="0" y="10" font-size="28">a</text>"#, #"<text x="20" y="50" font-size="56">a</text>"#),
        Change("<image/>", #"<image transform="translate(20 30) scale(2.0 0.5)"/>"#),
        Change(#"<g transform="rotate(9)"/>"#, #"<g transform="translate(20 30) scale(2.0 0.5) rotate(9)"/>"#),
    ]

    @Test("A part gets another size", arguments: sizes)
    func resize(change: Change) throws {
        var drawing = try drawing(change.before)
        drawing.resize(drawing.parts[0].id, from: CGRect(x: 0, y: 0, width: 10, height: 10), to: CGRect(x: 20, y: 30, width: 20, height: 5))
        #expect(content(drawing) == change.after)
    }

    @Test("A level line that gets larger stays level, and a number that isn't one changes nothing")
    func resizeLimits() throws {
        var drawing = try drawing(#"<line x1="0" y1="5" x2="10" y2="5"/>"#)
        let id = drawing.parts[0].id, before = drawing
        drawing.resize(id, from: CGRect(x: 0, y: 5, width: 10, height: 0), to: CGRect(x: 0, y: 5, width: Double.nan, height: 1))
        drawing.move([id], x: .infinity, y: 0)
        #expect(drawing == before)
        drawing.resize(id, from: CGRect(x: 0, y: 5, width: 10, height: 0), to: CGRect(x: 0, y: 5, width: 20, height: 1))
        #expect(content(drawing) == #"<line x1="0" y1="5" x2="20" y2="5"/>"#)
    }

    @Test("An arrow is one path, and its head follows its end and its width")
    func arrow() {
        var drawing = SVGDrawing(size: CGSize(width: 800, height: 450))
        let id = drawing.add(.arrow(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 50, y: 50)), theme: theme)
        #expect(drawing.parts[0].kind == .arrow)
        #expect(drawing.parts[0].fill == DrawingColor.none)
        #expect(drawing.parts[0].stroke == .theme(.text))
        #expect(drawing.svg.contains(#"d="M0 50L50 50M34.7 40.6L50 50L34.7 59.4""#))
        drawing.setEnds(of: id, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 60))
        #expect(drawing.parts[0].ends == [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)])
        drawing.setLineWidth(8, of: id)
        #expect(drawing.svg.contains(#"d="M0 0L0 60M18.8 29.3L0 60L-18.8 29.3""#))
        drawing.move([id], x: 20, y: 0)
        #expect(drawing.parts[0].ends == [CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 60)])
    }

    @Test("Another program's arrow is a shape, and a line with a transform has no ends to drag")
    func otherLines() throws {
        var drawing = try drawing(#"<path d="M0 0L50 0M45 -3L50 0L45 3"/><line x2="10" transform="translate(100 0) scale(2)"/>"#)
        #expect(drawing.parts.map(\.kind) == [.shape, .line])
        #expect(drawing.parts.map(\.ends) == [nil, nil])
        let before = drawing
        for part in drawing.parts { drawing.setEnds(of: part.id, start: .zero, end: CGPoint(x: 9, y: 9)) }
        #expect(drawing == before)
    }

    @Test("A line that was drawn by hand is smooth, and a press is a dot")
    func freehand() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 10), CGPoint(x: 21, y: 11)]
        let numbers = DrawingNumbers(for: CGRect(x: 0, y: 0, width: 800, height: 450))
        #expect(DrawingShape.smoothPath(points, distance: 5, numbers) == "M0 0Q10 0 15 5L21 11")
        #expect(DrawingShape.smoothPath([CGPoint(x: 3, y: 4)], distance: 5, numbers) == "M3 4L3 4")
    }

    // MARK: - Words, order and groups

    @Test("Only a text without formats gets new words")
    func words() throws {
        var drawing = try drawing("<text>a</text><text>b<tspan>c</tspan></text><rect/>")
        for part in drawing.parts { drawing.setWords("x < y", of: part.id) }
        #expect(content(drawing) == "<text>x &lt; y</text><text>b<tspan>c</tspan></text><rect/>")
    }

    @Test("Parts change places, and the space between them stays")
    func order() throws {
        var drawing = try drawing("\n  <rect/>\n\n  <!-- two -->\n  <line/>\n    <text>t</text>\n")
        let ids = drawing.parts.map(\.id)
        var moved = drawing.reorder([ids[0]], .forward)
        #expect(moved)
        #expect(content(drawing) == "\n  <line/>\n\n  <!-- two -->\n  <rect/>\n    <text>t</text>\n")
        moved = drawing.reorder([ids[1]], .toFront)
        #expect(moved)
        #expect(drawing.parts.map(\.id) == [ids[0], ids[2], ids[1]])
        moved = drawing.reorder([ids[1]], .forward)
        #expect(!moved)
        moved = drawing.reorder([ids[1]], .toBack)
        #expect(moved)
        #expect(drawing.parts.map(\.id) == [ids[1], ids[0], ids[2]])
        moved = drawing.reorder([ids[1]], .backward)
        #expect(!moved)
    }

    @Test("Parts that change places together keep their order", arguments: [
        (SVGDrawing.Step.forward, [0, 1], [2, 0, 1, 3]), (.forward, [0, 3], [1, 0, 2, 3]), (.forward, [2, 3], [0, 1, 2, 3]),
        (.backward, [1, 3], [1, 0, 3, 2]), (.backward, [0, 1], [0, 1, 2, 3]), (.toFront, [0, 2], [1, 3, 0, 2]), (.toBack, [1, 3], [1, 3, 0, 2]),
    ])
    func orderTogether(step: SVGDrawing.Step, places: [Int], result: [Int]) throws {
        var drawing = try drawing("<rect/><line/><text/><circle/>")
        let ids = drawing.parts.map(\.id)
        let moved = drawing.reorder(Set(places.map { ids[$0] }), step)
        #expect(drawing.parts.map(\.id) == result.map { ids[$0] })
        #expect(moved == (result != [0, 1, 2, 3]))
    }

    @Test("A locked part has a class, and nothing else in the file changes", arguments: [
        ("<rect/>", #"<rect class="is-locked"/>"#), (#"<rect class="f-primary" x="1"/>"#, #"<rect class="f-primary is-locked" x="1"/>"#),
    ])
    func lock(part: String, locked: String) throws {
        var drawing = try drawing(part)
        let id = drawing.parts[0].id
        drawing.setLocked(true, [id])
        #expect(drawing.parts[0].isLocked && content(drawing) == locked)
        let copy = drawing.duplicate([id])
        #expect(drawing.parts.map(\.isLocked) == [true, false])
        drawing.delete(Set(copy))
        drawing.setLocked(false, [id])
        #expect(!drawing.parts[0].isLocked && content(drawing) == part)
    }

    @Test("A flip changes the numbers where it can, and a second flip brings the part back", arguments: [
        (#"<line x1="0" y1="0" x2="8" y2="4"/>"#, #"<line x1="10" y1="0" x2="2" y2="4"/>"#),
        ("<path d=\"M0 0L8 4\"/>", "<path d=\"M10 0L2 4\"/>"),
        ("<path d=\"m0 0l8 4\"/>", "<path d=\"m0 0l8 4\" transform=\"translate(10 0) scale(-1 1)\"/>"),
        ("<g><rect/></g>", "<g transform=\"translate(10 0) scale(-1 1)\"><rect/></g>"),
        ("<g transform=\"rotate(9)\"><rect/></g>", "<g transform=\"translate(10 0) scale(-1 1) rotate(9)\"><rect/></g>"),
        ("<rect x=\"1\"/>", "<rect x=\"1\"/>"),
    ])
    func flip(part: String, flipped: String) throws {
        var drawing = try drawing(part)
        let id = drawing.parts[0].id, box = CGRect(x: 0, y: 0, width: 10, height: 4)
        drawing.flip(id, .horizontal, in: box)
        #expect(content(drawing) == flipped)
        drawing.flip(id, .horizontal, in: box)
        #expect(content(drawing) == part)
    }

    @Test("A part that moved after a flip goes back in its new place")
    func flipAfterMove() throws {
        var drawing = try drawing("<g><rect/></g>")
        let id = drawing.parts[0].id
        drawing.flip(id, .vertical, in: CGRect(x: 0, y: 0, width: 10, height: 4))
        drawing.move([id], x: 5, y: 6)
        #expect(content(drawing) == "<g transform=\"translate(5 10) scale(1 -1)\"><rect/></g>")
        drawing.flip(id, .vertical, in: CGRect(x: 5, y: 6, width: 10, height: 4))
        #expect(content(drawing) == "<g transform=\"translate(5 6)\"><rect/></g>")
    }

    @Test("A deleted part takes its line with it, and a copy is in front without the name")
    func deleteAndDuplicate() throws {
        var drawing = try drawing("\n  <rect id=\"a\" x=\"1\" y=\"1\"/>\n  <line/>\n")
        let ids = drawing.parts.map(\.id)
        let copies = drawing.duplicate([ids[0]])
        drawing.delete([ids[1]])
        #expect(content(drawing) == "\n  <rect id=\"a\" x=\"1\" y=\"1\"/>\n  <rect x=\"21\" y=\"21\"/>\n")
        #expect(drawing.parts.map(\.id) == [ids[0]] + copies)
    }

    @Test("Parts become a group, and come out of it where the group is now")
    func groups() throws {
        var drawing = try drawing("\n  <rect x=\"1\" y=\"1\"/>\n  <line/>\n  <use href=\"#a\" transform=\"scale(2)\"/>\n  <text>t</text>\n")
        let ids = drawing.parts.map(\.id)
        let single = drawing.group([ids[0]])
        #expect(single == nil)
        let both = drawing.group([ids[0], ids[2]])
        let group = try #require(both)
        #expect(content(drawing) == "\n  <line/>\n  <g>\n    <rect x=\"1\" y=\"1\"/>\n    <use href=\"#a\" transform=\"scale(2)\"/>\n  </g>\n  <text>t</text>\n")
        drawing.move([group], x: 5, y: 5)
        let parts = drawing.ungroup(group)
        let members = try #require(parts)
        #expect(content(drawing) == "\n  <line/>\n  <rect x=\"6\" y=\"6\"/>\n  <use href=\"#a\" transform=\"translate(5 5) scale(2)\"/>\n  <text>t</text>\n")
        #expect(drawing.parts.map(\.id) == [ids[1]] + members + [ids[3]])
    }

    @Test("A group that changes how its parts look stays, and another transform goes to each part")
    func ungroupLimits() throws {
        var faded = try drawing(#"<g opacity=".5"><rect/></g>"#)
        let members = faded.ungroup(faded.parts[0].id)
        #expect(members == nil)
        var turned = try drawing(#"<g transform="rotate(9)"><rect transform="scale(2)"/></g>"#)
        _ = turned.ungroup(turned.parts[0].id)
        #expect(content(turned).trimmingCharacters(in: .whitespacesAndNewlines) == #"<rect transform="rotate(9) scale(2)"/>"#)
        var described = try drawing("<g><desc>inner</desc><rect/></g>")
        #expect(described.description == "")
        let parts = described.ungroup(described.parts[0].id)
        #expect(parts == nil)
        // A clip moves with the part that uses it, and a comment is never lost.
        var clipped = try drawing(#"<g transform="rotate(9)"><!-- keep --><clipPath id="c"><rect/></clipPath><rect clip-path="url(#c)"/></g>"#)
        let ids = clipped.ungroup(clipped.parts[0].id)
        #expect(ids == clipped.parts.map(\.id))
        #expect(content(clipped) == "\n  <!-- keep -->\n  <clipPath id=\"c\"><rect/></clipPath>\n  <rect clip-path=\"url(#c)\" transform=\"rotate(9)\"/>")
    }

    // MARK: - Colors

    @Test("A theme color has a class, a plain color and a dark color")
    func themeColors() throws {
        var drawing = try drawing("\n  <desc>D</desc>\n  <rect class=\"mine\"/>\n")
        let id = drawing.parts[0].id
        drawing.setColor(.theme(.primary), for: .fill, of: id, theme: theme)
        drawing.setColor(.theme(.text), for: .stroke, of: id, theme: theme)
        #expect(content(drawing) == """

              <desc>D</desc>
              <style>@media (prefers-color-scheme:dark){.f-primary{fill:#60a5fa}.s-text{stroke:#e2e8f0}}</style>
              <rect class="mine f-primary s-text" fill="#2563eb" stroke="#1e293b"/>

            """)
        #expect(!drawing.hasItsOwnStyles)
        #expect(drawing.parts[0].fill == .theme(.primary))
        drawing.setColor(.fixed("#abcdef"), for: .fill, of: id, theme: theme)
        drawing.setColor(.none, for: .stroke, of: id, theme: theme)
        #expect(content(drawing) == "\n  <desc>D</desc>\n  <rect class=\"mine\" fill=\"#abcdef\" stroke=\"none\"/>\n")
    }

    @Test("A new theme changes the plain colors, also in a group, and the same theme changes nothing")
    func newTheme() throws {
        var drawing = try drawing("\n  <g><path class=\"f-accent\" fill=\"#f59e0b\"/></g>\n")
        let green = DrawingTheme(light: [.accent: "0A0", .text: "red"], dark: [.accent: "#00FF00"])
        #expect(green.light[.text] == theme.light[.text])
        drawing.useTheme(green)
        #expect(content(drawing) == "\n  <style>@media (prefers-color-scheme:dark){.f-accent{fill:#00ff00}}</style>\n  <g><path class=\"f-accent\" fill=\"#00aa00\"/></g>\n")
        let before = drawing
        drawing.useTheme(green)
        #expect(drawing == before)
    }

    @Test("A color of another program is shown, and one that the editor can't change is left alone")
    func otherColors() throws {
        func color(_ content: String) throws -> DrawingColor? { try drawing(content).parts[0].fill }
        #expect(try color("<rect/>") == .fixed("#000000"))
        #expect(try color("<rect fill=' #ABC '/>") == .fixed("#aabbcc"))
        #expect(try color("<rect fill='none'/>") == DrawingColor.none)
        #expect(try color("<rect fill='url(#a)'/>") == nil)
        for content in ["<rect style='Fill:red'/>", "<rect/><style>rect{fill:red}</style>", "<rect/><defs><style>rect{}</style></defs>", "<g/>", "<use/>"] {
            var drawing = try drawing(content)
            #expect(!drawing.parts[0].canChangeColors)
            let before = drawing
            drawing.setColor(.none, for: .fill, of: drawing.parts[0].id, theme: theme)
            #expect(drawing == before)
        }
    }

    @Test("A part without a color has the one of the file")
    func inheritedColors() throws {
        func part(_ root: String) throws -> SVGDrawing.Part { SVGDrawing(try SVGDocument(source: "<svg \(root)><path/></svg>")).parts[0] }
        let icon = try part("fill='none' stroke='#f00' stroke-width='2'")
        #expect(icon.fill == DrawingColor.none)
        #expect(icon.stroke == .fixed("#ff0000"))
        #expect(icon.lineWidth == 2)
        #expect(try part("stroke='currentColor'").stroke == nil)
        let styled = try part("style='fill:none;stroke-width:2'")
        #expect(styled.fill == nil)
        #expect(styled.lineWidth == nil)
    }

    @Test("A style or a name of the file's own is found", arguments: ["<style>a{}</style>", "<g><style/></g>", "<g><path id='a'/></g>"] as [String])
    func ownStyles(content: String) throws { #expect(try drawing(content).hasItsOwnStyles) }

    @Test("All that the tools make passes the safety check with no change")
    func toolsMakeSafeFiles() throws {
        var drawing = SVGDrawing(size: CGSize(width: 800, height: 450))
        let box = CGRect(x: 10, y: 10, width: 100, height: 50), points = [CGPoint(x: 0, y: 0), CGPoint(x: 90, y: 40)]
        let shapes: [DrawingShape] = [
            .rectangle(box), .ellipse(box), .line(from: points[0], to: points[1]), .arrow(from: points[0], to: points[1]), .freehand(points),
            .words("Gate </text><script>", at: points[1], size: 28),
        ]
        for shape in shapes { drawing.add(shape, theme: theme) }
        drawing.description = "]]> & \"both\""
        drawing.useTheme(theme)
        let result = try SVGCleaner.clean(Data(drawing.svg.utf8))
        #expect(result.removed.isEmpty)
        #expect(result.document.source == drawing.svg)
        #expect(drawing.parts.map(\.kind) == [.rectangle, .ellipse, .line, .arrow, .shape, .text])
        #expect(drawing.parts[5].words == "Gate </text><script>")
    }
}
