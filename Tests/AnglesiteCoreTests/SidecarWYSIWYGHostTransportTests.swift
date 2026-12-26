import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite("SidecarWYSIWYGHostTransport")
struct SidecarWYSIWYGHostTransportTests {
    struct FakeEditRouter: EditRouter {
        let reply: EditReply
        func apply(_ message: EditMessage) async -> EditReply { reply }
    }

    struct RecordingEditRouter: EditRouter {
        let reply: EditReply
        let onApply: @Sendable (EditMessage) -> Void
        func apply(_ message: EditMessage) async -> EditReply {
            onApply(message)
            return reply
        }
    }

    /// Captures the last `EditMessage` it was asked to apply — lets a test inspect the actual
    /// wire payload `SidecarWYSIWYGHostTransport` built, not just the canned reply it gets back.
    final class CapturingEditRouter: EditRouter, @unchecked Sendable {
        let reply: EditReply
        private(set) var lastMessage: EditMessage?
        init(reply: EditReply) { self.reply = reply }
        func apply(_ message: EditMessage) async -> EditReply {
            lastMessage = message
            return reply
        }
    }

    /// Returns a canned reply for each successive `apply` call, in order, and records every
    /// message it was asked to apply — lets a test drive a multi-call sequence (insert, then N
    /// `setAttr` follow-ups) and inspect each wire payload in turn.
    final class SequencedEditRouter: EditRouter, @unchecked Sendable {
        private var replies: [EditReply]
        private(set) var messages: [EditMessage] = []
        init(replies: [EditReply]) { self.replies = replies }
        func apply(_ message: EditMessage) async -> EditReply {
            messages.append(message)
            guard !replies.isEmpty else {
                return EditReply(id: message.id, status: .failed, message: "SequencedEditRouter ran out of canned replies")
            }
            return replies.removeFirst()
        }
    }

    private func emptyPageModel(version: String) -> PageModel {
        PageModel(version: version, path: "src/pages/index.astro",
            tree: .init(id: "n0", kind: .fragment, tag: nil, attrs: [], span: .init(start: 0, end: 0), loc: nil, text: nil, children: [], block: nil))
    }

    private func attrValue(_ message: EditMessage, _ key: String) -> JSONValue? {
        guard case .object(let component)? = message.component else { return nil }
        return component[key]
    }

    @Test func appliedOpRefetchesAndAdaptsFreshModel() async {
        let pageModelClient = PageModelClient(toolCaller: { name, _ in
            #expect(name == "get_page_model")
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh111111"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let editRouter = FakeEditRouter(reply: EditReply(id: "req-1", status: .applied, message: nil))
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let op = Op.setDesignToken(tokenName: "--color-primary", value: "#111", previousValue: "#000")
        let result = await transport.sendOp(OpEnvelope(id: "req-1", targetVersion: "sha256:stale000000", op: op))

        guard case .applied(let model) = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(model.version == "sha256:fresh111111")
    }

    @Test func staleReasonMapsToVersionMismatch() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            MCPClient.ToolCallResult(content: [], isError: false) // never reached — apply fails first
        })
        let editRouter = FakeEditRouter(reply: EditReply(id: "req-2", status: .failed, message: "stale", reason: "stale"))
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let op = Op.setDesignToken(tokenName: "--color-primary", value: "#111", previousValue: "#000")
        let result = await transport.sendOp(OpEnvelope(id: "req-2", targetVersion: "sha256:stale000000", op: op))

        guard case .rejected(let reason, _, _) = result else { Issue.record("expected .rejected, got \(result)"); return }
        #expect(reason == .versionMismatch)
    }

    @Test func otherFailureReasonMapsToHostError() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in MCPClient.ToolCallResult(content: [], isError: false) })
        let editRouter = FakeEditRouter(reply: EditReply(id: "req-3", status: .failed, message: "not found", reason: "invalid-input"))
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let op = Op.setDesignToken(tokenName: "--color-primary", value: "#111", previousValue: "#000")
        let result = await transport.sendOp(OpEnvelope(id: "req-3", targetVersion: "sha256:stale000000", op: op))

        guard case .rejected(let reason, let message, _) = result else { Issue.record("expected .rejected, got \(result)"); return }
        #expect(reason == .hostError)
        #expect(message == "not found")
    }

    // Finding 1 (Critical), end-to-end: proves the real root id the transport was constructed
    // with actually reaches the wire message handed to the `EditRouter` — not just that the pure
    // translator function substitutes correctly in isolation.
    @Test func sendOpSubstitutesRealRootIdForSentinelOnTheWire() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh111111"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let editRouter = CapturingEditRouter(reply: EditReply(id: "req-4", status: .applied, message: nil))
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: nil)
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        _ = await transport.sendOp(OpEnvelope(id: "req-4", targetVersion: "sha256:stale000000", op: op))

        guard case .object(let component)? = editRouter.lastMessage?.component else {
            Issue.record("expected a captured component payload"); return
        }
        #expect(component["parentId"] == .string("n0"))
        #expect(component["parentId"] != .string(rootParentID))
    }

    // Confirmed bug (WYSIWYGOpTranslator.swift line 114 review comment): `ComponentStructureEditBuilder.NodeSpec`
    // carries no attributes field, so an insertBlock's `block.props` was silently dropped on the
    // wire. The sidecar's insert schema has no attributes field either (server/apply-edit-schema.mjs's
    // componentEditSchema) — the only fix is a `setAttr` follow-up per prop, addressed at the real
    // node id the insert reply's `inverse.component.nodeId` reveals.
    @Test func insertBlockWithPropsIssuesOneSetAttrFollowUpPerProp() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh999999"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let insertReply = EditReply(id: "req-5", status: .applied, message: nil, inverseNodeId: "n42", postWriteVersion: "sha256:postwrite1")
        let classReply = EditReply(id: "req-5-attr-0", status: .applied, message: nil, postWriteVersion: "sha256:postwrite2")
        let idReply = EditReply(id: "req-5-attr-1", status: .applied, message: nil, postWriteVersion: "sha256:postwrite3")
        let editRouter = SequencedEditRouter(replies: [insertReply, classReply, idReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(
            kind: .element, componentName: "section", props: ["class": .string("hero"), "id": .string("top")],
            slots: [:], sourceSpan: [0, 0], richText: nil)
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-5", targetVersion: "sha256:stale000000", op: op))

        guard case .applied = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(editRouter.messages.count == 3)
        #expect(editRouter.messages[0].op == EditMessage.Op.insertBlock)

        let followUps = Array(editRouter.messages.dropFirst())
        #expect(followUps.allSatisfy { $0.op == EditMessage.Op.setAttr })
        // Every follow-up targets the REAL node id from the insert reply's inverse, not the
        // app-side `newId` sentinel from the op.
        #expect(followUps.allSatisfy { attrValue($0, "nodeId") == .string("n42") })

        let names = Set(followUps.compactMap { message -> String? in
            if case .string(let name)? = attrValue(message, "name") { return name }
            return nil
        })
        #expect(names == ["class", "id"])

        // baseVersion chains forward through each successive reply's own postWriteVersion rather
        // than reusing the insert's version for every follow-up.
        let versions = followUps.compactMap { message -> String? in
            if case .string(let v)? = attrValue(message, "baseVersion") { return v }
            return nil
        }
        #expect(versions.first == "sha256:postwrite1")
        #expect(versions.last == "sha256:postwrite2")
    }

    @Test func insertBlockAppliedButMissingInverseNodeIdRejectsWithoutFollowUp() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            Issue.record("should not re-fetch when attribute follow-up cannot proceed")
            return MCPClient.ToolCallResult(content: [], isError: false)
        })
        // Applied, but no inverseNodeId/postWriteVersion — the sidecar didn't give us enough to
        // address the new node.
        let insertReply = EditReply(id: "req-6", status: .applied, message: nil)
        let editRouter = SequencedEditRouter(replies: [insertReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(kind: .element, componentName: "section", props: ["class": .string("hero")], slots: [:], sourceSpan: [0, 0], richText: nil)
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-6", targetVersion: "sha256:stale000000", op: op))

        guard case .rejected(let reason, let message, let freshModel) = result else { Issue.record("expected .rejected, got \(result)"); return }
        #expect(reason == .hostError)
        #expect(message?.isEmpty == false)
        #expect(freshModel == nil)
        // Only the insert call happened — no follow-up was attempted with a missing node id.
        #expect(editRouter.messages.count == 1)
    }

    @Test func insertBlockFollowUpSetAttrFailureRejectsAndStopsImmediately() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            Issue.record("should not re-fetch when a follow-up setAttr fails")
            return MCPClient.ToolCallResult(content: [], isError: false)
        })
        let insertReply = EditReply(id: "req-7", status: .applied, message: nil, inverseNodeId: "n42", postWriteVersion: "sha256:postwrite1")
        let failedSetAttr = EditReply(id: "req-7-attr-0", status: .failed, message: "stale")
        // A second canned reply that must NEVER be consumed if the transport really stops
        // immediately after the first follow-up fails.
        let neverReached = EditReply(id: "req-7-attr-1", status: .applied, message: nil, postWriteVersion: "sha256:unreached")
        let editRouter = SequencedEditRouter(replies: [insertReply, failedSetAttr, neverReached])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(
            kind: .element, componentName: "section", props: ["only-prop": .string("value")],
            slots: [:], sourceSpan: [0, 0], richText: nil)
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-7", targetVersion: "sha256:stale000000", op: op))

        guard case .rejected(let reason, let message, let freshModel) = result else { Issue.record("expected .rejected, got \(result)"); return }
        #expect(reason == .hostError)
        #expect(message?.contains("only-prop") == true)
        #expect(freshModel == nil)
        // Insert + the one failed follow-up — the second prop's setAttr must never be sent.
        #expect(editRouter.messages.count == 2)
    }

    // Review finding (Important): PageModelBlockAdapter maps every valueless HTML attribute
    // (disabled/required/open/checked/...) to PropValue.null, and duplicateSelectedBlock — the
    // motivating caller for this whole fix — copies props verbatim. Sending a setAttr for a
    // .null prop would ask to REMOVE an attribute that was never on the just-inserted node,
    // which the sidecar refuses as no-match — wrongly failing the whole insert. .null props must
    // be skipped, not sent, while non-null props in the same insert still go through normally.
    @Test func insertBlockSkipsNullValuedPropsButSendsOthers() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh333333"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let insertReply = EditReply(id: "req-9", status: .applied, message: nil, inverseNodeId: "n42", postWriteVersion: "sha256:postwrite1")
        let classReply = EditReply(id: "req-9-attr-0", status: .applied, message: nil, postWriteVersion: "sha256:postwrite2")
        let editRouter = SequencedEditRouter(replies: [insertReply, classReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        // A duplicated `<button class="cta" disabled>` — `disabled` decodes as PropValue.null.
        let content = BlockNodeContent(
            kind: .element, componentName: "button", props: ["class": .string("cta"), "disabled": .null],
            slots: [:], sourceSpan: [0, 0], richText: nil)
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-9", targetVersion: "sha256:stale000000", op: op))

        guard case .applied(let model) = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(model.version == "sha256:fresh333333")
        // Insert + exactly ONE follow-up (for "class") — "disabled" must never generate a setAttr.
        #expect(editRouter.messages.count == 2)
        let followUp = editRouter.messages[1]
        #expect(followUp.op == EditMessage.Op.setAttr)
        #expect(attrValue(followUp, "name") == .string("class"))
    }

    // A block whose props are ALL .null (e.g. duplicating an element with only boolean
    // attributes, like `<hr hidden>`) needs no setAttr follow-up at all — it must succeed even
    // though the insert reply below carries no inverseNodeId/postWriteVersion, proving the
    // nodeId/version guard is only enforced when a follow-up would actually be sent.
    @Test func insertBlockWithOnlyNullPropsIssuesNoFollowUpAndSucceeds() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh444444"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let insertReply = EditReply(id: "req-10", status: .applied, message: nil) // no inverseNodeId/postWriteVersion
        let editRouter = SequencedEditRouter(replies: [insertReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(kind: .element, componentName: "hr", props: ["hidden": .null], slots: [:], sourceSpan: [0, 0], richText: nil)
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-10", targetVersion: "sha256:stale000000", op: op))

        guard case .applied(let model) = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(model.version == "sha256:fresh444444")
        #expect(editRouter.messages.count == 1)
    }

    // #1617: an insertBlock whose `block.richText` is non-empty must follow up with an `editText`
    // call addressed at the real (server-assigned) node id — the sidecar's `insertBlock`/
    // `insert-node` wire schema has no text-content field at all (only `nodeSpec(for:)`'s tag
    // reaches the wire, see `WYSIWYGOpTranslator`), so without this follow-up the text an
    // `AddTextBlockIntent` caller supplies would be silently dropped.
    @Test func insertBlockWithRichTextIssuesEditTextFollowUp() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh555555"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let insertReply = EditReply(id: "req-11", status: .applied, message: nil, inverseNodeId: "n42", postWriteVersion: "sha256:postwrite1")
        let editTextReply = EditReply(id: "req-11-text", status: .applied, message: nil, postWriteVersion: "sha256:postwrite2")
        let editRouter = SequencedEditRouter(replies: [insertReply, editTextReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(
            kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0],
            richText: [RichTextRun(kind: .text, text: "Hello world")])
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-11", targetVersion: "sha256:stale000000", op: op))

        guard case .applied(let model) = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(model.version == "sha256:fresh555555")
        #expect(editRouter.messages.count == 2)
        #expect(editRouter.messages[0].op == EditMessage.Op.insertBlock)

        let followUp = editRouter.messages[1]
        #expect(followUp.op == EditMessage.Op.editText)
        #expect(attrValue(followUp, "textNodeId") == .string("n42"))
        guard case .array(let runs)? = attrValue(followUp, "runs"), case .object(let run)? = runs.first else {
            Issue.record("expected a runs array with one run"); return
        }
        #expect(run["text"] == .string("Hello world"))
    }

    // When an insertBlock carries BOTH props and richText, the setAttr follow-up(s) go first and
    // the editText follow-up last, with baseVersion chaining through every reply in order —
    // exercises the two follow-up kinds composing rather than either being tested in isolation.
    @Test func insertBlockWithPropsAndRichTextChainsSetAttrThenEditText() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh666666"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let insertReply = EditReply(id: "req-12", status: .applied, message: nil, inverseNodeId: "n42", postWriteVersion: "sha256:postwrite1")
        let setAttrReply = EditReply(id: "req-12-attr-0", status: .applied, message: nil, postWriteVersion: "sha256:postwrite2")
        let editTextReply = EditReply(id: "req-12-text", status: .applied, message: nil, postWriteVersion: "sha256:postwrite3")
        let editRouter = SequencedEditRouter(replies: [insertReply, setAttrReply, editTextReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(
            kind: .text, componentName: "p", props: ["class": .string("lead")], slots: [:], sourceSpan: [0, 0],
            richText: [RichTextRun(kind: .text, text: "Hello world")])
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-12", targetVersion: "sha256:stale000000", op: op))

        guard case .applied = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(editRouter.messages.count == 3)
        #expect(editRouter.messages[0].op == EditMessage.Op.insertBlock)
        #expect(editRouter.messages[1].op == EditMessage.Op.setAttr)
        #expect(editRouter.messages[2].op == EditMessage.Op.editText)
        // The editText follow-up's baseVersion is the setAttr reply's postWriteVersion, not the
        // insert's — proves the chain threads through both follow-up kinds in sequence.
        #expect(attrValue(editRouter.messages[2], "baseVersion") == .string("sha256:postwrite2"))
    }

    // Regression guard: an insertBlock with EMPTY props must behave exactly as before this fix —
    // a single insert call, no setAttr follow-ups, straight through to the re-fetch.
    @Test func insertBlockWithEmptyPropsIssuesNoFollowUp() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh222222"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let insertReply = EditReply(id: "req-8", status: .applied, message: nil)
        let editRouter = SequencedEditRouter(replies: [insertReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: nil)
        let op = Op.insertBlock(parentId: rootParentID, slot: "default", index: 0, newId: "n9", block: content)
        let result = await transport.sendOp(OpEnvelope(id: "req-8", targetVersion: "sha256:stale000000", op: op))

        guard case .applied(let model) = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(model.version == "sha256:fresh222222")
        #expect(editRouter.messages.count == 1)
        #expect(editRouter.messages[0].op == EditMessage.Op.insertBlock)
    }

    @Test func sendOpReportingServerInverseSurfacesTheDecodedInverse() async {
        let pageModelClient = PageModelClient(toolCaller: { name, _ in
            #expect(name == "get_page_model")
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh111111"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let editRouter = FakeEditRouter(reply: EditReply(
            id: "req-1", status: .applied, message: nil,
            inverseOp: "deleteBlock", inverseComponent: .object(["nodeId": .string("n7"), "baseVersion": .string("sha256:fresh111111")])))
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let op = Op.setDesignToken(tokenName: "--color-primary", value: "#111", previousValue: "#000")
        let (result, serverInverse) = await transport.sendOpReportingServerInverse(OpEnvelope(id: "req-1", targetVersion: "sha256:stale000000", op: op))

        guard case .applied = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(serverInverse?.op == "deleteBlock")
        #expect(serverInverse?.component == .object(["nodeId": .string("n7"), "baseVersion": .string("sha256:fresh111111")]))
    }

    @Test func sendOpReportingServerInverseIsNilWhenReplyCarriesNoInverse() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh111111"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let editRouter = FakeEditRouter(reply: EditReply(id: "req-1", status: .applied, message: nil))
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let op = Op.setDesignToken(tokenName: "--color-primary", value: "#111", previousValue: "#000")
        let (_, serverInverse) = await transport.sendOpReportingServerInverse(OpEnvelope(id: "req-1", targetVersion: "sha256:stale000000", op: op))

        #expect(serverInverse == nil)
    }

    @Test func applyServerInverseReplaysVerbatimAndReportsItsOwnFreshInverse() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:afterundo111"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let capturedMessage = LockedValue<EditMessage?>(nil)
        let editRouter = RecordingEditRouter(reply: EditReply(
            id: "undo-1", status: .applied, message: nil,
            inverseOp: "insertBlock", inverseComponent: .object(["parentId": .string("n2")]))) { capturedMessage.value = $0 }
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let inverse = WireInverse(op: "deleteBlock", component: .object(["nodeId": .string("n7"), "baseVersion": .string("sha256:beforeundo")]))
        let (result, freshInverse) = await transport.applyServerInverse(inverse, requestId: "undo-1")

        guard case .applied = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(capturedMessage.value?.op == "deleteBlock")
        #expect(capturedMessage.value?.component == .object(["nodeId": .string("n7"), "baseVersion": .string("sha256:beforeundo")]))
        #expect(capturedMessage.value?.id == "undo-1")
        #expect(freshInverse?.op == "insertBlock")
    }

    @Test func applyServerInverseRejectsWhenComponentPathTargetsADifferentFile() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            Issue.record("should not re-fetch the model — the mismatch must reject before any apply")
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:unused"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let applyWasCalled = LockedValue(false)
        let editRouter = RecordingEditRouter(reply: EditReply(id: "undo-1", status: .applied, message: nil)) { _ in applyWasCalled.value = true }
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        // `component.path` names a different file than this transport's own `path` — the sidecar's
        // resolvers key their file-write off this field, so replaying it verbatim here would write
        // to the wrong file.
        let inverse = WireInverse(op: "deleteBlock", component: .object(["path": .string("src/pages/about.astro"), "nodeId": .string("n7")]))
        let (result, freshInverse) = await transport.applyServerInverse(inverse, requestId: "undo-1")

        guard case .rejected(let reason, _, let freshModel) = result else {
            Issue.record("expected .rejected, got \(result)")
            return
        }
        #expect(reason == .hostError)
        #expect(freshModel == nil)
        #expect(freshInverse == nil)
        #expect(applyWasCalled.value == false)
    }

    @Test func applyServerInverseAllowsAComponentWithNoPathKey() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:afterundo222"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let editRouter = FakeEditRouter(reply: EditReply(id: "undo-1", status: .applied, message: nil))
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        // No "path" key at all — absence isn't evidence of a mismatch, so this must still replay.
        let inverse = WireInverse(op: "deleteBlock", component: .object(["nodeId": .string("n7")]))
        let (result, _) = await transport.applyServerInverse(inverse, requestId: "undo-1")

        guard case .applied = result else {
            Issue.record("expected .applied, got \(result)")
            return
        }
    }

    // #2351: Duplicate of a container block goes to the sidecar as ONE duplicateBlock op naming
    // the original — the sidecar copies the children, attributes and text from the source — so
    // none of a fresh insert's setAttr/editText follow-ups are sent. The reply's inverse (a
    // deleteBlock of the copy) is what Undo replays.
    @Test func duplicateSendsOneDuplicateBlockOpAndReportsTheCopysDeleteAsInverse() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh999999"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let inverseComponent: JSONValue = .object([
            "path": .string("src/pages/index.astro"), "nodeId": .string("n12"), "baseVersion": .string("sha256:postwrite1"),
        ])
        let duplicateReply = EditReply(
            id: "req-dup", status: .applied, message: nil,
            inverseOp: "deleteBlock", inverseComponent: inverseComponent)
        let editRouter = SequencedEditRouter(replies: [duplicateReply])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(
            kind: .element, componentName: "section", props: ["class": .string("hero")],
            slots: ["default": ["n6", "n7"]], sourceSpan: [10, 90],
            richText: [RichTextRun(kind: .text, text: "Title")], duplicateOf: "n5")
        let op = Op.insertBlock(parentId: "n2", slot: "default", index: 1, newId: "app-uuid", block: content)
        let (result, serverInverse) = await transport.sendOpReportingServerInverse(
            OpEnvelope(id: "req-dup", targetVersion: "sha256:base", op: op))

        guard case .applied(let model) = result else { Issue.record("expected .applied, got \(result)"); return }
        #expect(model.version == "sha256:fresh999999")
        #expect(editRouter.messages.count == 1)
        #expect(editRouter.messages.first?.op == EditMessage.Op.duplicateBlock)
        #expect(editRouter.messages.first.flatMap { attrValue($0, "nodeId") } == .string("n5"))
        #expect(serverInverse?.op == "deleteBlock")
        #expect(serverInverse?.component == inverseComponent)

        // Undo replays that inverse as is: a deleteBlock of the copy, not of the original.
        let undoRouter = SequencedEditRouter(replies: [EditReply(id: "undo-1", status: .applied, message: nil)])
        let undoTransport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: undoRouter, rootId: "n0")
        let (undoResult, _) = await undoTransport.applyServerInverse(try! #require(serverInverse), requestId: "undo-1")
        guard case .applied = undoResult else { Issue.record("expected .applied, got \(undoResult)"); return }
        #expect(undoRouter.messages.first?.op == EditMessage.Op.deleteBlock)
        #expect(undoRouter.messages.first.flatMap { attrValue($0, "nodeId") } == .string("n12"))
    }

    // #2351 review: the only correct undo for a duplicate is the sidecar's deleteBlock of the copy.
    // An applied reply with no inverse must not let the controller fall back to the client-side
    // inverse (which names the app-side newId), so it comes back as a rejection that still carries
    // the fresh model.
    @Test func duplicateAppliedWithoutInverseIsRejectedWithTheFreshModel() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh999999"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let editRouter = SequencedEditRouter(replies: [EditReply(id: "req-dup", status: .applied, message: nil)])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: editRouter, rootId: "n0")

        let content = BlockNodeContent(
            kind: .element, componentName: "section", props: [:], slots: ["default": ["n6"]], sourceSpan: [0, 0], duplicateOf: "n5")
        let op = Op.insertBlock(parentId: "n2", slot: "default", index: 1, newId: "app-uuid", block: content)
        let (result, serverInverse) = await transport.sendOpReportingServerInverse(
            OpEnvelope(id: "req-dup", targetVersion: "sha256:base", op: op))

        guard case .rejected(let reason, _, let freshModel) = result else { Issue.record("expected .rejected, got \(result)"); return }
        #expect(reason == .hostError)
        #expect(freshModel?.version == "sha256:fresh999999")
        #expect(serverInverse == nil)
    }

    // #2831: Undo of a split or a join is the sidecar's own replaceBlocks, whose node ids are the ones
    // in the written page. The client-side inverse names the engine's made-up id, so an applied reply
    // with no inverse is a rejection that carries the fresh model.
    @Test func replaceBlocksReportsTheSidecarsInverseAndNeverFallsBack() async {
        let pageModelClient = PageModelClient(toolCaller: { _, _ in
            let data = try! JSONEncoder().encode(emptyPageModel(version: "sha256:fresh999999"))
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: String(data: data, encoding: .utf8))], isError: false)
        })
        let inverseComponent: JSONValue = .object([
            "path": .string("src/pages/index.astro"), "nodeIds": .array([.string("n5"), .string("n7")]),
        ])
        let router = SequencedEditRouter(replies: [
            EditReply(id: "r1", status: .applied, message: nil, inverseOp: "replaceBlocks", inverseComponent: inverseComponent),
            EditReply(id: "r2", status: .applied, message: nil),
        ])
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: pageModelClient, editRouter: router, rootId: "n0")
        let paragraph = BlockNode(id: "n5", kind: .text, componentName: "p", props: [:], slots: [:], sourceSpan: [0, 0], richText: [])
        var added = paragraph
        added.id = "made-up"
        let op = Op.replaceBlocks(
            parentId: "n1", slot: "default", removed: [paragraph],
            inserted: [NewBlock(paragraph, attrsFrom: "n5"), NewBlock(added, attrsFrom: "n5")])

        let (applied, inverse) = await transport.sendOpReportingServerInverse(OpEnvelope(id: "r1", targetVersion: "v", op: op))
        guard case .applied = applied else { Issue.record("expected .applied, got \(applied)"); return }
        #expect(router.messages.map(\.op) == [EditMessage.Op.replaceBlocks])
        #expect(inverse == WireInverse(op: "replaceBlocks", component: inverseComponent))

        let (refused, none) = await transport.sendOpReportingServerInverse(OpEnvelope(id: "r2", targetVersion: "v", op: op))
        guard case .rejected(_, _, let freshModel) = refused else { Issue.record("expected .rejected, got \(refused)"); return }
        #expect(freshModel?.version == "sha256:fresh999999")
        #expect(none == nil)
    }
}
