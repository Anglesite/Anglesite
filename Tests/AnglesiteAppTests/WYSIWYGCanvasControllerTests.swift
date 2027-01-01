import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore
import AnglesiteBridgeCore

@Suite("WYSIWYGCanvasController")
@MainActor
struct WYSIWYGCanvasControllerTests {
    @Test("submit applies an op, updates model, and reports the applied op + inverse")
    func submitAppliesAndReportsInverse() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        var reported: (op: Op, inverse: WYSIWYGReversal, model: BlockModel)?
        controller.addOpAppliedListener { op, inverse, model in reported = (op, inverse, model) }

        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0]))
        let result = await controller.submit(op)

        #expect(result.isApplied)
        #expect(controller.model.rootIds == ["b1"])
        #expect(reported?.op == op)
        #expect(reported?.inverse == .op(WYSIWYGOpInverter.invert(op)))
    }

    @Test("the older of two text-editing messages doesn't count when it comes last (#2831)")
    func ignoresLateTextEditingMessage() {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        controller.updateTextEditing(true, revision: 1)
        #expect(controller.isEditingText)
        // An arrow key ends the session in one paragraph (2) and starts one in the next (3).
        controller.updateTextEditing(true, revision: 3)
        controller.updateTextEditing(false, revision: 2)
        #expect(controller.isEditingText)
        controller.updateTextEditing(false, revision: 4)
        #expect(!controller.isEditingText)
    }

    @Test("Find Next opens the find bar when there are no words to look for yet")
    func findWithoutWords() {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        controller.find()
        #expect(controller.isFindBarPresented)
    }

    @Test("Find says when the page doesn't have the words, until they change")
    func findFoundNothing() {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        controller.findQuery = "barn"
        controller.didFind("barn", found: false)
        #expect(controller.findFoundNothing)
        controller.findQuery = "barns"
        #expect(!controller.findFoundNothing)
        // The answer for the old words comes late.
        controller.didFind("barn", found: false)
        #expect(!controller.findFoundNothing)
    }

    @Test("Edit ▸ Rewrite can ask for another text after one that failed, but not while one is on its way")
    func rewriteStage() {
        let stages: [WYSIWYGTextBar.Phase] = [.buttons, .failed(message: nil), .rewriting, .preview(text: "a", notice: nil)]
        #expect(stages.map(WYSIWYGCanvasController.RewriteStage.init) == [.ready, .ready, .writing, .suggested])
    }

    @Test("submit adopts the fresh model on a version-mismatch rejection without calling onOpApplied")
    func submitAdoptsFreshModelOnRejection() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        controller.forceTargetVersion = "stale" // test-only seam, see Step 3
        var applied = false
        controller.addOpAppliedListener { _, _, _ in applied = true }

        let op = Op.setDesignToken(tokenName: "t", value: "a", previousValue: "b")
        let result = await controller.submit(op)

        guard case .rejected = result else {
            Issue.record("expected .rejected, got \(result)")
            return
        }
        #expect(applied == false)
    }

    @Test("hasUncommittedOps flips true after a successful submit")
    func hasUncommittedOpsFlipsAfterSubmit() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        #expect(controller.hasUncommittedOps == false)

        _ = await controller.submit(.setDesignToken(tokenName: "t", value: "a", previousValue: "b"))

        #expect(controller.hasUncommittedOps == true)
    }

    @Test("hasUncommittedOps stays false when a submit is rejected")
    func hasUncommittedOpsStaysFalseOnRejection() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        controller.forceTargetVersion = "stale"

        _ = await controller.submit(.setDesignToken(tokenName: "t", value: "a", previousValue: "b"))

        #expect(controller.hasUncommittedOps == false)
    }

    @Test("duplicateSelectedBlock submits an insertBlock op for a copy of the selected block")
    func duplicateSelectedBlockSubmitsInsert() async {
        let existing = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": existing])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        controller.selectedBlockId = "b1"

        await controller.duplicateSelectedBlock()

        #expect(controller.model.rootIds.count == 2)
    }

    @Test("duplicateSelectedBlock duplicates a nested block into its real parent slot, adjacent to it")
    func duplicateSelectedBlockHandlesNestedBlock() async {
        let nested = BlockNode(id: "b2", kind: .text, componentName: "span", props: [:], slots: [:], sourceSpan: [10, 20])
        let container = BlockNode(id: "b1", kind: .astro, componentName: "Container", props: [:], slots: ["main": ["b2"]], sourceSpan: [0, 30])
        let initial = BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["b1"],
            blocks: ["b1": container, "b2": nested])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        controller.selectedBlockId = "b2"

        await controller.duplicateSelectedBlock()

        let parent = controller.model.blocks["b1"]
        #expect(parent?.slots["main"]?.count == 2)
        #expect(parent?.slots["main"]?.first == "b2")
    }

    @Test("duplicateSelectedBlock names the original and gives the copy its own children (#2351)")
    func duplicateSelectedBlockCopiesChildrenWithoutSharingThem() async {
        let heading = BlockNode(id: "h", kind: .text, componentName: "h2", props: [:], slots: [:], sourceSpan: [10, 20])
        let section = BlockNode(id: "s", kind: .element, componentName: "section", props: [:], slots: ["default": ["h"]], sourceSpan: [0, 30])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["s"], blocks: ["s": section, "h": heading])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        var submitted: Op?
        controller.addOpAppliedListener { op, _, _ in submitted = op }
        controller.selectedBlockId = "s"

        await controller.duplicateSelectedBlock()

        guard case .insertBlock(_, _, _, let newId, let content)? = submitted else {
            Issue.record("expected an insertBlock, got \(String(describing: submitted))")
            return
        }
        #expect(content.duplicateOf == "s")
        #expect(controller.model.rootIds == ["s", newId])
        let copyChildren = controller.model.blocks[newId]?.slots["default"] ?? []
        #expect(copyChildren.count == 1)
        #expect(copyChildren.first != "h")
        #expect(controller.model.blocks["s"]?.slots["default"] == ["h"])
    }

    @Test("duplicateSelectedBlock keeps the plain insert for a leaf block (#2351)")
    func duplicateSelectedLeafBlockDoesNotNameTheOriginal() async {
        let paragraph = BlockNode(id: "p", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 10])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["p"], blocks: ["p": paragraph])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        var submitted: Op?
        controller.addOpAppliedListener { op, _, _ in submitted = op }
        controller.selectedBlockId = "p"

        await controller.duplicateSelectedBlock()

        guard case .insertBlock(_, _, _, _, let content)? = submitted else {
            Issue.record("expected an insertBlock, got \(String(describing: submitted))")
            return
        }
        #expect(content.duplicateOf == nil)
        #expect(controller.model.rootIds.count == 2)
    }

    @Test("locate finds a root block's parent/slot/index")
    func locateFindsRootBlock() {
        let existing = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": existing])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        let location = controller.locate("b1")

        #expect(location?.parentId == rootParentID)
        #expect(location?.index == 0)
    }

    @Test("inspectorFocusRequest starts nil and can be set (#1616)")
    func inspectorFocusRequestDefaultsNilAndCanBeSet() {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        #expect(controller.inspectorFocusRequest == nil)

        controller.inspectorFocusRequest = .forward
        #expect(controller.inspectorFocusRequest == .forward)
    }

    @Test("focusCanvas() is a safe no-op when no webView is attached (#1616)")
    func focusCanvasNoOpsWithoutWebView() {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        controller.focusCanvas()
    }

    @Test("locate returns nil for a block not present in the model")
    func locateReturnsNilForMissingBlock() {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        #expect(controller.locate("ghost") == nil)
    }

    @Test("deleteSelectedBlock submits a deleteBlock op and clears the selection")
    func deleteSelectedBlockSubmitsDelete() async {
        let existing = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": existing])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        controller.selectedBlockId = "b1"

        await controller.deleteSelectedBlock()

        #expect(controller.model.rootIds.isEmpty)
        #expect(controller.selectedBlockId == nil)
    }

    @Test("sendOp forwards the envelope's own targetVersion verbatim instead of re-deriving from model.version")
    func sendOpForwardsRealTargetVersion() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        // Simulate the model having moved on natively (e.g. a menu-driven edit) since the JS
        // engine last synced — its stale envelope should be rejected as a version mismatch, not
        // silently re-targeted against the controller's current `model.version` and accepted.
        await controller.submit(.setDesignToken(tokenName: "t", value: "a", previousValue: "b"))
        let currentVersion = controller.model.version
        #expect(currentVersion != "v0")

        let staleOp = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0]))
        let staleEnvelope = OpEnvelope(id: "req-1", targetVersion: "v0", op: staleOp) // stale: model has since moved to `currentVersion`
        let result = await controller.sendOp(staleEnvelope)

        guard case .rejected(let reason, _, _) = result else {
            Issue.record("expected .rejected for a stale targetVersion, got \(result)")
            return
        }
        #expect(reason == .versionMismatch)
        #expect(controller.model.rootIds.isEmpty) // the stale insert must not have landed

        // A correctly-versioned envelope still applies and fires onOpApplied with the real op.
        var reported: (op: Op, inverse: WYSIWYGReversal)?
        controller.addOpAppliedListener { op, inverse, _ in reported = (op, inverse) }
        let freshEnvelope = OpEnvelope(id: "req-2", targetVersion: controller.model.version, op: staleOp)
        let freshResult = await controller.sendOp(freshEnvelope)

        #expect(freshResult.isApplied)
        #expect(controller.model.rootIds == ["b1"])
        #expect(reported?.op == staleOp)
        #expect(reported?.inverse == .op(WYSIWYGOpInverter.invert(staleOp)))
    }

    @Test("mountScript(for:displayNames:) builds a mount(...) call carrying the model's and display names' exact JSON")
    func mountScriptBuildsCall() throws {
        let node = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 5])
        let model = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": node])
        let displayNames = ["p": "Paragraph"]

        let script = WYSIWYGCanvasController.mountScript(for: model, displayNames: displayNames, selectedBlockId: "b1")

        let prefix = "window.__anglesiteWysiwygMount?.mount("
        #expect(script.hasPrefix(prefix))
        #expect(script.hasSuffix(")"))
        // `JSONEncoder`'s key order is not guaranteed stable across separate `encode()` calls of an
        // equivalent value (confirmed on this toolchain: five back-to-back encodes of the identical
        // `BlockNode` produced five different key orderings) — so, same as the pre-Task-7 version of
        // this test, round-trip both JSON blobs back through their types instead of string-comparing
        // against a freshly-encoded reference. `mount.ts`'s wrapper is the only place a bare ", "
        // (comma-space) can appear in this string — the default `JSONEncoder` output has no
        // whitespace around any of its own commas, and `jsStringLiteral`'s own escaping never
        // produces one either — so splitting on it isolates the three arguments in order.
        let inner = script.dropFirst(prefix.count).dropLast()
        let firstSeparator = try #require(inner.range(of: ", "), "expected a ', ' separator before the display-names argument")
        let modelJSON = String(inner[inner.startIndex..<firstSeparator.lowerBound])
        let rest = inner[firstSeparator.upperBound...]
        let secondSeparator = try #require(rest.range(of: ", "), "expected a ', ' separator before the selectedBlockId argument")
        let namesJSON = String(rest[rest.startIndex..<secondSeparator.lowerBound])
        let selectedBlockIdJSON = String(rest[secondSeparator.upperBound...])
        let decodedModel = try JSONDecoder().decode(BlockModel.self, from: Data(modelJSON.utf8))
        let decodedNames = try JSONDecoder().decode([String: String].self, from: Data(namesJSON.utf8))
        #expect(decodedModel == model)
        #expect(decodedNames == displayNames)
        #expect(selectedBlockIdJSON == "\"b1\"")
    }

    @Test("mountScript(for:displayNames:selectedBlockId:) passes null when nothing is selected")
    func mountScriptNullSelectionWhenNoneGiven() {
        let model = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])

        let script = WYSIWYGCanvasController.mountScript(for: model, displayNames: [:])

        #expect(script.hasSuffix(", null)"))
    }

    @Test("mountScript(for:displayNames:selectedBlockId:) passes the selected block id as a JS string literal")
    func mountScriptEncodesSelectedBlockId() {
        let model = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])

        let script = WYSIWYGCanvasController.mountScript(for: model, displayNames: [:], selectedBlockId: "b1")

        #expect(script.hasSuffix(", \"b1\")"))
    }

    @Test("mountScript passes the engine's translated text as a fourth argument (#2408)")
    func mountScriptPassesStrings() throws {
        let model = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let strings = ["selectionToolbar.accept": "Accepter", "imageDrop.failed": "Échec, réessayez"]

        let script = WYSIWYGCanvasController.mountScript(for: model, displayNames: [:], selectedBlockId: "b1", strings: strings)

        let marker = ", \"b1\", "
        let range = try #require(script.range(of: marker))
        let stringsJSON = String(script[range.upperBound...].dropLast())
        #expect(try JSONDecoder().decode([String: String].self, from: Data(stringsJSON.utf8)) == strings)
    }

    @Test("mountScript passes the / menu's blocks as a fifth argument (#2831)")
    func mountScriptPassesSlashMenuItems() {
        let model = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let item = WYSIWYGSlashMenuItem(id: "x", title: "X", symbolName: "minus", block: .init(kind: .element, componentName: "hr"))

        let script = WYSIWYGCanvasController.mountScript(for: model, displayNames: [:], slashMenuItems: [item])

        #expect(script.contains(", null, {}, [{"))
        #expect(script.hasSuffix("}])"))
        #expect(script.contains("\"componentName\":\"hr\""))
    }

    @Test("a panel beside a text goes to the other side, or along, where the screen ends (#2831)")
    func floatingPanelStaysOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 240, height: 200)
        func origin(_ side: WYSIWYGFloatingPanel.Side, x: CGFloat, y: CGFloat) -> CGPoint {
            WYSIWYGFloatingPanel.frame(size: size, side, text: CGRect(x: x, y: y, width: 40, height: 20), visible: screen).origin
        }
        #expect(origin(.below, x: 100, y: 400) == CGPoint(x: 100, y: 196))
        #expect(origin(.below, x: 100, y: 100) == CGPoint(x: 100, y: 124))
        #expect(origin(.above, x: 100, y: 400) == CGPoint(x: 100, y: 424))
        #expect(origin(.above, x: 900, y: 700) == CGPoint(x: 760, y: 496))
        // No room on either side: over the text, but all of it on the screen.
        let tall = WYSIWYGFloatingPanel.frame(
            size: CGSize(width: 240, height: 700), .above, text: CGRect(x: 100, y: 400, width: 40, height: 20), visible: screen)
        #expect(screen.contains(tall))
    }

    @Test("the text blocks and Image have a title, a symbol and other words that find them (#2831)")
    func slashMenuItems() {
        let items = WYSIWYGSlashMenuItems.textItems + [WYSIWYGSlashMenuItems.image]
        #expect(items.map(\.id) == ["p", "h2", "h3", "ul", "ol", "blockquote", "pre", "hr", "table", "math", "img"])
        for item in items {
            #expect(!item.title.isEmpty && !item.symbolName.isEmpty && !item.keywords.isEmpty, "\(item.id)")
        }
        #expect(WYSIWYGSlashMenuItems.pageItems.map(\.id) == ["p", "h2", "h3", "ul", "ol", "dl", "blockquote", "pre", "address", "hr", "table", "math"])
        #expect((WYSIWYGSlashMenuItems.textTypes + WYSIWYGSlashMenuItems.listTypes).allSatisfy { WYSIWYGSlashMenuItems.title(of: $0) != $0 })
        // The words that these blocks had before still find them.
        let old = ["bul": "ul", "num": "ol", "quote": "blockquote", "code": "pre", "div": "hr", "sub": "h3", "dict": "dl"]
        for (query, id) in old {
            #expect(WYSIWYGSlashMenuItems.pageItems.matching(query).first?.id == id, "\(query)")
        }
        #expect(WYSIWYGSlashMenuItems.heading(5).block == .init(kind: .text, componentName: "h5"))
    }

    @Test("the choice of a checked list or quote ends it, as in other Mac text editors")
    func choosesTextType() {
        #expect(WYSIWYGSlashMenuItems.result(ofChoosing: "ul", current: "ul") == "p")
        #expect(WYSIWYGSlashMenuItems.result(ofChoosing: "blockquote", current: "blockquote") == "p")
        #expect(WYSIWYGSlashMenuItems.result(ofChoosing: "ol", current: "ul") == "ol")
        #expect(WYSIWYGSlashMenuItems.result(ofChoosing: "h2", current: "h2") == "h2")
        #expect(WYSIWYGSlashMenuItems.result(ofChoosing: "ul", current: nil) == "ul")
    }

    @Test("the canvas offers the site's own blocks after the text blocks")
    func paletteFromManifest() {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(
            initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial), manifest: Self.manifest)
        #expect(controller.blockPalette.map(\.displayName).suffix(2) == ["Image", "Callout"])
    }

    /// A site with one block of its own.
    static let manifest = BlockManifest(blocks: [
        .init(path: "src/components/Callout.astro", componentName: "Callout", name: "Callout", holdsBlocks: true),
    ])

    @Test("WYSIWYGEngineStrings has text for every entry (#2408)")
    func engineStringsTableIsComplete() {
        // The key set itself is checked against the engine by `strings.test.ts`; here, only that
        // every entry resolves to text (a missing catalog entry still yields its default).
        #expect(WYSIWYGEngineStrings.table.values.allSatisfy { !$0.isEmpty })
    }

    @Test("unmountScript is the literal unmount() call")
    func unmountScriptLiteral() {
        #expect(WYSIWYGCanvasController.unmountScript == "window.__anglesiteWysiwygMount?.unmount?.()")
    }

    @Test("insertBlock inserts the palette entry's component at the page root and selects it")
    func insertBlockFromPalette() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        await controller.insertBlock(WYSIWYGSlashMenuItems.textItems[0])

        #expect(controller.model.rootIds.count == 1)
        let insertedId = controller.model.rootIds[0]
        #expect(controller.model.blocks[insertedId]?.componentName == "p")
        #expect(controller.selectedBlockId == insertedId)
    }

    @Test("a block goes after the selected one, with what is in it, and is selected (#2831)")
    func insertBlockAfterSelection() async throws {
        func node(_ id: String, _ children: [String] = []) -> BlockNode {
            BlockNode(id: id, kind: .element, componentName: id, props: [:], slots: children.isEmpty ? [:] : ["default": children], sourceSpan: [0, 0])
        }
        let initial = BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["BaseLayout"],
            blocks: ["BaseLayout": node("BaseLayout", ["a", "b"]), "a": node("a"), "b": node("b")])
        let controller = WYSIWYGCanvasController(
            initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial), manifest: Self.manifest)
        controller.selectedBlockId = "a"
        let callout = try #require(controller.blockPalette.last)

        await controller.insertBlock(callout.item)

        let inserted = try #require(controller.selectedBlockId.flatMap { controller.model.blocks[$0] })
        #expect(controller.model.blocks["BaseLayout"]?.slots["default"] == ["a", inserted.id, "b"])
        #expect(inserted.manifestName == "Callout")
        #expect(inserted.slots["default"]?.compactMap { controller.model.blocks[$0]?.componentName } == ["p"])

        controller.selectedBlockId = nil
        await controller.insertBlock(WYSIWYGSlashMenuItems.heading(2))
        #expect(controller.model.rootIds == ["BaseLayout"])
        #expect(controller.model.blocks["BaseLayout"]?.slots["default"]?.last == controller.selectedBlockId)
    }

    @Test("add puts a header around the heading of the selected block's section, and selects its text (#2831)")
    func addHeader() async throws {
        let heading = BlockNode(id: "h", kind: .text, componentName: "h2", props: [:], slots: [:], sourceSpan: [10, 20], richText: [])
        let text = BlockNode(id: "p", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [20, 30], richText: [])
        let section = BlockNode(id: "s", kind: .element, componentName: "section", props: [:], slots: ["default": ["h", "p"]], sourceSpan: [0, 40])
        let initial = BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: ["s"], blocks: ["s": section, "h": heading, "p": text])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        #expect(!controller.canAdd(.header))
        controller.selectedBlockId = "p"
        #expect(controller.canAdd(.header))

        await controller.add(.header)

        let inSection = try #require(controller.model.blocks["s"]?.slots["default"])
        #expect(inSection.map { controller.model.blocks[$0]?.componentName } == ["header", "p"])
        let inHeader = try #require(controller.model.blocks[inSection[0]]?.slots["default"])
        #expect(inHeader.first == "h")
        #expect(controller.selectedBlockId == inHeader.last)
        #expect(!controller.canAdd(.header))
    }

    @Test("a search form needs the site's search page (#2831)")
    func addSearchNeedsThePage() throws {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        #expect(controller.canAdd(.details))
        #expect(!controller.canAdd(.search))
        let site = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: site) }
        controller.mediaSiteDirectory = site
        #expect(!controller.canAdd(.search))
        let page = site.appending(path: WYSIWYGPageElement.searchPageSource)
        try FileManager.default.createDirectory(at: page.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: page)
        #expect(controller.canAdd(.search))
    }

    @Test("insertBlockAndSelect selects the new block on success")
    func insertBlockAndSelectSelectsOnSuccess() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        let content = BlockNodeContent(kind: .astro, componentName: "img", props: [:], slots: [:], sourceSpan: [0, 0])

        let result = await controller.insertBlockAndSelect(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: content)

        #expect(result.isApplied)
        #expect(controller.selectedBlockId == "b1")
        #expect(controller.model.rootIds == ["b1"])
    }

    @Test("insertBlockAndSelect leaves selection untouched on rejection")
    func insertBlockAndSelectLeavesSelectionOnRejection() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        controller.forceTargetVersion = "stale-version"
        let content = BlockNodeContent(kind: .astro, componentName: "img", props: [:], slots: [:], sourceSpan: [0, 0])

        let result = await controller.insertBlockAndSelect(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: content)

        #expect(!result.isApplied)
        #expect(controller.selectedBlockId == nil)
    }

    @Test("applying an op re-runs quality gates when a context is set")
    func appliedOpTriggersQualityGates() async {
        let node = BlockNode(id: "img1", kind: .astro, componentName: "Image", props: ["src": .string("/photo.jpg")], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["img1"], blocks: ["img1": node])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        controller.qualityGateContext = GateContext(resolvedTokens: [:], internalRoutes: [], assetRoot: URL(fileURLWithPath: "/tmp"))

        _ = await controller.submit(.setDesignToken(tokenName: "t", value: "a", previousValue: "b"))

        #expect(controller.lastQualityGateResult?.findings.contains { $0.category == .altText } == true)
    }

    @Test("undoing an applied op re-runs quality gates against the reverted model")
    func undoReTriggersQualityGates() async {
        // h2 followed by h4 — a heading skip HeadingOrderGate flags, with a `level` prop so it
        // carries a one-tap fix. Applying the fix clears the chip; undoing has to bring it back.
        let h2 = BlockNode(id: "h2", kind: .astro, componentName: "Heading", props: ["level": .number(2)], slots: [:], sourceSpan: [0, 0])
        let h4 = BlockNode(id: "h4", kind: .astro, componentName: "Heading", props: ["level": .number(4)], slots: [:], sourceSpan: [1, 2])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["h2", "h4"], blocks: ["h2": h2, "h4": h4])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        controller.qualityGateContext = GateContext(resolvedTokens: [:], internalRoutes: [], assetRoot: URL(fileURLWithPath: "/tmp"))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager

        _ = await controller.submit(.setProp(blockId: "h4", propName: "level", value: .number(3), previousValue: .number(4)))
        #expect(controller.lastQualityGateResult?.findings.contains { $0.category == .headingOrder } == false)

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value

        // The skip is back in the model, so its chip has to be back too — the undo path bypasses
        // the applied-op listener list, which is exactly where the gates used to be wired.
        #expect(controller.model.blocks["h4"]?.props["level"] == .number(4))
        #expect(controller.lastQualityGateResult?.findings.contains { $0.category == .headingOrder } == true)
    }

    @Test("a nil qualityGateContext means quality gates never run")
    func noContextMeansNoAnalysis() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)

        _ = await controller.submit(.setDesignToken(tokenName: "t", value: "a", previousValue: "b"))

        #expect(controller.lastQualityGateResult == nil)
    }

    @Test("pushQualityFindingsScript(for:) builds a _handleQualityFindings call carrying the findings' exact JSON encoding")
    func pushQualityFindingsScriptBuildsCall() throws {
        let finding = Finding(blockId: "img1", category: .imageWeight, severity: .warning, message: "big")

        let script = WYSIWYGCanvasController.pushQualityFindingsScript(for: [finding])

        #expect(script.hasPrefix("window.__anglesiteWysiwygHost?._handleQualityFindings?.("))
        #expect(script.hasSuffix(")"))
        let jsonStart = script.index(script.startIndex, offsetBy: "window.__anglesiteWysiwygHost?._handleQualityFindings?.(".count)
        let json = String(script[jsonStart..<script.index(before: script.endIndex)])
        let decoded = try JSONDecoder().decode([Finding].self, from: Data(json.utf8))
        #expect(decoded == [finding])
    }

    // MARK: WYSIWYGBlockTextAccess conformance (#1227 PR 2 final review)

    @Test("blockText returns nil for a block with no rich text (e.g. a component/image block)")
    func blockTextNilForNonTextBlock() async {
        let image = BlockNode(id: "img1", kind: .astro, componentName: "Hero", props: [:], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["img1"], blocks: ["img1": image])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        let text = await controller.blockText("img1")

        #expect(text == nil)
    }

    @Test("blockText returns nil for a block with empty rich text")
    func blockTextNilForEmptyRichText() async {
        let node = BlockNode(id: "p1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: [])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["p1"], blocks: ["p1": node])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        let text = await controller.blockText("p1")

        #expect(text == nil)
    }

    @Test("blockText returns the joined text for a real text block")
    func blockTextJoinsRichTextRuns() async {
        let runs = [
            RichTextRun(kind: .text, text: "Hello, "),
            RichTextRun(kind: .strong, text: "world"),
            RichTextRun(kind: .text, text: "."),
        ]
        let node = BlockNode(id: "p1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: runs)
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["p1"], blocks: ["p1": node])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        let text = await controller.blockText("p1")

        #expect(text == "Hello, world.")
    }

    @Test("blockText returns nil for a block id that doesn't resolve")
    func blockTextNilForMissingBlock() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        let text = await controller.blockText("ghost")

        #expect(text == nil)
    }

    @Test("submitRewrite produces an editText op with the expected runs/previousRuns and returns true on success")
    func submitRewriteProducesEditTextOp() async {
        let original = [RichTextRun(kind: .text, text: "Original.")]
        let node = BlockNode(id: "p1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: original)
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["p1"], blocks: ["p1": node])
        let transport = StubWYSIWYGHostTransport(model: initial)
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        var reported: Op?
        controller.addOpAppliedListener { op, _, _ in reported = op }

        let applied = await controller.submitRewrite(blockId: "p1", newText: "Punchier.")

        #expect(applied == true)
        let expectedRuns = [RichTextRun(kind: .text, text: "Punchier.")]
        #expect(reported == .editText(blockId: "p1", runs: expectedRuns, previousRuns: original))
        #expect(controller.model.blocks["p1"]?.richText == expectedRuns)
    }

    @Test("submitRewrite returns false for a block id that doesn't resolve")
    func submitRewriteFalseForMissingBlock() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        let applied = await controller.submitRewrite(blockId: "ghost", newText: "x")

        #expect(applied == false)
    }

    @Test("selectedBlockId() reflects the controller's current selectedBlockId property")
    func selectedBlockIdReflectsProperty() async {
        let existing = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": existing])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        #expect(await controller.selectedBlockId() == nil)

        controller.selectedBlockId = "b1"

        #expect(await controller.selectedBlockId() == "b1")
    }
}

private extension OpResult {
    var isApplied: Bool { if case .applied = self { true } else { false } }
}

/// Answers every op with `next`, as the sidecar does after it numbered the blocks again.
private final class AnsweringTransport: WYSIWYGHostTransport {
    private let next: BlockModel
    init(next: BlockModel) { self.next = next }
    func sendOp(_ envelope: OpEnvelope) async -> OpResult { .applied(model: next) }
    func onModelUpdate(_ listener: @escaping @Sendable (BlockModel) -> Void) async -> @Sendable () -> Void { {} }
}

private final class FakeInvertibleTransport: WYSIWYGServerInvertibleTransport, @unchecked Sendable {
    private var model: BlockModel
    var nextServerInverse: WireInverse?
    /// Test-only override for `applyServerInverse`'s result — `nil` means "just report `.applied`
    /// against the current `model`" (the default every test but the stale-replay one wants).
    var nextApplyServerInverseResult: OpResult?
    private(set) var replayed: [WireInverse] = []

    init(model: BlockModel) {
        self.model = model
    }

    func sendOp(_ envelope: OpEnvelope) async -> OpResult {
        await sendOpReportingServerInverse(envelope).result
    }

    func sendOpReportingServerInverse(_ envelope: OpEnvelope) async -> (result: OpResult, serverInverse: WireInverse?) {
        guard let next = StubWYSIWYGHostTransport.applying(envelope.op, to: model) else {
            return (.rejected(reason: .invalidTarget, message: "target block not found", freshModel: nil), nil)
        }
        model = next
        return (.applied(model: next), nextServerInverse)
    }

    func applyServerInverse(_ inverse: WireInverse, requestId: String) async -> (result: OpResult, serverInverse: WireInverse?) {
        replayed.append(inverse)
        if let nextApplyServerInverseResult {
            return (nextApplyServerInverseResult, nil)
        }
        return (.applied(model: model), nil)
    }

    func onModelUpdate(_ listener: @escaping @Sendable (BlockModel) -> Void) async -> @Sendable () -> Void { {} }
}

extension WYSIWYGCanvasControllerTests {
    @Test("a new block stays selected under the id it gets from the host (#2831)")
    func newBlockKeepsSelection() async {
        func text(_ id: BlockId) -> BlockNode {
            BlockNode(id: id, kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: [])
        }
        func page(_ version: String, _ ids: [BlockId]) -> BlockModel {
            BlockModel(path: "src/pages/index.astro", version: version, rootIds: ids, blocks: Dictionary(uniqueKeysWithValues: ids.map { ($0, text($0)) }))
        }
        let controller = WYSIWYGCanvasController(
            initialModel: page("v0", ["n1", "n2"]), transport: AnsweringTransport(next: page("v1", ["n1", "n2", "n3"])))
        controller.selectedBlockId = "block-1"
        let op = Op.replaceBlocks(
            parentId: rootParentID, slot: "main", removed: [text("n1")],
            inserted: [NewBlock(text("n1"), attrsFrom: "n1"), NewBlock(text("block-1"), attrsFrom: "n1")])

        _ = await controller.sendOp(OpEnvelope(id: "1", targetVersion: "v0", op: op))

        #expect(controller.selectedBlockId == "n2")
    }

    @Test("submit reports a WireInverse from a WYSIWYGServerInvertibleTransport instead of the local guess (#1602 item 2)")
    func submitPrefersServerComputedInverseWhenAvailable() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let transport = FakeInvertibleTransport(model: initial)
        let serverInverse = WireInverse(op: "deleteBlock", component: .object(["nodeId": .string("real-n7")]))
        transport.nextServerInverse = serverInverse
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        var reported: WYSIWYGReversal?
        controller.addOpAppliedListener { _, inverse, _ in reported = inverse }

        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0]))
        _ = await controller.submit(op)

        #expect(reported == .wire(serverInverse))
    }

    @Test("submit always registers the client-computed inverse for editText, even when the transport offers a server one (#1225 Finding 5)")
    func submitAlwaysUsesClientInverseForEditText() async {
        let node = BlockNode(id: "b1", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 5], richText: [RichTextRun(kind: .text, text: "Hello")])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": node])
        let transport = FakeInvertibleTransport(model: initial)
        // The transport WOULD supply a server-computed inverse — one that, in the real
        // sidecar wire schema, could never carry `previousRuns` and would silently break
        // typing-coalescing if it were ever registered for editText.
        transport.nextServerInverse = WireInverse(op: "editText", component: .object(["runs": .string("[stale]")]))
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        var reported: WYSIWYGReversal?
        controller.addOpAppliedListener { _, inverse, _ in reported = inverse }

        let op = Op.editText(
            blockId: "b1",
            runs: [RichTextRun(kind: .text, text: "Hello, world")],
            previousRuns: [RichTextRun(kind: .text, text: "Hello")])
        _ = await controller.submit(op)

        #expect(reported == .op(WYSIWYGOpInverter.invert(op)))
    }

    @Test("a stale .wire undo/redo replay logs via LogCenter instead of failing silently (#1602 final review, Finding 2)")
    func staleWireReplayLogsRejection() async {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let transport = FakeInvertibleTransport(model: initial)
        let serverInverse = WireInverse(op: "deleteBlock", component: .object(["nodeId": .string("real-n7")]))
        transport.nextServerInverse = serverInverse
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: transport)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager

        let op = Op.insertBlock(parentId: rootParentID, slot: "main", index: 0, newId: "b1", block: BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0]))
        _ = await controller.submit(op) // registers the `.wire(serverInverse)` reversal as the undo step

        // Once undo actually fires, replaying that `.wire` reversal goes stale — a marker unique
        // to this test run distinguishes its log line from any other test appending to the shared
        // "wysiwyg" LogCenter source concurrently.
        let marker = "staleWireReplayLogsRejection-\(UUID().uuidString)"
        transport.nextApplyServerInverseResult = .rejected(reason: .versionMismatch, message: marker, freshModel: nil)

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value

        let lines = await LogCenter.shared.snapshot()
        #expect(lines.contains { $0.source == "wysiwyg" && $0.stream == .stderr && $0.text.contains(marker) })
    }
}

/// What the chat does to the element that the owner selected.
extension WYSIWYGCanvasControllerTests {
    private static func page(class name: String?) -> BlockModel {
        let heading = BlockNode(
            id: "n1", kind: .text, componentName: "h1", props: name.map { ["class": .string($0)] } ?? [:], slots: [:],
            sourceSpan: [0, 0], richText: [RichTextRun(kind: .text, text: "Hello")])
        return BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["n1"], blocks: ["n1": heading])
    }

    /// A canvas whose site answers with `markup` for the heading's source, and with a page that has a
    /// rule for each of `ruleSelectors`.
    private static func canvas(
        _ page: BlockModel, transport: any WYSIWYGHostTransport, markup: String, ruleSelectors: [String] = [],
        declaring property: String? = nil
    ) -> WYSIWYGCanvasController {
        let controller = WYSIWYGCanvasController(initialModel: page, transport: transport)
        let declarations = property.map { #"{"property":"\#($0)","value":"1px","span":[0,1]}"# } ?? ""
        let rules = ruleSelectors.enumerated().map { index, selector in
            #"{"selector":"\#(selector)","media":null,"span":[\#(index * 10),\#(index * 10 + 9)],"declarations":[\#(declarations)]}"#
        }
        let model = """
        {"version":"\(page.version)","path":"\(page.path)","template":{"id":"n0","kind":"fragment"},
         "frontmatter":null,"styles":[\(rules.joined(separator: ","))],"clientScript":null}
        """
        controller.nodeSourceClient = ComponentModelClient(toolCaller: { name, _ in
            let source = try JSONEncoder().encode(["markup": markup])
            let text = name == "get_node_source" ? String(decoding: source, as: UTF8.self) : model
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: text)], isError: false)
        })
        return controller
    }

    @Test("a style gives the element a class of its own, then a rule for that class, and no undo step")
    func styleAddsOwnClassAndRule() async throws {
        let page = Self.page(class: "title")
        let transport = FakeInvertibleTransport(model: page)
        let controller = Self.canvas(page, transport: transport, markup: #"<h1 class="title">Hello</h1>"#)
        var undoSteps = 0
        controller.addOpAppliedListener { _, _, _ in undoSteps += 1 }

        #expect(await controller.submitStyle(blockId: "n1", property: "color", value: "blue"))

        let marker = try #require(controller.model.ownStyleClass(of: "n1"))
        #expect(controller.model.blocks["n1"]?.props["class"] == .string("title \(marker)"))
        let rule = try #require(transport.replayed.first)
        #expect(rule.op == EditMessage.Op.addStyleRule)
        guard case .object(let component) = rule.component else {
            Issue.record("expected an object, got \(rule.component)"); return
        }
        #expect(component["path"] == .string("src/pages/index.astro"))
        #expect(component["selector"] == .string(".\(marker)"))
        #expect(undoSteps == 0)
    }

    @Test("a second style changes the rule of the class that the element has")
    func styleReusesOwnClass() async throws {
        let page = Self.page(class: "ang-1a2b3c")
        let transport = FakeInvertibleTransport(model: page)
        let controller = Self.canvas(
            page, transport: transport, markup: #"<h1 class="ang-1a2b3c">Hello</h1>"#, ruleSelectors: ["h1", ".ang-1a2b3c"])
        #expect(await controller.submitStyle(blockId: "n1", property: "color", value: "blue"))
        #expect(controller.model.blocks["n1"]?.props["class"] == .string("ang-1a2b3c"))
        #expect(transport.replayed.map(\.op) == [EditMessage.Op.setStyleProperty])
        guard case .object(let component)? = transport.replayed.first?.component else {
            Issue.record("expected an object"); return
        }
        #expect(component["ruleSpan"] == .array([.int(10), .int(19)]))
    }

    @Test("a style for dark mode gets a rule of its own in that condition")
    func styleInCondition() async throws {
        let page = Self.page(class: "ang-1a2b3c")
        let transport = FakeInvertibleTransport(model: page)
        let controller = Self.canvas(
            page, transport: transport, markup: #"<h1 class="ang-1a2b3c">Hello</h1>"#, ruleSelectors: [".ang-1a2b3c"])
        #expect(await controller.submitStyle(blockId: "n1", property: "color", value: "white", when: .dark))
        #expect(transport.replayed.map(\.op) == [EditMessage.Op.addStyleRule])
        guard case .object(let component)? = transport.replayed.first?.component else {
            Issue.record("expected an object"); return
        }
        #expect(component["selector"] == .string(".ang-1a2b3c"))
        #expect(component["media"] == .string("(prefers-color-scheme: dark)"))
    }

    @Test("a style goes away from the element's own rule only")
    func removeStyle() async throws {
        let page = Self.page(class: "ang-1a2b3c")
        let transport = FakeInvertibleTransport(model: page)
        let controller = Self.canvas(
            page, transport: transport, markup: "", ruleSelectors: ["h1", ".ang-1a2b3c"], declaring: "top")
        #expect(await !controller.removeStyle(blockId: "n1", property: "color", when: .always))
        #expect(await !controller.removeStyle(blockId: "n1", property: "top", when: .dark))
        #expect(transport.replayed.isEmpty)
        #expect(await controller.removeStyle(blockId: "n1", property: "top", when: .always))
        #expect(transport.replayed.first?.op == EditMessage.Op.removeStyleProperty)
        guard case .object(let component)? = transport.replayed.first?.component else {
            Issue.record("expected an object"); return
        }
        #expect(component["ruleSpan"] == .array([.int(10), .int(19)]))
    }

    @Test("the Style tab shows the element's own style, and a late report about another block changes nothing")
    func elementStyleModel() async throws {
        let page = Self.page(class: "ang-1a2b3c")
        let controller = Self.canvas(
            page, transport: FakeInvertibleTransport(model: page), markup: #"<h1 class="ang-1a2b3c">Hello</h1>"#,
            ruleSelectors: ["h1", ".ang-1a2b3c"], declaring: "top")
        let model = ElementStyleModel(controller: controller, blockId: "n1", sourceDirectory: nil, register: { _ in })
        model.catalog = try CSSPropertyCatalog(data: Data(#"""
            {"modules": {"css-position": "Positioned Layout"}, "properties": [
              {"name": "top", "module": "css-position", "href": "https://example.com/top", "level": "standard", "kinds": ["length"]}
            ]}
            """#.utf8))
        await model.load()
        #expect(model.canStyle == true)
        #expect(model.sections?.sections(usual: []).flatMap(\.rows).map(\.id) == ["top"])

        func report(_ block: String) throws -> MatchedStylesReport {
            let body: [String: Any] = [
                "type": MatchedStylesReport.messageType, "block": block, "rules": [] as [Any], "elements": [] as [Any],
            ]
            return try MatchedStylesReport.decode(from: body).get()
        }
        controller.receive(try report("n2"))
        #expect(controller.matchedStyles == nil)
        controller.receive(try report("n1"))
        #expect(controller.matchedStyles != nil)
        model.stop()
        #expect(controller.matchedStyles == nil)
    }

    @Test("a class or an attribute that is the owner's code is never written over", arguments: [
        "<h1 class={cls}>Hello</h1>", "<h1 {...props}>Hello</h1>",
    ])
    func keepsExpressions(markup: String) async {
        // The page model gives an expression as text, the same as a quoted value.
        let page = Self.page(class: "cls")
        let transport = FakeInvertibleTransport(model: page)
        let controller = Self.canvas(page, transport: transport, markup: markup)
        #expect(await !controller.submitStyle(blockId: "n1", property: "color", value: "blue"))
        #expect(await !controller.submitAttribute(blockId: "n1", name: "class", value: "big"))
        #expect(controller.model == page)
        #expect(transport.replayed.isEmpty)
    }

    @Test("a style that the site refuses leaves no class behind")
    func refusedStyleTakesClassBack() async {
        let page = Self.page(class: "title")
        let transport = FakeInvertibleTransport(model: page)
        transport.nextApplyServerInverseResult = .rejected(reason: .hostError, message: "no", freshModel: nil)
        let controller = Self.canvas(page, transport: transport, markup: #"<h1 class="title">Hello</h1>"#)
        #expect(await !controller.submitStyle(blockId: "n1", property: "color", value: "blue"))
        #expect(controller.model.blocks["n1"]?.props["class"] == .string("title"))
    }

    @Test("an attribute is one undoable edit, and the assistant then sees it")
    func attribute() async {
        let page = Self.page(class: nil)
        let controller = Self.canvas(page, transport: StubWYSIWYGHostTransport(model: page), markup: "<h1>Hello</h1>")
        var undoSteps = 0
        controller.addOpAppliedListener { _, _, _ in undoSteps += 1 }
        #expect(await controller.submitAttribute(blockId: "n1", name: "id", value: "top"))
        #expect(undoSteps == 1)
        #expect(await controller.element("n1")?.attribute("id") == "top")
        #expect(await !controller.submitAttribute(blockId: "gone", name: "id", value: "top"))
    }
}
