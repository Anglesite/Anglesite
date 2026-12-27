import Testing
import AppKit
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// Cut / Paste and undo in the Component Editor outline (#2316): the keyboard way to move a node
/// far, into another parent, or to another component or page, without a drag (WCAG 2.2 SC 2.5.7).
@Suite("Component Editor outline Cut / Paste (#2316)")
@MainActor
struct OutlineCutPasteTests {
    private static let componentPath = "src/components/Card.astro"
    private let blockType = NSPasteboard.PasteboardType(WYSIWYGBlockClipboardPayload.pasteboardType)

    /// Answers every write with `reply(message)` and records what it was sent.
    @MainActor final class ScriptedRouter: EditRouter {
        var messages: [EditMessage] = []
        var reply: (EditMessage) -> EditReply
        init(reply: @escaping (EditMessage) -> EditReply) { self.reply = reply }
        func apply(_ message: EditMessage) async -> EditReply {
            messages.append(message)
            return reply(message)
        }
    }

    /// A flat template: n0 → one childless node per tag, numbered n1, n2, … the way the sidecar
    /// renumbers after each write. A tag starting with an upper-case letter is a component.
    static func freshModel(version: String, tags: [String]) throws -> ComponentModel {
        let children = tags.enumerated().map { index, tag in
            let kind = tag.first?.isUppercase == true ? "component" : "element"
            return #"{"id": "n\#(index + 1)", "kind": "\#(kind)", "tag": "\#(tag)", "attrs": [], "span": [0, 0], "loc": null, "children": []}"#
        }
        let json = """
        {"version": "\(version)", "path": "\(componentPath)",
         "template": {"id": "n0", "kind": "fragment", "tag": null, "attrs": [], "span": [0, 200], "loc": null,
          "children": [\(children.joined(separator: ","))]},
         "frontmatter": null, "styles": [], "clientScript": null}
        """
        return try JSONDecoder().decode(ComponentModel.self, from: Data(json.utf8))
    }

    /// The sidecar's reversal of a delete: re-insert the raw markup with its imports.
    static func reinsert(markup: String, imports: [JSONValue] = [], version: String = "v2") -> JSONValue {
        .object([
            "path": .string(componentPath), "baseVersion": .string(version), "parentId": .string("n0"), "index": .int(2),
            "node": .object(["kind": .string("raw"), "markup": .string(markup), "imports": .array(imports)]),
        ])
    }

    /// Fixture (`ComponentEditorModelDraftStateTests.fixtureJSON`):
    /// n0 → [n1 section → [n2 p, n3 span], n4 aside, n5 Badge]. `siteID` is the open site.
    /// `nodeSource` answers `get_node_source` (Copy); every other tool gets the fixture model.
    private func loadedModel(
        router: EditRouter, siteID: String = "site-a",
        nodeSource: @escaping @Sendable (JSONValue) -> MCPClient.ToolCallResult = { _ in
            MCPClient.ToolCallResult(content: [.init(type: "text", text: "no get_node_source here")], isError: true)
        }
    ) async -> ComponentEditorModel {
        let json = ComponentEditorModelDraftStateTests.fixtureJSON
        let client = ComponentModelClient(toolCaller: { name, arguments in
            if name == "get_node_source" { return nodeSource(arguments) }
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: json)], isError: false)
        })
        let root = URL(fileURLWithPath: "/tmp/anglesite-outline-cut-\(UUID().uuidString)")
        let site = CurrentSite(id: siteID, packageURL: root, sourceDirectory: root)
        let context = ComponentEditorContext(
            baseURL: nil, modelClient: client, sourceRoot: root, site: site, editRouter: router)
        let file = FileRef(url: root.appending(path: Self.componentPath), group: .components, name: "Card.astro")
        let model = ComponentEditorModel(file: file, context: context)
        await model.load()
        return model
    }

    /// Cutting n4 (`<aside></aside>`) answers with the tree without it and the reinsert reversal.
    private func cutAsideRouter() throws -> ScriptedRouter {
        let afterCut = try Self.freshModel(version: "v2", tags: ["section", "Badge"])
        return ScriptedRouter { _ in
            EditReply(id: "x", status: .applied, message: nil, model: afterCut,
                      inverseOp: "insertBlock", inverseComponent: Self.reinsert(markup: "<aside></aside>"))
        }
    }

    @Test("Cut removes the node, clears the selection, and writes its markup as text and as a block")
    func cutWritesPasteboard() async throws {
        let router = try cutAsideRouter()
        let model = await loadedModel(router: router)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.selectedNodeID = "n4"

        let cut = await model.cutNode("n4", pasteboard: pasteboard)

        #expect(cut)
        #expect(router.messages.map(\.op) == [EditMessage.Op.removeNode])
        #expect(model.selectedNodeID == nil)
        #expect(pasteboard.string(forType: .string) == "<aside></aside>")
        let payload = try #require(pasteboard.data(forType: blockType).flatMap(WYSIWYGBlockClipboardPayload.decode))
        #expect(payload.siteID == "site-a")
        #expect(payload.content.markup == "<aside></aside>")
    }

    @Test("the template root can't be cut, and nothing is sent")
    func rootCantBeCut() async throws {
        let router = try cutAsideRouter()
        let model = await loadedModel(router: router)

        #expect(!model.canCutNode("n0"))
        #expect(!model.canCutNode(nil))
        #expect(model.canCutNode("n4"))
        #expect(!(await model.cutNode("n0", pasteboard: NSPasteboard.withUniqueName())))
        #expect(router.messages.isEmpty)
    }

    @Test("a Cut whose reply has no reversal says so without promising Undo, and leaves the pasteboard alone")
    func cutWithoutMarkup() async {
        let router = ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) }
        let model = await loadedModel(router: router)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)

        let cut = await model.cutNode("n4", pasteboard: pasteboard)

        #expect(cut)
        // No reversal in the reply means no undo step, so the message must not promise one.
        #expect(model.outlineError?.summary == "The item was removed but couldn't be copied.")
        #expect(pasteboard.string(forType: .string) == "before")
    }

    @Test("a Cut of a node that isn't selected clears the selection, whose id now names another node")
    func cutClearsUnrelatedSelection() async throws {
        let model = await loadedModel(router: try cutAsideRouter())
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.selectedNodeID = "n5" // Badge; after the aside is cut, "n5" no longer exists and Badge is "n2"

        await model.cutNode("n4", pasteboard: pasteboard)

        #expect(model.selectedNodeID == nil)
    }

    @Test("Paste inserts the markup and imports after the selected node, and selects the new node")
    func pasteAfterSelection() async throws {
        let afterPaste = try Self.freshModel(version: "v3", tags: ["section", "aside", "p", "Badge"])
        let router = ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil, model: afterPaste) }
        let model = await loadedModel(router: router)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let imports: [JSONValue] = [.object(["localName": .string("Pill"), "componentPath": .string("src/components/Pill.astro")])]
        let payload = try #require(WYSIWYGBlockClipboardPayload.cutNode(
            kind: .element, componentName: "p",
            deleteInverse: WireInverse(op: "insertBlock", component: Self.reinsert(markup: "<p><Pill /></p>", imports: imports)),
            siteID: "site-a"))
        pasteboard.clearContents()
        pasteboard.setData(try #require(payload.encoded()), forType: blockType)
        model.selectedNodeID = "n4"

        #expect(model.canPasteNode(pasteboard: pasteboard))
        let pasted = await model.pasteNode(pasteboard: pasteboard)

        #expect(pasted)
        let message = try #require(router.messages.last)
        #expect(message.op == EditMessage.Op.insertNode)
        guard case .object(let fields)? = message.component, case .object(let node)? = fields["node"] else {
            Issue.record("insert-node has no node"); return
        }
        #expect(fields["parentId"] == .string("n0"))
        #expect(fields["index"] == .int(2))
        #expect(node["kind"] == .string("raw"))
        #expect(node["markup"] == .string("<p><Pill /></p>"))
        #expect(model.selectedNodeID == "n3")
    }

    @Test("Paste refuses a block from another site, and a component's own use inside itself")
    func pasteRefusals() async throws {
        let router = ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) }
        let model = await loadedModel(router: router)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        func put(siteID: String, imports: [JSONValue]) throws {
            let payload = try #require(WYSIWYGBlockClipboardPayload.cutNode(
                kind: .astro, componentName: "Card",
                deleteInverse: WireInverse(op: "insertBlock", component: Self.reinsert(markup: "<Card />", imports: imports)),
                siteID: siteID))
            pasteboard.clearContents()
            pasteboard.setData(try #require(payload.encoded()), forType: blockType)
        }

        try put(siteID: "site-b", imports: [])
        #expect(!model.canPasteNode(pasteboard: pasteboard))

        try put(siteID: "site-a", imports: [.object(["localName": .string("Card"), "componentPath": .string(Self.componentPath)])])
        #expect(!model.canPasteNode(pasteboard: pasteboard))
        #expect(!(await model.pasteNode(pasteboard: pasteboard)))
        #expect(router.messages.isEmpty)
    }

    @Test("a Paste the sidecar refuses because the component would contain itself says so (#2625)")
    func pasteNestsItselfThroughAnotherComponent() async throws {
        // `<Pill />` passes the app's direct check; only the sidecar can see that Pill uses Card.
        let router = ScriptedRouter { _ in
            EditReply(id: "x", status: .failed,
                      message: "inserting this would put src/components/Card.astro inside itself",
                      reason: "nests-itself")
        }
        let model = await loadedModel(router: router)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let imports: [JSONValue] = [.object(["localName": .string("Pill"), "componentPath": .string("src/components/Pill.astro")])]
        let payload = try #require(WYSIWYGBlockClipboardPayload.cutNode(
            kind: .astro, componentName: "Pill",
            deleteInverse: WireInverse(op: "insertBlock", component: Self.reinsert(markup: "<Pill />", imports: imports)),
            siteID: "site-a"))
        pasteboard.clearContents()
        pasteboard.setData(try #require(payload.encoded()), forType: blockType)

        #expect(model.canPasteNode(pasteboard: pasteboard))
        #expect(!(await model.pasteNode(pasteboard: pasteboard)))

        #expect(router.messages.count == 1)
        #expect(!model.conflict)
        // Shown in the outline, where the owner pasted, with the sidecar's reason under Details.
        #expect(model.writeError == nil)
        let error = try #require(model.outlineError)
        #expect(error.summary.contains("a component can't contain itself"))
        #expect(error.detail?.contains("reason: nests-itself") == true)
    }

    @Test("a stale Paste shows the conflict, not an older error left in writeError")
    func stalePasteDoesNotReportOldError() async throws {
        let router = ScriptedRouter { _ in EditReply(id: "x", status: .failed, message: "changed", reason: "stale") }
        let model = await loadedModel(router: router)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let payload = try #require(WYSIWYGBlockClipboardPayload.cutNode(
            kind: .element, componentName: "p",
            deleteInverse: WireInverse(op: "insertBlock", component: Self.reinsert(markup: "<p></p>")),
            siteID: "site-a"))
        pasteboard.clearContents()
        pasteboard.setData(try #require(payload.encoded()), forType: blockType)
        model.writeError = OwnerFacingCopy.Failure(summary: "An older style error.", detail: nil)

        #expect(!(await model.pasteNode(pasteboard: pasteboard)))

        #expect(model.conflict)
        #expect(model.outlineError == nil)
        #expect(model.writeError == nil)
    }

    @Test("Undo Cut replays the sidecar's reinsert, verbatim")
    func undoCut() async throws {
        let router = try cutAsideRouter()
        let model = await loadedModel(router: router)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        model.undoCoordinator.undoManager = undoManager
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        await model.cutNode("n4", pasteboard: pasteboard)
        #expect(undoManager.undoActionName == "Cut")
        undoManager.undo()
        await model.undoCoordinator.pendingPerform?.value

        // The sidecar reverses `remove-node` with `insertBlock`, the same as `deleteBlock`
        // (anglesite-skills `server/component-structure-edit.mjs`, one resolver for both).
        let replay = try #require(router.messages.last)
        #expect(replay.op == "insertBlock")
        #expect(replay.component == Self.reinsert(markup: "<aside></aside>"))
        #expect(undoManager.canRedo)
    }

    @Test("a write with no undo, like a style edit, drops the outline's undo steps")
    func plainWriteDropsUndo() async throws {
        let router = try cutAsideRouter()
        let model = await loadedModel(router: router)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoCoordinator.undoManager = undoManager

        await model.cutNode("n4", pasteboard: NSPasteboard.withUniqueName())
        #expect(undoManager.canUndo)
        router.reply = { _ in EditReply(id: "x", status: .applied, message: nil) }
        await model.setAttr(nodeId: "n1", name: "class", value: nil)

        #expect(!undoManager.canUndo)
    }

    // MARK: - Delete

    @Test("Delete removes the node, clears the selection, and is undoable as \"Delete\"")
    func deleteNode() async throws {
        let router = try cutAsideRouter()
        let model = await loadedModel(router: router)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoCoordinator.undoManager = undoManager
        model.selectedNodeID = "n4"

        let deleted = await model.deleteNode("n4")

        #expect(deleted)
        #expect(router.messages.map(\.op) == [EditMessage.Op.removeNode])
        #expect(model.selectedNodeID == nil)
        #expect(undoManager.undoActionName == "Delete")
        undoManager.undo()
        await model.undoCoordinator.pendingPerform?.value
        #expect(router.messages.last?.op == "insertBlock")
    }

    @Test("the template root can't be deleted, and nothing is sent")
    func rootCantBeDeleted() async throws {
        let router = try cutAsideRouter()
        let model = await loadedModel(router: router)

        #expect(!model.canDeleteNode("n0"))
        #expect(!model.canDeleteNode(nil))
        #expect(model.canDeleteNode("n5"))
        #expect(!(await model.deleteNode("n0")))
        #expect(router.messages.isEmpty)
    }

    // MARK: - Copy

    nonisolated private static func nodeSourceReply(_ markup: String, imports: String = "[]") -> MCPClient.ToolCallResult {
        let text = #"{"type":"anglesite:node-source","path":"src/components/Card.astro","nodeId":"n5","version":"v1","markup":"\#(markup)","imports":\#(imports)}"#
        return MCPClient.ToolCallResult(content: [.init(type: "text", text: text)], isError: false)
    }

    @Test("Copy reads the node from the sidecar, writes it like a Cut, and changes nothing")
    func copyWritesPasteboard() async throws {
        let router = ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) }
        let model = await loadedModel(router: router, nodeSource: { arguments in
            guard case .object(let args) = arguments, args["nodeId"] == .string("n5"), args["baseVersion"] == .string("v1") else {
                return MCPClient.ToolCallResult(content: [.init(type: "text", text: "wrong arguments")], isError: true)
            }
            return Self.nodeSourceReply("<Badge />", imports: #"[{"localName":"Badge","componentPath":"src/components/Badge.astro"}]"#)
        })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.selectedNodeID = "n5"

        let copied = await model.copyNode("n5", pasteboard: pasteboard)

        #expect(copied)
        #expect(router.messages.isEmpty)
        #expect(model.selectedNodeID == "n5")
        #expect(pasteboard.string(forType: .string) == "<Badge />")
        let payload = try #require(pasteboard.data(forType: blockType).flatMap(WYSIWYGBlockClipboardPayload.decode))
        #expect(payload.siteID == "site-a")
        #expect(payload.content.imports == [.init(localName: "Badge", componentPath: "src/components/Badge.astro")])
        #expect(model.canPasteNode(pasteboard: pasteboard))
    }

    @Test("a failed Copy leaves the pasteboard alone and says so")
    func copyFailure() async {
        let model = await loadedModel(router: ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)

        let copied = await model.copyNode("n5", pasteboard: pasteboard)

        #expect(!copied)
        #expect(model.outlineError?.summary == "The item couldn't be copied.")
        #expect(model.writeError == nil)
        #expect(pasteboard.string(forType: .string) == "before")
    }

    @Test("a stale Copy reloads and shows the conflict, since the id may name another node")
    func copyStale() async {
        let model = await loadedModel(router: ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) }, nodeSource: { _ in
            MCPClient.ToolCallResult(content: [.init(type: "text", text: #"{"type":"anglesite:node-source-failed","reason":"stale","detail":"changed"}"#)], isError: true)
        })

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)

        let copied = await model.copyNode("n5", pasteboard: pasteboard)

        #expect(!copied)
        #expect(model.conflict)
        #expect(model.outlineError == nil)
        #expect(model.writeError == nil)
        #expect(pasteboard.string(forType: .string) == "before")
    }

    /// Lets one test switch `get_node_source` from failing to working.
    final class Switch: @unchecked Sendable { var works = false }

    @Test("a Copy that works after one that failed clears the outline's error")
    func copyClearsEarlierError() async {
        let toggle = Switch()
        let model = await loadedModel(router: ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) }, nodeSource: { _ in
            toggle.works ? Self.nodeSourceReply("<aside></aside>")
                : MCPClient.ToolCallResult(content: [.init(type: "text", text: "Unknown tool")], isError: true)
        })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        #expect(!(await model.copyNode("n4", pasteboard: pasteboard)))
        #expect(model.outlineError != nil)
        toggle.works = true
        #expect(await model.copyNode("n4", pasteboard: pasteboard))

        #expect(model.outlineError == nil)
    }

    @Test("a failed menu Copy puts back a clipboard that was cleared, but never over new content")
    func copyRestoresSnapshot() async {
        let model = await loadedModel(router: ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)

        // As if SwiftUI cleared the pasteboard after the handler took its snapshot.
        var snapshot = PasteboardSnapshot(pasteboard)
        pasteboard.clearContents()
        await model.copyNode("n5", pasteboard: pasteboard, snapshot: snapshot)
        #expect(pasteboard.string(forType: .string) == "before")

        // Another app wrote meanwhile: keep its content.
        snapshot = PasteboardSnapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("other app", forType: .string)
        await model.copyNode("n5", pasteboard: pasteboard, snapshot: snapshot)
        #expect(pasteboard.string(forType: .string) == "other app")
    }

    @Test("the template root can't be copied")
    func rootCantBeCopied() async {
        let model = await loadedModel(router: ScriptedRouter { _ in EditReply(id: "x", status: .applied, message: nil) })
        #expect(!model.canCopyNode("n0"))
        #expect(!model.canCopyNode(nil))
        #expect(model.canCopyNode("n5"))
    }
}
