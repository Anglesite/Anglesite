import Testing
import AppKit
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

@Suite("WYSIWYGBlockContextMenu")
@MainActor
struct WYSIWYGBlockContextMenuTests {
    @Test("builds a menu with Duplicate and Delete items targeting the given block")
    func buildsDuplicateAndDelete() {
        let node = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": node])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        let menu = WYSIWYGBlockContextMenu.build(for: "b1", controller: controller)

        let titles = menu.items.map(\.title)
        #expect(titles.contains("Duplicate"))
        #expect(titles.contains("Delete"))
    }

    private func block(
        _ id: BlockId, _ tag: String, kind: BlockKind = .text, holds: [BlockId] = [], locked: Bool? = nil, runs: [RichTextRun]? = nil
    ) -> BlockNode {
        BlockNode(
            id: id, kind: kind, componentName: tag, props: [:], slots: holds.isEmpty ? [:] : ["default": holds],
            sourceSpan: [0, 0], richText: runs, textLocked: locked)
    }

    private func controller(roots: [BlockId], _ blocks: [BlockNode]) -> WYSIWYGCanvasController {
        let initial = BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: roots,
            blocks: Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) }))
        return WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
    }

    @Test("Format lists the text types that apply, marks the current one, and is only for text")
    func textTypes() throws {
        let controller = controller(roots: ["b1", "b2", "b3", "list", "quote", "steps"], [
            block("b1", "h2"), block("b2", "img", kind: .element), block("b3", "p", locked: true),
            block("list", "ul", kind: .element, holds: ["b4", "b5"]), block("b4", "li"),
            block("b5", "li", kind: .element, holds: ["inner"]), block("inner", "ol", kind: .element, holds: ["b6", "b9"]), block("b6", "li"), block("b9", "li"),
            block("steps", "Steps", kind: .astro, holds: ["s1", "s2"]), block("s1", "li"), block("s2", "li"),
            block("quote", "blockquote", kind: .element, holds: ["b7", "b8"]), block("b7", "p"), block("b8", "h3"),
        ])
        func choices(_ id: BlockId) -> [NSMenuItem]? {
            WYSIWYGBlockContextMenu.build(for: id, controller: controller).items.first { $0.title == "Format" }?.submenu?.items
        }

        let heading = try #require(choices("b1"))
        #expect(heading.filter { !$0.isSeparatorItem }.map(\.title) == [
            "Paragraph", "Heading 1", "Heading 2", "Heading 3", "Heading 4", "Heading 5", "Heading 6", "Blockquote",
            "Preformatted Text", "Address", "Unordered List", "Ordered List", "Description List",
        ])
        #expect(heading.filter(\.isSeparatorItem).count == 1)
        #expect(heading.filter { $0.state == .on }.map(\.title) == ["Heading 2"])
        #expect(heading.allSatisfy { $0.isEnabled || $0.isSeparatorItem })
        #expect(choices("b2") == nil)
        #expect(choices("b3") == nil)
        let item = try #require(choices("b4")).filter { !$0.isSeparatorItem }
        #expect(item.map(\.title) == ["Paragraph", "Unordered List", "Ordered List"])
        #expect(item.map(\.state) == [.off, .on, .off])
        // In a list in a list, only the kind of the inner list can change.
        #expect(choices("b6")?.map(\.title) == ["Unordered List", "Ordered List"])
        #expect(choices("b6")?.map(\.isEnabled) == [true, false])
        #expect(choices("s1") == nil)
        #expect(choices("b7")?.filter { $0.state == .on }.map(\.title) == ["Blockquote"])
        #expect(choices("b8")?.contains { $0.title == "Blockquote" } == false)

        // Format ▸ Increase and Decrease List Level.
        #expect(["b1", "b4", "b6", "b7", "b9", "s2"].filter { controller.canIndent($0, outward: false) } == ["b9"])
        #expect(["b1", "b4", "b6", "b7", "b9"].filter { controller.canIndent($0, outward: true) } == ["b6", "b9"])
    }

    @Test("a term, code and an address have a text type too")
    func otherTextTypes() {
        let link = RichTextRun(kind: .link, text: "b", href: "/b")
        let controller = controller(roots: ["terms", "mixed", "code", "linked", "address", "quote"], [
            block("terms", "dl", kind: .element, holds: ["t", "d"]), block("t", "dt"), block("d", "dd"),
            block("mixed", "dl", kind: .element, holds: ["t2", "d2", "t3", "d3"]), block("t2", "dt"), block("d2", "dd", kind: .element),
            block("t3", "dt"), block("d3", "dd"),
            block("code", "pre", runs: [.init(kind: .code, text: "a")]), block("linked", "pre", runs: [link]),
            block("address", "address"),
            block("quote", "blockquote", kind: .element, holds: ["quoted"]), block("quoted", "pre", runs: [.init(kind: .code, text: "a")]),
        ])
        #expect(["t", "d", "t2", "code", "address"].map(controller.textType(of:)) == ["dl", "dl", "dl", "pre", "address"])
        #expect(controller.canTurn("t", into: "p") && controller.canTurn("t", into: "dl"))
        #expect(!controller.canTurn("t", into: "ul") && !controller.canTurn("t2", into: "p"))
        #expect(controller.canTurn("t3", into: "p") && controller.canTurn("d3", into: "p")) // only its own group counts
        #expect(controller.canTurn("code", into: "p") && !controller.canTurn("linked", into: "p"))
        #expect(controller.canTurn("quoted", into: "p") && !controller.canTurn("quoted", into: "blockquote"))
        #expect(controller.canTurn("address", into: "h2"))
    }

    @Test("selecting Duplicate sets the controller's selection to the target block first")
    func duplicateSelectsTargetFirst() {
        let node = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": node])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        controller.selectedBlockId = nil

        let menu = WYSIWYGBlockContextMenu.build(for: "b1", controller: controller)
        let duplicateItem = menu.items.first { $0.title == "Duplicate" }
        _ = duplicateItem?.target?.perform(duplicateItem?.action, with: duplicateItem)

        #expect(controller.selectedBlockId == "b1")
    }
}
