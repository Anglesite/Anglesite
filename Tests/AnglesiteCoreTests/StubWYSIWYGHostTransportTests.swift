import Testing
@testable import AnglesiteCore

@Suite("StubWYSIWYGHostTransport")
struct StubWYSIWYGHostTransportTests {
    static func emptyModel() -> BlockModel {
        BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
    }

    @Test("rejects an op targeting a stale version")
    func rejectsStaleVersion() async {
        let transport = StubWYSIWYGHostTransport(model: Self.emptyModel())
        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0]))
        let result = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "wrong-version", op: op))
        guard case .rejected(let reason, _, let freshModel) = result else {
            Issue.record("expected .rejected, got \(result)")
            return
        }
        #expect(reason == .versionMismatch)
        #expect(freshModel?.version == "v0")
    }

    @Test("applies insertBlock at the page root and bumps the version")
    func appliesInsertAtRoot() async {
        let transport = StubWYSIWYGHostTransport(model: Self.emptyModel())
        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0]))
        let result = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op))
        guard case .applied(let model) = result else {
            Issue.record("expected .applied, got \(result)")
            return
        }
        #expect(model.rootIds == ["b1"])
        #expect(model.blocks["b1"]?.componentName == "p")
        #expect(model.version != "v0")
    }

    @Test("deleteBlock removes the block and its root entry")
    func appliesDelete() async {
        let inserted = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let seeded = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": inserted])
        let transport = StubWYSIWYGHostTransport(model: seeded)
        let op = Op.deleteBlock(parentId: rootParentID, slot: "main", index: 0, blockId: "b1", block: inserted)
        let result = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op))
        guard case .applied(let model) = result else {
            Issue.record("expected .applied, got \(result)")
            return
        }
        #expect(model.rootIds.isEmpty)
        #expect(model.blocks["b1"] == nil)
    }

    @Test("deleteBlock targeting an unknown block is rejected as invalid-target")
    func rejectsInvalidTarget() async {
        let transport = StubWYSIWYGHostTransport(model: Self.emptyModel())
        let ghost = BlockNode(id: "ghost", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let op = Op.deleteBlock(parentId: rootParentID, slot: "main", index: 0, blockId: "ghost", block: ghost)
        let result = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op))
        guard case .rejected(let reason, _, _) = result else {
            Issue.record("expected .rejected, got \(result)")
            return
        }
        #expect(reason == .invalidTarget)
    }

    // #2351: a duplicate gets its own copy of every descendant. Copying `slots` as is made the
    // original and the copy share children.
    @Test("a duplicate deep-copies the subtree with fresh ids")
    func duplicateDeepCopiesSubtree() async throws {
        let em = BlockNode(id: "em", kind: .text, componentName: "em", props: [:], slots: [:], sourceSpan: [0, 0])
        let p = BlockNode(id: "p", kind: .text, componentName: "p", props: [:], slots: ["default": ["em"]], sourceSpan: [0, 0])
        let h2 = BlockNode(id: "h2", kind: .text, componentName: "h2", props: [:], slots: [:], sourceSpan: [0, 0])
        let section = BlockNode(id: "s", kind: .element, componentName: "section", props: ["class": .string("hero")], slots: ["default": ["h2", "p"]], sourceSpan: [0, 0])
        let seeded = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["s"], blocks: ["s": section, "h2": h2, "p": p, "em": em])
        let transport = StubWYSIWYGHostTransport(model: seeded)

        let content = BlockNodeContent(kind: section.kind, componentName: section.componentName, props: section.props, slots: section.slots, sourceSpan: section.sourceSpan, duplicateOf: "s")
        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 1, newId: "s2", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op))
        guard case .applied(let model) = result else {
            Issue.record("expected .applied, got \(result)")
            return
        }
        #expect(model.rootIds == ["s", "s2"])
        let copy = try #require(model.blocks["s2"])
        let copyChildren = try #require(copy.slots["default"])
        #expect(copyChildren.count == 2)
        #expect(Set(copyChildren).isDisjoint(with: ["h2", "p"]))
        #expect(copyChildren.compactMap { model.blocks[$0]?.componentName } == ["h2", "p"])
        let copiedP = try #require(model.blocks[copyChildren[1]])
        let copiedEm = try #require(copiedP.slots["default"]?.first)
        #expect(copiedEm != "em")
        #expect(model.blocks[copiedEm]?.componentName == "em")
        // The original is untouched.
        #expect(model.blocks["s"]?.slots["default"] == ["h2", "p"])
        #expect(model.blocks["p"]?.slots["default"] == ["em"])
    }

    @Test("a plain insert (undo of a delete) keeps the given child ids")
    func plainInsertKeepsChildIds() async {
        let child = BlockNode(id: "c", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let seeded = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: ["c": child])
        let transport = StubWYSIWYGHostTransport(model: seeded)
        let content = BlockNodeContent(kind: .element, componentName: "section", props: [:], slots: ["default": ["c"]], sourceSpan: [0, 0])
        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "s", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op))
        guard case .applied(let model) = result else {
            Issue.record("expected .applied, got \(result)")
            return
        }
        #expect(model.blocks["s"]?.slots["default"] == ["c"])
    }

    // #2351 review: Duplicate → Undo → Redo on the stub, with the client-side inverse the
    // controller registers for a non-invertible transport. The original's subtree must stay as it
    // was the whole time, and the redone copy must again have children of its own. (The stub's
    // deleteBlock keeps descendants in `blocks`, as it does for any delete, so that undoing a
    // delete can reinsert the block with its child ids.)
    @Test("Duplicate, Undo, Redo leaves the original's subtree untouched")
    func duplicateUndoRedoKeepsOriginal() async throws {
        let h2 = BlockNode(id: "h2", kind: .text, componentName: "h2", props: [:], slots: [:], sourceSpan: [0, 0])
        let section = BlockNode(id: "s", kind: .element, componentName: "section", props: [:], slots: ["default": ["h2"]], sourceSpan: [0, 0])
        let seeded = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["s"], blocks: ["s": section, "h2": h2])
        let transport = StubWYSIWYGHostTransport(model: seeded)

        let content = BlockNodeContent(kind: .element, componentName: "section", props: [:], slots: ["default": ["h2"]], sourceSpan: [0, 0], duplicateOf: "s")
        let duplicate = Op.insertBlock(parentId: rootParentID, slot: "main", index: 1, newId: "s2", block: content)

        guard case .applied(let afterDuplicate) = await transport.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: duplicate)) else {
            Issue.record("duplicate was not applied"); return
        }
        let undo = WYSIWYGOpInverter.invert(duplicate)
        guard case .applied(let afterUndo) = await transport.sendOp(OpEnvelope(id: "2", targetVersion: afterDuplicate.version, op: undo)) else {
            Issue.record("undo was not applied"); return
        }
        #expect(afterUndo.rootIds == ["s"])
        #expect(afterUndo.blocks["s2"] == nil)
        #expect(afterUndo.blocks["s"] == section)
        #expect(afterUndo.blocks["h2"] == h2)

        guard case .applied(let afterRedo) = await transport.sendOp(OpEnvelope(id: "3", targetVersion: afterUndo.version, op: duplicate)) else {
            Issue.record("redo was not applied"); return
        }
        #expect(afterRedo.rootIds == ["s", "s2"])
        let redoneChildren = try #require(afterRedo.blocks["s2"]?.slots["default"])
        #expect(redoneChildren.count == 1)
        #expect(redoneChildren.first != "h2")
        #expect(afterRedo.blocks["s"] == section)
        #expect(afterRedo.blocks["h2"] == h2)
    }
}
