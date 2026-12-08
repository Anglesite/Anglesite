import Testing
import Foundation
import AnglesiteCore

/// Block Paste (#2316): a block that carries its cut markup is inserted verbatim.
struct PastedBlockMarkupTests {
    private let markup = #"<section class="wrap"><h2>Hi</h2><p>There</p></section>"#

    @Test("a block with markup translates to a raw insert, ahead of its manifest name")
    func translatesPastedBlockMarkupToRawInsert() throws {
        let content = BlockNodeContent(
            kind: .astro, componentName: "Callout", props: ["title": .string("x")], slots: [:],
            sourceSpan: [0, 0], manifestName: "callout", markup: markup)
        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 2, newId: "new", block: content)

        let message = WYSIWYGOpTranslator.translate(op, requestId: "r", path: "src/pages/index.astro", baseVersion: "v", rootId: "n0")

        #expect(message.op == "insertBlock")
        guard case .object(let component)? = message.component, case .object(let node)? = component["node"] else {
            Issue.record("expected component.node object"); return
        }
        #expect(component["parentId"] == .string("n0"))
        #expect(component["index"] == .int(2))
        #expect(node["kind"] == .string("raw"))
        #expect(node["markup"] == .string(markup))
    }

    @Test("markup survives an Op round trip through JSON, and is absent by default")
    func codableRoundTrip() throws {
        let withMarkup = BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], markup: "<p>a</p>")
        let data = try JSONEncoder().encode(withMarkup)
        #expect(try JSONDecoder().decode(BlockNodeContent.self, from: data) == withMarkup)

        let legacy = #"{"kind":"text","componentName":"p","props":{},"slots":{},"sourceSpan":[0,0]}"#
        let decoded = try JSONDecoder().decode(BlockNodeContent.self, from: Data(legacy.utf8))
        #expect(decoded.markup == nil)
    }
}
