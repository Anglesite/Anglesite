import Testing
import Foundation
@testable import AnglesiteCore

/// A save that's waiting on outside edits (#2251) reaches the canvas as `save-pending`, in the
/// owner's terms, with the page's current model.
@Suite("Save pending replies")
struct SavePendingReplyTests {
    private static func pageModelJSON(version: String) -> String {
        let model = PageModel(version: version, path: "src/pages/index.astro", tree: .init(
            id: "n0", kind: .fragment, tag: nil, attrs: [], span: .init(start: 0, end: 0),
            loc: nil, text: nil, children: [], block: nil))
        return String(decoding: try! JSONEncoder().encode(model), as: UTF8.self)
    }

    @Test("the router passes the owner message through, tagged save-pending")
    func routerTagsPendingSave() async {
        let router = MCPApplyEditRouter(
            toolCaller: { _, _ in
                MCPClient.ToolCallResult(content: [.init(type: "text", text: "{\"commit\":\"abc1234567890abcdef1234567890abcdef12345\"}")], isError: false)
            },
            persistEdit: { _ in throw SiteRuntimePersistenceError.savePendingOutsideEdits(paths: ["src/pages/about.md"]) })
        let reply = await router.apply(EditMessage(id: "e1", path: "src/pages/about.md", op: "editText", value: nil))

        #expect(reply.status == .failed)
        #expect(reply.reason == "save-pending")
        #expect(reply.commit == nil)
        #expect(reply.message == SiteRuntimePersistenceError.savePendingOutsideEdits(paths: ["src/pages/about.md"]).localizedDescription)
    }

    @Test("other save failures keep the old wording and no save-pending tag")
    func routerLeavesOtherFailures() async {
        let router = MCPApplyEditRouter(
            toolCaller: { _, _ in MCPClient.ToolCallResult(content: [.init(type: "text", text: "{}")], isError: false) },
            persistEdit: { _ in throw SiteRuntimePersistenceError.syncFailed("boom") })
        let reply = await router.apply(EditMessage(id: "e1", path: "src/pages/about.md", op: "editText", value: nil))
        #expect(reply.reason == nil)
        #expect(reply.message?.contains("boom") == true)
    }

    struct PendingRouter: EditRouter {
        func apply(_ message: EditMessage) async -> EditReply {
            EditReply(id: message.id, status: .failed, message: "kept", reason: "save-pending")
        }
    }

    @Test("the transport reports save-pending with the page's current model")
    func transportMapsPendingSave() async {
        let client = PageModelClient(toolCaller: { _, _ in
            MCPClient.ToolCallResult(content: [.init(type: "text", text: Self.pageModelJSON(version: "sha256:pending00000"))], isError: false)
        })
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: client, editRouter: PendingRouter(), rootId: "n0")
        let result = await transport.sendOp(OpEnvelope(
            id: "r1", targetVersion: "sha256:old000000000",
            op: .setDesignToken(tokenName: "t", value: "a", previousValue: "b")))

        guard case .rejected(let reason, let message, let fresh) = result else {
            Issue.record("expected .rejected, got \(result)")
            return
        }
        #expect(reason == .savePending)
        #expect(message == "kept")
        #expect(fresh?.version == "sha256:pending00000")
    }
}
