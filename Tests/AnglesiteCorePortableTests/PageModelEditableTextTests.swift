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
