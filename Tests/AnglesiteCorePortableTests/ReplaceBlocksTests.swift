import Foundation
import Testing
import AnglesiteCore

/// #2831: `replaceBlocks`, the op behind Return and Backspace in a page's text.
struct ReplaceBlocksTests {
    private static func text(_ id: BlockId, _ text: String, tag: String = "p", props: [String: PropValue] = [:]) -> BlockNode {
        BlockNode(
            id: id, kind: .text, componentName: tag, props: props, slots: [:], sourceSpan: [0, 0],
            richText: [RichTextRun(kind: .text, text: text)])
    }

    private static func component(_ op: Op) -> [String: JSONValue] {
        let message = WYSIWYGOpTranslator.translate(op, requestId: "r", path: "src/pages/index.astro", baseVersion: "v", rootId: "n0")
        guard message.op == "replaceBlocks", case .object(let component)? = message.component else { return [:] }
        return component
    }

    private static func run(_ text: String) -> JSONValue {
        .array([.object(["text": .string(text), "marks": .array([])])])
    }

    @Test("reads the engine's JSON for a split paragraph, and writes it for the sidecar")
    func splitFromTheEngine() throws {
        let json = """
        {"kind":"replaceBlocks","parentId":"n1","slot":"default",
         "removed":[{"id":"n5","kind":"text","componentName":"p","props":{"class":"lead"},"slots":{},"sourceSpan":[3,20],
                     "richText":[{"kind":"text","text":"Hello world"}]}],
         "inserted":[{"id":"n5","kind":"text","componentName":"p","props":{"class":"lead"},"slots":{},"sourceSpan":[3,20],
                      "richText":[{"kind":"text","text":"Hello"}],"attrsFrom":"n5"},
                     {"id":"block-1","kind":"text","componentName":"p","props":{},"slots":{},"sourceSpan":[0,0],"richText":[]}]}
        """
        let op = try JSONDecoder().decode(Op.self, from: Data(json.utf8))
        guard case .replaceBlocks(let parentId, _, let removed, let inserted) = op else {
            Issue.record("expected replaceBlocks, got \(op)"); return
        }
        #expect(parentId == "n1")
        #expect(removed.map(\.id) == ["n5"])
        #expect(inserted.map(\.attrsFrom) == ["n5", nil])
        #expect(try JSONDecoder().decode(Op.self, from: JSONEncoder().encode(op)) == op)

        let component = Self.component(op)
        #expect(component["path"] == .string("src/pages/index.astro"))
        #expect(component["baseVersion"] == .string("v"))
        #expect(component["nodeIds"] == .array([.string("n5")]))
        #expect(component["nodes"] == .array([
            .object(["kind": .string("element"), "tag": .string("p"), "attrsFrom": .string("n5"), "runs": Self.run("Hello")]),
            .object(["kind": .string("element"), "tag": .string("p"), "runs": .array([])]),
        ]))
    }

    @Test("an existing block goes back as it is, and a new one brings its attributes")
    func existingAndNewBlocks() {
        let picture = BlockNode(id: "n2", kind: .element, componentName: "img", props: ["src": .string("cat.jpg")], slots: [:], sourceSpan: [0, 0])
        let op = Op.replaceBlocks(
            parentId: rootParentID, slot: "main", removed: [picture, Self.text("n3", "")],
            inserted: [
                NewBlock(picture, existing: true),
                NewBlock(BlockNode(
                    id: "a", kind: .element, componentName: "img",
                    props: ["src": .string("dog.jpg"), "hidden": .null], slots: [:], sourceSpan: [0, 0])),
                NewBlock(BlockNode(id: "b", kind: .astro, componentName: "Hero", props: [:], slots: [:], sourceSpan: [0, 0])),
                NewBlock(BlockNode(
                    id: "c", kind: .astro, componentName: "Callout", props: ["variant": .string("tip")], slots: [:],
                    sourceSpan: [0, 0], manifestName: "Callout")),
            ])
        #expect(Self.component(op)["nodes"] == .array([
            .object(["kind": .string("existing"), "nodeId": .string("n2")]),
            .object(["kind": .string("element"), "tag": .string("img"), "attrs": .object(["src": .string("dog.jpg")])]),
            .object(["kind": .string("component"), "tag": .string("Hero"), "componentPath": .string("src/components/Hero.astro")]),
            .object(["kind": .string("component"), "manifestBlock": .string("Callout"), "attrs": .object(["variant": .string("tip")])]),
        ]))
    }

    @Test("a list from the / menu brings its first item, in the engine's JSON and on the page")
    func newBlockWithBlocksInside() async throws {
        let json = """
        {"kind":"replaceBlocks","parentId":"__root__","slot":"default",
         "removed":[{"id":"a","kind":"text","componentName":"p","props":{},"slots":{},"sourceSpan":[0,0],"richText":[]}],
         "inserted":[{"id":"u","kind":"element","componentName":"ul","props":{},"slots":{},"sourceSpan":[0,0],
                      "children":[{"id":"l","kind":"text","componentName":"li","props":{},"slots":{},"sourceSpan":[0,0],"richText":[]}]}]}
        """
        let op = try JSONDecoder().decode(Op.self, from: Data(json.utf8))
        #expect(try JSONDecoder().decode(Op.self, from: JSONEncoder().encode(op)) == op)
        #expect(Self.component(op)["nodes"] == .array([
            .object(["kind": .string("element"), "tag": .string("ul"), "children": .array([
                .object(["kind": .string("element"), "tag": .string("li"), "runs": .array([])]),
            ])]),
        ]))
        let page = BlockModel(path: "p", version: "v0", rootIds: ["a"], blocks: ["a": Self.text("a", "")])
        guard case .applied(let model) = await StubWYSIWYGHostTransport(model: page)
            .sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op)) else {
            Issue.record("expected .applied"); return
        }
        #expect(model.rootIds == ["u"])
        #expect(model.blocks["u"]?.slots == ["default": ["l"]])
        #expect(model.blocks["l"]?.componentName == "li")
    }

    @Test("the items of a list go back as they are when one of them leaves it")
    func existingBlocksInsideNewOnes() async throws {
        func item(_ id: BlockId) -> BlockNode { Self.text(id, id, tag: "li") }
        func list(_ id: BlockId, _ items: [BlockId]) -> BlockNode {
            BlockNode(id: id, kind: .element, componentName: "ul", props: [:], slots: ["default": items], sourceSpan: [0, 0])
        }
        let page = BlockModel(
            path: "p", version: "v0", rootIds: ["u"],
            blocks: ["u": list("u", ["a", "b", "c"]), "a": item("a"), "b": item("b"), "c": item("c")])
        let op = Op.replaceBlocks(
            parentId: rootParentID, slot: "default", removed: [list("u", ["a", "b", "c"])],
            inserted: [
                NewBlock(list("u", []), attrsFrom: "u", children: [NewBlock(item("a"), existing: true)]),
                NewBlock(Self.text("new", "b")),
                NewBlock(list("tail", []), attrsFrom: "u", children: [NewBlock(item("c"), existing: true)]),
            ])
        guard case .array(let nodes)? = Self.component(op)["nodes"], case .object(let first)? = nodes.first else {
            Issue.record("expected nodes"); return
        }
        #expect(first["children"] == .array([.object(["kind": .string("existing"), "nodeId": .string("a")])]))
        guard case .applied(let model) = await StubWYSIWYGHostTransport(model: page)
            .sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op)) else {
            Issue.record("expected .applied"); return
        }
        #expect(model.rootIds == ["u", "new", "tail"])
        #expect(model.blocks["u"]?.slots == ["default": ["a"]])
        #expect(model.blocks["tail"]?.slots == ["default": ["c"]])
        #expect(model.blocks["c"] == item("c"))
    }

    @Test("finds the new id of a block that an op put on the page")
    func placedId() {
        func page(_ children: [BlockNode]) -> BlockModel {
            let section = BlockNode(id: "n1", kind: .element, componentName: "section", props: [:], slots: ["default": children.map(\.id)], sourceSpan: [0, 0])
            return BlockModel(path: "p", version: "v", rootIds: ["n1"], blocks: Dictionary(uniqueKeysWithValues: ([section] + children).map { ($0.id, $0) }))
        }
        let split = Self.text("n3", "Hello world")
        let before = page([Self.text("n2", "One"), split, Self.text("n4", "Last")])
        let after = page([Self.text("n2", "One"), Self.text("n3", "Hello"), Self.text("n4", "world"), Self.text("n5", "Last")])
        let op = Op.replaceBlocks(
            parentId: "n1", slot: "default", removed: [split],
            inserted: [NewBlock(Self.text("n3", "Hello"), attrsFrom: "n3"), NewBlock(Self.text("block-1", "world"), attrsFrom: "n3")])
        #expect(after.placedId(of: "block-1", by: op, on: before) == "n4")
        #expect(after.placedId(of: "n3", by: op, on: before) == "n3")
        #expect(after.placedId(of: "n2", by: op, on: before) == nil)
        #expect(before.children(of: rootParentID, slot: "main") == ["n1"])

        // A block in a new block: the first item of a new list.
        func list(_ id: BlockId, _ item: BlockId) -> BlockNode {
            BlockNode(id: id, kind: .element, componentName: "ul", props: [:], slots: ["default": [item]], sourceSpan: [0, 0])
        }
        var listed = page([Self.text("n2", "One"), list("n3", "n4"), Self.text("n5", "Last")])
        listed.blocks["n4"] = Self.text("n4", "", tag: "li")
        let toList = Op.replaceBlocks(
            parentId: "n1", slot: "default", removed: [split],
            inserted: [NewBlock(list("block-2", "block-3"), children: [NewBlock(Self.text("block-3", "", tag: "li"))])])
        #expect(listed.placedId(of: "block-3", by: toList, on: before) == "n4")
        #expect(listed.placedId(of: "block-2", by: toList, on: before) == "n3")
    }

    @Test("the inverse puts the old blocks back")
    func inverseRestores() async {
        let first = Self.text("a", "One")
        let second = Self.text("b", "Two", tag: "h2")
        let section = BlockNode(id: "s", kind: .element, componentName: "section", props: [:], slots: ["default": ["a", "b"]], sourceSpan: [0, 0])
        let page = BlockModel(path: "p", version: "v0", rootIds: ["s"], blocks: ["s": section, "a": first, "b": second])
        let transport = StubWYSIWYGHostTransport(model: page)
        let op = Op.replaceBlocks(
            parentId: "s", slot: "default", removed: [first, second],
            inserted: [NewBlock(Self.text("a", "OneTwo"), attrsFrom: "a")])

        guard case .applied(let joined) = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op)) else {
            Issue.record("expected .applied"); return
        }
        #expect(joined.blocks["s"]?.slots["default"] == ["a"])
        #expect(joined.blocks["b"] == nil)
        let undo = OpEnvelope(id: "2", targetVersion: joined.version, op: WYSIWYGOpInverter.invert(op))
        guard case .applied(let restored) = await transport.sendOp(undo) else {
            Issue.record("expected .applied"); return
        }
        #expect(restored.blocks == page.blocks)
        #expect(restored.rootIds == page.rootIds)
    }

    @Test("blocks that don't follow each other are refused")
    func refusesBlocksApart() async {
        let blocks = ["a", "b", "c"].map { Self.text($0, $0) }
        let page = BlockModel(path: "p", version: "v0", rootIds: ["a", "b", "c"], blocks: Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) }))
        let transport = StubWYSIWYGHostTransport(model: page)
        let op = Op.replaceBlocks(parentId: rootParentID, slot: "main", removed: [blocks[0], blocks[2]], inserted: [NewBlock(blocks[0])])
        guard case .rejected(.invalidTarget, _, _) = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op)) else {
            Issue.record("expected .rejected"); return
        }
    }
}
