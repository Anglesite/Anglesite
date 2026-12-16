import Testing
import Foundation
@testable import AnglesiteCore

/// An edit set aside because its file also changed in another app (#2251) reaches the canvas as
/// `set-aside`, in the owner's terms, with the page's saved model.
@Suite("Set-aside replies")
struct SetAsideReplyTests {
    private static func pageModelJSON(version: String) -> String {
        let model = PageModel(version: version, path: "src/pages/index.astro", tree: .init(
            id: "n0", kind: .fragment, tag: nil, attrs: [], span: .init(start: 0, end: 0),
            loc: nil, text: nil, children: [], block: nil))
        return String(decoding: try! JSONEncoder().encode(model), as: UTF8.self)
    }

    @Test("the router passes the owner message through, tagged set-aside")
    func routerTagsSetAside() async {
        let router = MCPApplyEditRouter(
            toolCaller: { _, _ in
                MCPClient.ToolCallResult(content: [.init(type: "text", text: "{\"commit\":\"abc1234567890abcdef1234567890abcdef12345\"}")], isError: false)
            },
            persistEdit: { _ in throw SiteRuntimePersistenceError.setAside(paths: ["src/pages/about.md"], reason: .outsideEdits) })
        let reply = await router.apply(EditMessage(id: "e1", path: "src/pages/about.md", op: "editText", value: nil))

        #expect(reply.status == .failed)
        #expect(reply.reason == "set-aside")
        #expect(reply.commit == nil)
        #expect(reply.message == SiteRuntimePersistenceError.setAside(paths: ["src/pages/about.md"], reason: .outsideEdits).localizedDescription)
    }

    @Test("other save failures keep the old wording and get the not-saved tag, not set-aside")
    func routerLeavesOtherFailures() async {
        let router = MCPApplyEditRouter(
            toolCaller: { _, _ in MCPClient.ToolCallResult(content: [.init(type: "text", text: "{}")], isError: false) },
            persistEdit: { _ in throw SiteRuntimePersistenceError.syncFailed("boom") })
        let reply = await router.apply(EditMessage(id: "e1", path: "src/pages/about.md", op: "editText", value: nil))
        // #2292: the owner sees the not-saved copy; the raw text stays in `message` for details.
        #expect(reply.reason == EditReply.RouterReason.notSaved)
        #expect(reply.message?.contains("boom") == true)
    }

    struct SetAsideRouter: EditRouter {
        func apply(_ message: EditMessage) async -> EditReply {
            EditReply(id: message.id, status: .failed, message: "kept", reason: "set-aside")
        }
    }

    @Test("the transport reports set-aside with the page's saved model")
    func transportMapsSetAside() async {
        let client = PageModelClient(toolCaller: { _, _ in
            MCPClient.ToolCallResult(content: [.init(type: "text", text: Self.pageModelJSON(version: "sha256:saved000000"))], isError: false)
        })
        let transport = SidecarWYSIWYGHostTransport(path: "src/pages/index.astro", pageModelClient: client, editRouter: SetAsideRouter(), rootId: "n0")
        let result = await transport.sendOp(OpEnvelope(
            id: "r1", targetVersion: "sha256:old000000000",
            op: .setDesignToken(tokenName: "t", value: "a", previousValue: "b")))

        guard case .rejected(let reason, let message, let fresh) = result else {
            Issue.record("expected .rejected, got \(result)")
            return
        }
        #expect(reason == .setAside)
        #expect(message == "kept")
        #expect(fresh?.version == "sha256:saved000000")
    }
}
