import Foundation
import Testing
import AnglesiteCore

/// `ComponentModelClient.fetchNodeSource` and the Copy payload (#2316): what outline Copy reads
/// from the sidecar's `get_node_source` (`anglesite-skills#487`) and puts on the pasteboard.
struct NodeSourceFetchTests {
    /// A client that records the call and answers with `text`.
    private func client(text: String, isError: Bool = false, calls: CallLog) -> ComponentModelClient {
        ComponentModelClient(toolCaller: { name, arguments in
            await calls.record(name, arguments)
            return MCPClient.ToolCallResult(content: [.init(type: "text", text: text)], isError: isError)
        })
    }

    actor CallLog {
        private(set) var calls: [(String, JSONValue)] = []
        func record(_ name: String, _ arguments: JSONValue) { calls.append((name, arguments)) }
    }

    @Test("sends path, node id and version to get_node_source, and decodes markup and imports")
    func fetches() async throws {
        let calls = CallLog()
        let reply = #"{"type":"anglesite:node-source","path":"src/components/Card.astro","nodeId":"n4","version":"sha256:abc","markup":"<Badge />","imports":[{"localName":"Badge","componentPath":"src/components/Badge.astro"}]}"#
        let source = try await client(text: reply, calls: calls)
            .fetchNodeSource(path: "src/components/Card.astro", nodeId: "n4", baseVersion: "sha256:abc")

        #expect(source == .init(markup: "<Badge />", imports: [.init(localName: "Badge", componentPath: "src/components/Badge.astro")]))
        let call = try #require(await calls.calls.first)
        #expect(call.0 == "get_node_source")
        #expect(call.1 == .object([
            "path": .string("src/components/Card.astro"), "nodeId": .string("n4"), "baseVersion": .string("sha256:abc"),
        ]))
    }

    @Test("a refusal comes back reason-coded, so a stale read can be told apart")
    func refusal() async {
        let reply = #"{"type":"anglesite:node-source-failed","reason":"stale","detail":"changed"}"#
        await #expect(throws: ComponentModelClient.ModelError.toolFailed(reason: "stale", detail: "changed")) {
            try await client(text: reply, isError: true, calls: CallLog())
                .fetchNodeSource(path: "src/components/Card.astro", nodeId: "n4", baseVersion: "v")
        }
    }

    @Test("a sidecar without the tool fails as an unknown tool error")
    func olderSidecar() async {
        await #expect(throws: ComponentModelClient.ModelError.toolFailed(reason: "unknown", detail: "Unknown tool: get_node_source")) {
            try await client(text: "Unknown tool: get_node_source", isError: true, calls: CallLog())
                .fetchNodeSource(path: "src/components/Card.astro", nodeId: "n4", baseVersion: "v")
        }
    }

    @Test("a copied node's payload carries the read markup and imports, the same as a cut's")
    func copiedPayload() {
        let imports = [ComponentStructureEditBuilder.RawImport(localName: "Badge", componentPath: "src/components/Badge.astro")]
        let payload = WYSIWYGBlockClipboardPayload.copied(
            kind: .astro, componentName: "Badge", source: .init(markup: "<Badge />", imports: imports), siteID: "site-a")

        #expect(payload.siteID == "site-a")
        #expect(payload.content.markup == "<Badge />")
        #expect(payload.content.imports == imports)
        #expect(payload.wouldNest(intoComponentAt: "src/components/Badge.astro"))
        #expect(WYSIWYGBlockClipboardPayload.copied(
            kind: .element, componentName: "p", source: .init(markup: "<p>a</p>", imports: []), siteID: nil).content.imports == nil)
    }
}
