import Foundation
import Testing
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// Insert ▸ Drawing… and a change of a drawing: what the page and the site get from the Drawing sheet.
@Suite("Drawings in the block editor")
@MainActor
final class WYSIWYGDrawingTests {
    private let shell = FakeWYSIWYGShell()
    private let page = FakeWYSIWYGPage()
    private let site = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-\(UUID().uuidString)")
    private static let drawingBlock = BlockManifest.Block(
        path: "src/components/Drawing.astro", componentName: "Drawing", name: "Drawing")

    init() throws {
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: site) }

    private func result(_ description: String, isDecorative: Bool = false) throws -> DrawingEditor.Result {
        var drawing = SVGDrawing(try SVGDocument(source: "<svg viewBox='0 0 9 9'><circle r='4'/></svg>"))
        drawing.description = description
        return .init(drawing: drawing, isDecorative: isDecorative)
    }

    /// A page with one Drawing block, `a`.
    private func makeController(
        props: [String: PropValue] = [:], blocks: [BlockManifest.Block] = [drawingBlock]
    ) -> WYSIWYGCanvasController {
        let node = BlockNode(
            id: "a", kind: .astro, componentName: "Drawing", props: props, slots: [:], sourceSpan: [0, 0], richText: nil)
        let model = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["a"], blocks: ["a": node])
        let controller = WYSIWYGCanvasController(
            initialModel: model, transport: StubWYSIWYGHostTransport(model: model), manifest: BlockManifest(blocks: blocks),
            shell: shell)
        controller.page = page
        controller.mediaSiteDirectory = site
        controller.mediaCommit = { _, _, _ in nil }
        return controller
    }

    private func text(_ value: PropValue?) -> String? { if case .string(let text)? = value { text } else { nil } }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: site.appendingPathComponent("public/images").path)) ?? []).sorted()
    }

    @Test("a new drawing is a file in the site and a block on the page, and Cancel adds nothing")
    func insert() async throws {
        let controller = makeController()
        await controller.addDrawing()
        #expect(shell.calls.contains(.drawingSheet(description: nil, isDecorative: false)))
        #expect(files().isEmpty && controller.model.rootIds == ["a"])

        shell.drawing = try result("A stand")
        await controller.addDrawing()
        #expect(page.focusCount == 2)
        let id = try #require(controller.selectedBlockId)
        let props = try #require(controller.model.blocks[id]?.props)
        #expect(files().map { "/images/\($0)" } == [text(props["src"])])
        #expect(props["description"] == .string("A stand") && props["decorative"] == nil)
    }

    @Test("a decoration says so, also on a site without the Drawing block")
    func decoration() async throws {
        shell.drawing = try result("", isDecorative: true)
        let controller = makeController()
        await controller.addDrawing(at: .init(parentId: rootParentID, slot: "default", index: 0))
        let new = try #require(controller.selectedBlockId)
        #expect(controller.model.blocks[new]?.props["decorative"] == .string("true"))

        let older = makeController(blocks: [])
        await older.addDrawing()
        let id = try #require(older.selectedBlockId)
        let block = try #require(older.model.blocks[id])
        #expect(block.componentName == "img" && block.props["alt"] == .string(""))
    }

    @Test("a changed drawing is a new file on the page, and Undo brings the old one back in one step")
    func change() async throws {
        let old = try #require(try SiteDrawing.add(
            Data("<svg viewBox='0 0 9 9'><desc>In the file</desc><rect/></svg>".utf8), siteDirectory: site))
        let controller = makeController(props: [
            "src": .string(old.assetPath), "description": .string("On the page"), "caption": .string("Ours"),
        ])
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager

        shell.drawing = try result("Two stands")
        await controller.editDrawing("a")
        #expect(shell.calls.contains(.drawingSheet(description: "On the page", isDecorative: false)))
        let props = try #require(controller.model.blocks["a"]?.props)
        #expect(text(props["src"]) != old.assetPath && props["description"] == .string("Two stands"))
        #expect(props["caption"] == .string("Ours"))
        #expect(undoManager.undoActionName == "Change Drawing")

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.blocks["a"]?.props["src"] == .string(old.assetPath))
        #expect(controller.model.blocks["a"]?.props["description"] == .string("On the page"))
        #expect(!undoManager.canUndo)
    }

    @Test("a file that isn't on the site doesn't open, and the owner reads that")
    func cannotOpen() async throws {
        shell.drawing = try result("New")
        let controller = makeController(props: ["src": .string("https://example.com/a.svg")])
        await controller.editDrawing("a")
        #expect(shell.calls == [.drawingCannotOpen])
        #expect(controller.model.version == "v0")
    }

    @Test("a drawing that can't be saved leaves the page as it is, and the owner reads why")
    func cannotSave() async throws {
        try Data().write(to: site.appendingPathComponent("public")) // a file where the folder goes
        shell.drawing = try result("A stand")
        let controller = makeController()
        await controller.addDrawing()
        #expect(controller.dropFailure?.summary == "not saved")
        #expect(controller.model.version == "v0")
    }
}
