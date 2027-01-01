// Editable text from the page model (#2393): the sidecar's `runs` / `textEditable` fields,
// how the adapter turns them into blocks, and how the edit builder sends runs back. Portable, so
// it runs on the Linux lane too.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Page model editable text (#2393)")
struct PageModelEditableTextTests {
    private func page(_ children: [PageModel.Node]) -> PageModel {
        PageModel(
            version: "sha256:abc", path: "src/pages/index.astro",
            tree: .init(id: "n0", kind: .fragment, tag: nil, attrs: [], span: .init(start: 0, end: 200), loc: nil, text: nil, children: children, block: nil))
    }

    private func node(_ id: String, _ kind: PageModel.Node.Kind, tag: String?, text: String? = nil, children: [PageModel.Node] = [], block: PageModel.BlockInfo? = nil, runs: [PageModel.TextRun]? = nil, textEditable: Bool? = nil) -> PageModel.Node {
        .init(id: id, kind: kind, tag: tag, attrs: [], span: .init(start: 10, end: 90), loc: .init(line: 4, column: 1), text: text, children: children, block: block, runs: runs, textEditable: textEditable)
    }

    @Test func decodesTheNewFieldsAndToleratesTheirAbsence() throws {
        let node = try JSONDecoder().decode(PageModel.Node.self, from: Data("""
        {"id": "n1", "kind": "element", "tag": "p", "attrs": [], "span": [0, 40], "loc": null, "children": [],
         "runs": [{"text": "Hi "}, {"text": "you", "marks": ["em"], "href": "/a"}]}
        """.utf8))
        #expect(node.runs == [.init(text: "Hi "), .init(text: "you", marks: ["em"], href: "/a")])
        #expect(node.textEditable == nil)

        let locked = try JSONDecoder().decode(PageModel.Node.self, from: Data("""
        {"id": "n2", "kind": "element", "tag": "p", "textEditable": false}
        """.utf8))
        #expect(locked.runs == nil)
        #expect(locked.textEditable == false)
    }

    @Test func elementWithRunsBecomesOneTextBlockWithItsTag() throws {
        let paragraph = node(
            "n1", .element, tag: "p",
            children: [
                node("n2", .text, tag: nil, text: "Hello"),
                node("n3", .element, tag: "strong", children: [node("n4", .text, tag: nil, text: "world")]),
            ],
            runs: [.init(text: "Hello "), .init(text: "world", marks: ["strong"])])

        let model = PageModelBlockAdapter.adapt(page([paragraph]))

        let p = try #require(model.blocks["n1"])
        #expect(p.kind == .text)
        #expect(p.componentName == "p")
        #expect(p.slots.isEmpty)
        #expect(p.sourceLoc == .init(line: 4, column: 1))
        #expect(p.richText == [RichTextRun(kind: .text, text: "Hello "), RichTextRun(kind: .strong, text: "world")])
        #expect(p.textLocked == nil)
        // Its text and bold children are part of its runs, not blocks of their own.
        #expect(model.blocks["n2"] == nil)
        #expect(model.blocks["n3"] == nil)
        #expect(model.blocks["n4"] == nil)
    }

    /// The Format menu's inline elements (#2831), from the file to the page and back, and to the pasteboard.
    @Test(arguments: RichTextRun.Kind.marks)
    func eachInlineElementGoesToThePageAndBack(_ kind: RichTextRun.Kind) throws {
        let run = PageModelBlockAdapter.richTextRun(.init(text: "2", marks: [kind.rawValue]))
        #expect(run == RichTextRun(kind: kind, text: "2"))
        #expect(ComponentStructureEditBuilder.wireRuns(run) == [.object(["text": .string("2"), "marks": .array([.string(kind.rawValue)])])])
        let block = BlockNode(id: "n1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: [run])
        let html = switch kind {
        case .bdoLeftToRight: #"<bdo dir="ltr">2</bdo>"#
        case .bdoRightToLeft: #"<bdo dir="rtl">2</bdo>"#
        default: "<\(kind.rawValue)>2</\(kind.rawValue)>"
        }
        #expect(WYSIWYGBlockClipboardWriter.render(block).html == "<p>\(html)</p>")
    }

    @Test("a date, a reading and a word break go to the page and back, with the link and the format on them (#2831)")
    func valuesRoundTrip() throws {
        let runs: [PageModel.TextRun] = [
            .init(text: "New Year", marks: ["em"], href: "/party", time: "2027-01-01"), .init(text: "noon", time: ""),
            .init(text: "東京", marks: ["strong"], ruby: "Tōkyō"), .init(text: "Donau"), .init(text: "\u{200B}", wbr: true),
        ]
        let model = PageModelBlockAdapter.adapt(page([node("n1", .element, tag: "p", runs: runs)]))
        let text = try #require(model.blocks["n1"]?.richText)
        #expect(text[0].kind == .link)
        #expect(text[0].children?.first?.value == "2027-01-01")
        #expect(text.map { RichTextRun.plainText([$0]) } == ["New Year", "noon", "東京", "Donau", ""])
        let wire = try JSONEncoder().encode(JSONValue.array(text.flatMap { ComponentStructureEditBuilder.wireRuns($0) }))
        #expect(try JSONDecoder().decode([PageModel.TextRun].self, from: wire) == runs)
        // The engine gets them, and sends them back, as they are.
        #expect(try JSONDecoder().decode([RichTextRun].self, from: JSONEncoder().encode(text)) == text)
    }

    private static let square = "<math  alttext='{x}'><msup><mi>x</mi><mn>2</mn></msup></math>"

    @Test("a formula goes to the page and back with its source as it was, with the link and the format on it")
    func formulaRoundTrip() throws {
        let runs: [PageModel.TextRun] = [.init(text: "So "), .init(text: "\u{FFFC}", marks: ["strong"], href: "/math", math: Self.square)]
        let text = try #require(PageModelBlockAdapter.adapt(page([node("n1", .element, tag: "p", runs: runs)])).blocks["n1"]?.richText)
        #expect(text[1].children?.first?.children?.first == RichTextRun(kind: .math, text: "\u{FFFC}", value: Self.square))
        let wire = try JSONEncoder().encode(JSONValue.array(text.flatMap { ComponentStructureEditBuilder.wireRuns($0) }))
        // A sidecar that doesn't know formulas writes the text of the run, which is then the LaTeX.
        let sent: [PageModel.TextRun] = [runs[0], .init(text: "$x^2$", marks: ["strong"], href: "/math", math: Self.square)]
        #expect(try JSONDecoder().decode([PageModel.TextRun].self, from: wire) == sent)
        #expect(try JSONDecoder().decode([RichTextRun].self, from: JSONEncoder().encode(text)) == text)
        #expect(RichTextRun.plainText(text) == "So $x^2$")
        let copied = WYSIWYGBlockClipboardWriter.render(
            BlockNode(id: "n1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: text))
        #expect(copied.plainText == "So $x^2$")
        #expect(copied.html.hasSuffix("<math data-anglesite-mathml=\"&lt;math  alttext=&#39;{x}&#39;&gt;&lt;msup&gt;&lt;mi&gt;x&lt;/mi&gt;&lt;mn&gt;2&lt;/mn&gt;&lt;/msup&gt;&lt;/math&gt;\"  alttext='{x}'><msup><mi>x</mi><mn>2</mn></msup></math></strong></a></p>"))
    }

    @Test("a formula outside a text is one block, and its change puts the new source in its place")
    func formulaBlock() throws {
        let json = """
            {"id":"n2","kind":"element","tag":"math","attrs":[],"span":[0,9],"children":[],"math":"<math><mi>x</mi></math>"}
            """
        let node = try JSONDecoder().decode(PageModel.Node.self, from: Data(json.utf8))
        #expect(node.math == "<math><mi>x</mi></math>")
        let block = BlockNode(id: "n2", kind: .element, componentName: "math", props: [:], slots: [:], sourceSpan: [0, 9], math: node.math)
        let model = BlockModel(path: "src/pages/index.astro", version: "v1", rootIds: ["n2"], blocks: ["n2": block])
        let op = try #require(model.replacingFormula("n2", with: Self.square))
        #expect(model.replacingFormula("n1", with: Self.square) == nil)
        let message = WYSIWYGOpTranslator.translate(op, requestId: "r", path: model.path, baseVersion: "v1", rootId: "n0")
        guard case .object(let component)? = message.component else { Issue.record("no component"); return }
        #expect(component["nodeIds"] == .array([.string("n2")]))
        #expect(component["nodes"] == .array([.object(["kind": .string("raw"), "markup": .string(Self.square)])]))
    }

    @Test("a new formula with no text around it goes in a paragraph of its own")
    func newFormula() throws {
        let block = WYSIWYGSlashMenuItem.Block(kind: .text, componentName: "p", math: Self.square)
        #expect(block.content().markup == "<p>\(Self.square)</p>")
        #expect(block.newBlock().node.richText == [RichTextRun(kind: .math, text: "\u{FFFC}", value: Self.square)])
        struct Sent: Decodable { var richText: [RichTextRun] }
        #expect(try JSONDecoder().decode(Sent.self, from: JSONEncoder().encode(block)).richText == block.newBlock().node.richText)
    }

    @Test("a formula that LaTeX can't say is its letters and numbers in plain text")
    func formulaWithoutLaTeX() {
        let run = RichTextRun(kind: .math, text: "\u{FFFC}", value: "<math><mmultiscripts><mi>C</mi><mprescripts/><mn>6</mn><mn>14</mn></mmultiscripts></math>")
        #expect(RichTextRun.plainText([run]) == "$C 6 14$")
    }

    @Test("a text that is written again keeps its formulas, or isn't saved")
    func rewriteKeepsFormulas() {
        let x = RichTextRun(kind: .math, text: "\u{FFFC}", value: Self.square)
        let y = RichTextRun(kind: .math, text: "\u{FFFC}", value: "<math><mi>y</mi></math>")
        let old = [RichTextRun(kind: .text, text: "So "), RichTextRun(kind: .strong, text: "\u{FFFC} \u{FFFC}", children: [x, RichTextRun(kind: .text, text: " "), y])]
        #expect(RichTextRun.plainText(old) == "So $x^2$ $y$")
        #expect(RichTextRun.plain("$y$ and\n$x^2$.", keepingFormulasOf: old) == [
            y, RichTextRun(kind: .text, text: " and"), .lineBreak, x, RichTextRun(kind: .text, text: "."),
        ])
        #expect(RichTextRun.plain("Only $y$", keepingFormulasOf: old) == nil)
        #expect(RichTextRun.plain("No formula", keepingFormulasOf: [RichTextRun(kind: .text, text: "Old")]) == RichTextRun.plain("No formula"))
    }

    @Test("each part of a ruby text keeps its reading on the page, in the file and in a copy")
    func rubyParts() throws {
        let runs: [PageModel.TextRun] = [
            .init(text: "取", marks: ["strong"], ruby: "と", rp: ["(", ")"]), .init(text: "り", ruby: "", rubyStart: .pair),
            .init(text: "日", ruby: "に"), .init(text: "二", marks: ["em"], ruby: "に", rubyStart: .ruby), .init(text: "本", ruby: "に"),
        ]
        let model = PageModelBlockAdapter.adapt(page([node("n1", .element, tag: "p", runs: runs)]))
        let block = try #require(model.blocks["n1"])
        let text = try #require(block.richText)
        let wire = try JSONEncoder().encode(JSONValue.array(text.flatMap { ComponentStructureEditBuilder.wireRuns($0) }))
        #expect(try JSONDecoder().decode([PageModel.TextRun].self, from: wire) == runs)
        #expect(try JSONDecoder().decode([RichTextRun].self, from: JSONEncoder().encode(text)) == text)
        #expect(WYSIWYGBlockClipboardWriter.render(block).html
            == "<p><ruby><strong>取</strong><rp>(</rp><rt>と</rt><rp>)</rp>り<rt></rt></ruby><ruby>日<rt>に</rt></ruby><ruby><em>二</em>本<rt>に</rt></ruby></p>")
        #expect(RichTextRun.Kind.known.contains("ruby-pairs"))
    }

    @Test("a part with two formats in it, as the page editor sends it, starts once")
    func rubyPartWithFormats() {
        let part = RichTextRun(kind: .ruby, text: "父母", value: "ふぼ", start: .pair, children: [
            .init(kind: .strong, text: "父"), .init(kind: .text, text: "母"),
        ])
        #expect(ComponentStructureEditBuilder.wireRuns(part) == [
            .object(["text": .string("父"), "marks": .array([.string("strong")]), "ruby": .string("ふぼ"), "rubyStart": .string("pair")]),
            .object(["text": .string("母"), "marks": .array([]), "ruby": .string("ふぼ")]),
        ])
    }

    @Test func manifestBlockWithRunsKeepsItsOwnKind() {
        let badge = node(
            "n1", .component, tag: "Badge",
            children: [node("n2", .text, tag: nil, text: "New")],
            block: .init(manifestPath: "src/components/Badge.astro", name: "Badge", description: "", icon: nil, slots: []),
            runs: [.init(text: "New")])
        let model = PageModelBlockAdapter.adapt(page([badge]))
        #expect(model.blocks["n1"]?.kind == .astro)
        #expect(model.blocks["n2"]?.kind == .text)
    }

    @Test func componentWithRunsStaysAnElementWithItsChildren() throws {
        let button = node(
            "n1", .component, tag: "Button",
            children: [node("n2", .text, tag: nil, text: "Buy")],
            runs: [.init(text: "Buy")])
        let model = PageModelBlockAdapter.adapt(page([button]))
        let block = try #require(model.blocks["n1"])
        #expect(block.kind == .element)
        #expect(block.richText == nil)
        #expect(block.slots["default"] == ["n2"])
        #expect(model.blocks["n2"]?.kind == .text)
    }

    @Test func lockedElementStaysAnElementAndIsMarkedLocked() throws {
        let paragraph = node(
            "n1", .element, tag: "p",
            children: [node("n2", .text, tag: nil, text: "Price:"), node("n3", .expression, tag: nil)],
            textEditable: false)
        let model = PageModelBlockAdapter.adapt(page([paragraph]))
        let p = try #require(model.blocks["n1"])
        #expect(p.kind == .element)
        #expect(p.textLocked == true)
        #expect(p.slots["default"] == ["n2", "n3"])
        #expect(model.blocks["n2"]?.textLocked == nil)
    }

    /// The text of a list item is a block that holds its lists (#2831).
    @Test func ownRunsMakeATextBlockWithItsListsInIt() throws {
        let json = """
        {"id":"n1","kind":"element","tag":"li","textEditable":false,"ownRuns":[{"text":"One","marks":["em"]}],"children":[
          {"id":"n2","kind":"element","tag":"em","children":[{"id":"n3","kind":"text","text":"One"}]},
          {"id":"n4","kind":"element","tag":"ul","children":[{"id":"n5","kind":"element","tag":"li","runs":[{"text":"Two","marks":[]}]}]}]}
        """
        let node = try JSONDecoder().decode(PageModel.Node.self, from: Data(json.utf8))
        let model = PageModelBlockAdapter.adapt(page([node]))
        let item = try #require(model.blocks["n1"])
        #expect(item.kind == .text)
        #expect(item.textLocked == nil)
        #expect(item.richText == [RichTextRun(kind: .em, text: "One")])
        #expect(item.slots == ["default": ["n4"]])
        #expect(model.blocks["n2"] == nil)
        #expect(model.blocks["n5"]?.kind == .text)
    }

    /// The engine doesn't join two blocks with a comment between them (#2831).
    @Test func commentBeforeReachesTheEngine() throws {
        let json = """
        {"id":"n1","kind":"element","tag":"p","runs":[{"text":"Hi","marks":[]}],"commentBefore":true}
        """
        let node = try JSONDecoder().decode(PageModel.Node.self, from: Data(json.utf8))
        let block = try #require(PageModelBlockAdapter.adapt(page([node])).blocks["n1"])
        #expect(block.commentBefore == true)
        let list = try JSONDecoder().decode(PageModel.Node.self, from: Data(#"{"id":"n2","kind":"element","tag":"ul","commentInside":true}"#.utf8))
        #expect(PageModelBlockAdapter.adapt(page([list])).blocks["n2"]?.commentInside == true)
        #expect(String(decoding: try JSONEncoder().encode(block), as: UTF8.self).contains("\"commentBefore\":true"))
    }

    @Test func textLockedReachesTheEngineOnlyWhenSet() throws {
        let locked = BlockNode(id: "n1", kind: .element, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 1], textLocked: true)
        let plain = BlockNode(id: "n2", kind: .element, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 1])
        let lockedJSON = try #require(String(data: JSONEncoder().encode(locked), encoding: .utf8))
        let plainJSON = try #require(String(data: JSONEncoder().encode(plain), encoding: .utf8))
        #expect(lockedJSON.contains("\"textLocked\":true"))
        #expect(!plainJSON.contains("textLocked"))
    }

    @Test func runsNestLinkThenBoldThenItalicThenCode() {
        let run = PageModelBlockAdapter.richTextRun(.init(text: "x", marks: ["code", "em", "strong"], href: "/a"))
        #expect(run == RichTextRun(kind: .link, text: "x", href: "/a", children: [
            RichTextRun(kind: .strong, text: "x", children: [
                RichTextRun(kind: .em, text: "x", children: [RichTextRun(kind: .code, text: "x")]),
            ]),
        ]))
        #expect(PageModelBlockAdapter.richTextRun(.init(text: "y", href: "/b")) == RichTextRun(kind: .link, text: "y", href: "/b"))
        #expect(PageModelBlockAdapter.richTextRun(.init(text: "z")) == RichTextRun(kind: .text, text: "z"))
    }

    @Test("a line break is read from the page, and written back with the format around it (#2831)")
    func lineBreakRoundTrips() throws {
        let json = Data(#"[{"text":"1 Main St","marks":[]},{"text":"\n","marks":["strong"],"br":true},{"text":"Clara","marks":["strong"]}]"#.utf8)
        let flat = try JSONDecoder().decode([PageModel.TextRun].self, from: json)
        #expect(flat.map(\.br) == [false, true, false])
        let runs = flat.map(PageModelBlockAdapter.richTextRun)
        #expect(runs[1] == RichTextRun(kind: .strong, text: "\n", children: [.lineBreak]))
        #expect(PageModelBlockAdapter.richTextRun(.init(text: "\n", br: true)) == .lineBreak)

        let wire = runs.flatMap { ComponentStructureEditBuilder.wireRuns($0) }
        #expect(wire == [
            .object(["text": .string("1 Main St"), "marks": .array([])]),
            .object(["text": .string("\n"), "marks": .array([.string("strong")]), "br": .bool(true)]),
            .object(["text": .string("Clara"), "marks": .array([.string("strong")])]),
        ])
        // The page editor's own form: one bold run around the text and the break.
        let fromEngine = Data(#"{"kind":"strong","text":"a\nb","children":[{"kind":"text","text":"a"},{"kind":"break","text":"\n"},{"kind":"text","text":"b"}]}"#.utf8)
        let run = try JSONDecoder().decode(RichTextRun.self, from: fromEngine)
        #expect(ComponentStructureEditBuilder.wireRuns(run).count == 3)
    }

    @Test("an empty paragraph is a text block, so it can be typed in (#2831)")
    func emptyParagraphIsText() throws {
        let model = PageModelBlockAdapter.adapt(page([node("n1", .element, tag: "p", runs: [])]))
        #expect(model.blocks["n1"]?.kind == .text)
        #expect(model.blocks["n1"]?.richText == [])
    }

    @Test("plain text becomes one run for each line")
    func plainTextLines() {
        #expect(RichTextRun.plain("One\n\nTwo\n") == [
            RichTextRun(kind: .text, text: "One"), .lineBreak, .lineBreak, RichTextRun(kind: .text, text: "Two"),
        ])
        #expect(RichTextRun.plain("One") == [RichTextRun(kind: .text, text: "One")])
    }

    @Test("plain text has a newline for a line break, and a space for a line wrap in the source")
    func plainTextOfRuns() {
        let address = RichTextRun(kind: .strong, text: "", children: [
            RichTextRun(kind: .text, text: "1 Main St "), .lineBreak, RichTextRun(kind: .text, text: "\n  Clara"),
        ])
        let runs = [RichTextRun(kind: .text, text: "\n  We are open daily and\r\n  closed on "), RichTextRun(kind: .em, text: " Mondays"),
                    RichTextRun(kind: .text, text: ".\u{a0}\n"), .lineBreak, .lineBreak, address, RichTextRun(kind: .text, text: "\n")]
        #expect(RichTextRun.plainText(runs) == "We are open daily and closed on Mondays.\u{a0}\n\n1 Main St\nClara")
        #expect(RichTextRun.plainText([]) == "")
    }

    @Test("a copied block keeps its line breaks and nested formats")
    func clipboardKeepsLineBreaks() {
        let bold = RichTextRun(kind: .strong, text: "a\nb", children: [
            RichTextRun(kind: .em, text: "a"), .lineBreak, RichTextRun(kind: .text, text: "b"),
        ])
        let block = BlockNode(id: "n1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 1], richText: [bold])
        let copy = WYSIWYGBlockClipboardWriter.render(block)
        #expect(copy.html == "<p><strong><em>a</em><br>b</strong></p>")
        #expect(copy.plainText == "a\nb")
    }

    @Test func nestedRunsRoundTripToTheSidecarsFlatRuns() {
        let flat: [PageModel.TextRun] = [
            .init(text: "See "),
            .init(text: "about", marks: ["strong", "em"], href: "/about"),
            .init(text: " us", href: "/about"),
            .init(text: "now", marks: ["code"]),
        ]
        let wire = flat.map(PageModelBlockAdapter.richTextRun).flatMap { ComponentStructureEditBuilder.wireRuns($0) }
        let expected: [JSONValue] = flat.map { run in
            var obj: [String: JSONValue] = ["text": .string(run.text), "marks": .array(run.marks.map(JSONValue.string))]
            if let href = run.href { obj["href"] = .string(href) }
            return .object(obj)
        }
        #expect(wire == expected)
    }

    // What the engine's `runsFromElement` reads from `<strong>a <em>b</em></strong>` must reach
    // the sidecar with every mark, not just the outer one.
    @Test func editTextFlattensNestedRunsKeepingEveryMark() {
        let runs: [RichTextRun] = [
            RichTextRun(kind: .strong, text: "a b", children: [
                RichTextRun(kind: .text, text: "a "),
                RichTextRun(kind: .em, text: "b"),
            ]),
            RichTextRun(kind: .link, text: "go", href: "/x", children: [RichTextRun(kind: .code, text: "go")]),
        ]
        let message = ComponentStructureEditBuilder.editText(
            id: "req-n", path: "src/pages/index.astro", baseVersion: "sha256:abc", textNodeId: "n1", runs: runs)
        guard case .object(let component)? = message.component, case .array(let wire)? = component["runs"] else {
            Issue.record("expected component.runs array"); return
        }
        #expect(wire == [
            .object(["text": .string("a "), "marks": .array([.string("strong")])]),
            .object(["text": .string("b"), "marks": .array([.string("strong"), .string("em")])]),
            .object(["text": .string("go"), "marks": .array([.string("code")]), "href": .string("/x")]),
        ])
    }
}
