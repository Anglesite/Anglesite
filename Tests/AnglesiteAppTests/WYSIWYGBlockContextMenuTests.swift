import Testing
import AppKit
@testable import AnglesiteAppCore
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

    @Test("Turn Into lists the text blocks, marks the current one, and is only for text")
    func turnInto() throws {
        func block(_ id: BlockId, _ tag: String, kind: BlockKind = .text, holds: [BlockId] = [], locked: Bool? = nil) -> BlockNode {
            BlockNode(
                id: id, kind: kind, componentName: tag, props: [:], slots: holds.isEmpty ? [:] : ["default": holds],
                sourceSpan: [0, 0], textLocked: locked)
        }
        let blocks = [
            block("b1", "h2"), block("b2", "img", kind: .element), block("b3", "p", locked: true),
            block("list", "ul", kind: .element, holds: ["b4", "b5"]), block("b4", "li"),
            block("b5", "li", kind: .element, holds: ["inner"]), block("inner", "ul", kind: .element, holds: ["b6", "b9"]), block("b6", "li"), block("b9", "li"),
            block("steps", "Steps", kind: .astro, holds: ["s1", "s2"]), block("s1", "li"), block("s2", "li"),
            block("quote", "blockquote", kind: .element, holds: ["b7", "b8"]), block("b7", "p"), block("b8", "h3"),
        ]
        let initial = BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["b1", "b2", "b3", "list", "quote", "steps"],
            blocks: Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) }))
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        func choices(_ id: BlockId) -> [NSMenuItem]? {
            WYSIWYGBlockContextMenu.build(for: id, controller: controller).items.first { $0.title == "Turn Into" }?.submenu?.items
        }

        let heading = try #require(choices("b1"))
        #expect(heading.map(\.title) == ["Paragraph", "Heading", "Subheading", "Bulleted List", "Numbered List", "Quote"])
        #expect(heading.filter { $0.state == .on }.map(\.title) == ["Heading"])
        #expect(heading.allSatisfy { $0.isEnabled })
        #expect(choices("b2") == nil)
        #expect(choices("b3") == nil)
        #expect(choices("b4")?.filter { $0.isEnabled }.map(\.title) == ["Paragraph"])
        #expect(choices("b6")?.contains { $0.isEnabled } == false) // in a list in a list
        #expect(choices("b7")?.filter { $0.state == .on }.map(\.title) == ["Quote"])
        #expect(choices("b7")?.allSatisfy { $0.isEnabled } == true)
        #expect(choices("b8")?.filter { !$0.isEnabled }.map(\.title) == ["Quote"])

        // Format ▸ Text ▸ Increase and Decrease Indent Level.
        #expect(["b1", "b4", "b6", "b7", "b9", "s2"].filter { controller.canIndent($0, outward: false) } == ["b9"])
        #expect(["b1", "b4", "b6", "b7", "b9"].filter { controller.canIndent($0, outward: true) } == ["b6", "b9"])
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
