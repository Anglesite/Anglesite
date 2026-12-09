import Testing
import Foundation
import AnglesiteCore

/// Block Cut/Paste (#2316): a cut block carries its source markup and the component imports it
/// needs, and Paste inserts both verbatim as a raw node.
struct PastedBlockMarkupTests {
    private let markup = #"<section class="wrap"><h2>Hi</h2><p>There</p></section>"#
    private let imports = [
        ComponentStructureEditBuilder.RawImport(localName: "Card", componentPath: "src/components/Card.astro"),
        ComponentStructureEditBuilder.RawImport(localName: "Icon", specifier: "@/components/Icon.astro"),
    ]

    private func node(_ op: EditMessage) -> [String: JSONValue]? {
        guard case .object(let component)? = op.component, case .object(let node)? = component["node"] else { return nil }
        return node
    }

    @Test("a block with markup translates to a raw insert, ahead of its manifest name")
    func translatesPastedBlockMarkupToRawInsert() throws {
        let content = BlockNodeContent(
            kind: .astro, componentName: "Callout", props: ["title": .string("x")], slots: [:],
            sourceSpan: [0, 0], manifestName: "callout", markup: markup)
        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 2, newId: "new", block: content)

        let message = WYSIWYGOpTranslator.translate(op, requestId: "r", path: "src/pages/index.astro", baseVersion: "v", rootId: "n0")

        #expect(message.op == "insertBlock")
        guard case .object(let component)? = message.component, let node = node(message) else {
            Issue.record("expected component.node object"); return
        }
        #expect(component["parentId"] == .string("n0"))
        #expect(component["index"] == .int(2))
        #expect(node["kind"] == .string("raw"))
        #expect(node["markup"] == .string(markup))
        // No imports: the wire keeps the plain `{kind, markup}` shape.
        #expect(node["imports"] == nil)
    }

    @Test("a pasted block's imports go on the raw insert, one entry per import")
    func translatesImports() {
        let content = BlockNodeContent(
            kind: .astro, componentName: "Card", props: [:], slots: [:], sourceSpan: [0, 0],
            markup: markup, imports: imports)
        let op = Op.insertBlock(parentId: "n3", slot: "default", index: 0, newId: "new", block: content)

        let node = node(WYSIWYGOpTranslator.translate(op, requestId: "r", path: "src/pages/a.astro", baseVersion: "v", rootId: "n0"))

        #expect(node?["imports"] == .array([
            .object(["localName": .string("Card"), "componentPath": .string("src/components/Card.astro")]),
            .object(["localName": .string("Icon"), "specifier": .string("@/components/Icon.astro")]),
        ]))
    }

    @Test("markup and imports survive a JSON round trip, and are absent by default")
    func codableRoundTrip() throws {
        let withMarkup = BlockNodeContent(
            kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], markup: "<p>a</p>", imports: imports)
        let data = try JSONEncoder().encode(withMarkup)
        #expect(try JSONDecoder().decode(BlockNodeContent.self, from: data) == withMarkup)

        let legacy = #"{"kind":"text","componentName":"p","props":{},"slots":{},"sourceSpan":[0,0]}"#
        let decoded = try JSONDecoder().decode(BlockNodeContent.self, from: Data(legacy.utf8))
        #expect(decoded.markup == nil)
        #expect(decoded.imports == nil)
    }
}

/// `WYSIWYGBlockClipboardPayload` (#2316): what Cut writes and Paste reads.
struct BlockClipboardPayloadTests {
    private let node = BlockNode(
        id: "n4", kind: .astro, componentName: "Card", props: ["title": .string("Hello")],
        slots: ["default": ["n5", "n6"]], sourceSpan: [10, 80], richText: nil, manifestName: "card")

    private func deleteInverse(node: [String: JSONValue]) -> WireInverse {
        WireInverse(op: "insertBlock", component: .object([
            "path": .string("src/pages/index.astro"), "parentId": .string("n0"), "index": .int(1),
            "baseVersion": .string("v2"), "node": .object(node),
        ]))
    }

    @Test("Cut takes the markup and imports from the sidecar's delete inverse, and drops child ids")
    func cutReadsDeleteInverse() {
        let inverse = deleteInverse(node: [
            "kind": .string("raw"), "markup": .string("<Card title=\"Hello\"><p>a</p></Card>"),
            "imports": .array([
                .object(["localName": .string("Card"), "componentPath": .string("src/components/Card.astro")]),
                .object(["localName": .int(3), "componentPath": .string("bad")]), // not a name: dropped
            ]),
        ])

        let payload = WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: inverse, siteID: "site-a")

        #expect(payload.siteID == "site-a")
        #expect(payload.content.markup == "<Card title=\"Hello\"><p>a</p></Card>")
        #expect(payload.content.imports == [.init(localName: "Card", componentPath: "src/components/Card.astro")])
        #expect(payload.content.slots.isEmpty)
        #expect(payload.content.componentName == "Card")
        #expect(payload.content.manifestName == "card")
    }

    @Test("Cut keeps only the block's own fields when there is no raw delete inverse")
    func cutWithoutInverse() {
        #expect(WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: nil, siteID: nil).content.markup == nil)
        let notRaw = WireInverse(op: "deleteBlock", component: .object(["nodeId": .string("n4")]))
        #expect(WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: notRaw, siteID: nil).content.markup == nil)
        let noImports = deleteInverse(node: ["kind": .string("raw"), "markup": .string("<p>a</p>")])
        let payload = WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: noImports, siteID: nil)
        #expect(payload.content.markup == "<p>a</p>")
        #expect(payload.content.imports == nil)
    }

    @Test("Paste accepts a block from the same site only")
    func pasteIsSiteScoped() {
        let payload = WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: nil, siteID: "site-a")
        #expect(payload.content(forPasteInto: "site-a") == payload.content)
        #expect(payload.content(forPasteInto: "site-b") == nil)
        #expect(payload.content(forPasteInto: nil) == nil)
    }

    @Test("the pasteboard data round-trips, and other data or another format version is refused")
    func encodeDecode() throws {
        let payload = WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: nil, siteID: "site-a")
        let data = try #require(payload.encoded())
        #expect(WYSIWYGBlockClipboardPayload.decode(data) == payload)

        #expect(WYSIWYGBlockClipboardPayload.decode(Data("not json".utf8)) == nil)
        var future = payload
        future.formatVersion = WYSIWYGBlockClipboardPayload.currentFormatVersion + 1
        #expect(WYSIWYGBlockClipboardPayload.decode(try #require(future.encoded())) == nil)
    }

    @Test("an outline Cut keeps the sidecar's markup and imports, and needs a raw inverse")
    func cutNodeFromOutline() throws {
        let inverse = deleteInverse(node: [
            "kind": .string("raw"), "markup": .string("<Badge />"),
            "imports": .array([.object(["localName": .string("Badge"), "componentPath": .string("src/components/Badge.astro")])]),
        ])

        let payload = try #require(WYSIWYGBlockClipboardPayload.cutNode(
            kind: .astro, componentName: "Badge", deleteInverse: inverse, siteID: "site-a"))

        #expect(payload.siteID == "site-a")
        #expect(payload.content.componentName == "Badge")
        #expect(payload.content.markup == "<Badge />")
        #expect(payload.content.imports == [.init(localName: "Badge", componentPath: "src/components/Badge.astro", specifier: nil)])

        let notRaw = WireInverse(op: "deleteBlock", component: .object(["nodeId": .string("n4")]))
        #expect(WYSIWYGBlockClipboardPayload.cutNode(kind: .element, componentName: "p", deleteInverse: notRaw, siteID: nil) == nil)
    }

    @Test("pasting a component's own use into that component would nest it; other paths don't")
    func wouldNest() throws {
        let inverse = deleteInverse(node: [
            "kind": .string("raw"), "markup": .string("<Badge />"),
            "imports": .array([.object(["localName": .string("Badge"), "componentPath": .string("src/components/Badge.astro")])]),
        ])
        let payload = try #require(WYSIWYGBlockClipboardPayload.cutNode(
            kind: .astro, componentName: "Badge", deleteInverse: inverse, siteID: nil))

        #expect(payload.wouldNest(intoComponentAt: "src/components/Badge.astro"))
        #expect(payload.wouldNest(intoComponentAt: "./src/components/Badge.astro"))
        #expect(payload.wouldNest(intoComponentAt: "/src/components/Badge.astro"))
        #expect(!payload.wouldNest(intoComponentAt: "src/components/Card.astro"))
        #expect(!WYSIWYGBlockClipboardPayload.cut(node, deleteInverse: nil, siteID: nil)
            .wouldNest(intoComponentAt: "src/components/Badge.astro"))
    }
}
