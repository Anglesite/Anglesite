import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite struct ACPAssistantTests {
    private actor FakeACPAgentTransport: ACPTransport {
        private var continuation: AsyncStream<JSONValue>.Continuation?
        private let stream: AsyncStream<JSONValue>
        private(set) var closeCallCount = 0
        private(set) var prompts: [JSONValue] = []

        init() {
            var cont: AsyncStream<JSONValue>.Continuation!
            stream = AsyncStream { cont = $0 }
            continuation = cont
        }

        func open() async throws {}
        nonisolated func inbound() -> AsyncStream<JSONValue> { stream }
        func close() async {
            closeCallCount += 1
            continuation?.finish()
        }

        func send(_ message: JSONValue) async throws {
            guard case .object(let obj) = message, case .string(let method)? = obj["method"],
                  case .int(let id)? = obj["id"] else { return }
            switch method {
            case "initialize":
                continuation?.yield(.object(["jsonrpc": .string("2.0"), "id": .int(id), "result": .object([:])]))
            case "session/new":
                continuation?.yield(.object(["jsonrpc": .string("2.0"), "id": .int(id), "result": .object(["sessionId": .string("sess-1")])]))
            case "session/prompt":
                if let params = obj["params"] { prompts.append(params) }
                continuation?.yield(.object(["jsonrpc": .string("2.0"), "method": .string("session/update"), "params": .object([
                    "sessionId": .string("sess-1"),
                    "update": .object(["sessionUpdate": .string("agent_message_chunk"), "content": .object(["type": .string("text"), "text": .string("Hi there")])]),
                ])]))
                continuation?.yield(.object(["jsonrpc": .string("2.0"), "id": .int(id), "result": .object(["stopReason": .string("end_turn")])]))
            default:
                break
            }
        }
    }

    private func makeAssistant() -> ACPAssistant {
        let connection = ACPAgentConnection(id: UUID(), name: "Test Agent", transport: .remote(url: URL(string: "https://example.com")!))
        return ACPAssistant(
            connection: connection,
            siteID: "site-1",
            sourceDirectory: URL(fileURLWithPath: "/tmp/site-1"),
            transportFactory: { FakeACPAgentTransport() }
        )
    }

    @Test func generateYieldsTheAgentsTextReply() async throws {
        let assistant = makeAssistant()
        let context = AssistantContext(siteID: "site-1", siteDirectory: URL(fileURLWithPath: "/tmp/site-1"))
        let stream = try await assistant.generate(prompt: "hello", context: context)
        var collected = ""
        for try await chunk in stream { collected += chunk }
        #expect(collected == "Hi there")
    }

    @Test("the agent gets the page and the selected element with the owner's message")
    func sendsTheSelection() async throws {
        let transport = FakeACPAgentTransport()
        let assistant = ACPAssistant(
            connection: ACPAgentConnection(id: UUID(), name: "Test Agent", transport: .remote(url: URL(string: "https://example.com")!)),
            siteID: "site-1", sourceDirectory: URL(fileURLWithPath: "/tmp/site-1"), transportFactory: { transport })
        let context = AssistantContext(
            siteID: "site-1", siteDirectory: URL(fileURLWithPath: "/tmp/site-1"), currentPageRoute: "/about",
            selectedElement: SelectedElement(id: "n1", file: "src/pages/about.astro", tag: "h1", text: "Fresh bread"))
        for await _ in try await assistant.converse(prompt: "Make this shorter", context: context) {}

        let sent = try #require(await transport.prompts.first)
        let text = String(describing: sent)
        #expect(text.contains("/about"))
        #expect(text.contains("Fresh bread"))
        #expect(text.contains("Make this shorter"))
    }

    @Test func capabilitiesReportsTheConnectionName() {
        let connection = ACPAgentConnection(id: UUID(), name: "My Agent", transport: .remote(url: URL(string: "https://example.com")!))
        let assistant = ACPAssistant(
            connection: connection, siteID: "site-1", sourceDirectory: URL(fileURLWithPath: "/tmp/site-1"),
            transportFactory: { FakeACPAgentTransport() })
        #expect(assistant.capabilities.providerName == "My Agent")
    }

    // MARK: deinit tears down the underlying client

    @Test func deinitTearsDownTheUnderlyingClient() async throws {
        let transport = FakeACPAgentTransport()
        var assistant: ACPAssistant? = ACPAssistant(
            connection: ACPAgentConnection(id: UUID(), name: "Test Agent", transport: .remote(url: URL(string: "https://example.com")!)),
            siteID: "site-1",
            sourceDirectory: URL(fileURLWithPath: "/tmp/site-1"),
            transportFactory: { transport }
        )
        let context = AssistantContext(siteID: "site-1", siteDirectory: URL(fileURLWithPath: "/tmp/site-1"))
        // Force the lazy connection so `client` is actually set — otherwise there'd be nothing
        // for `deinit` to tear down, and this test would pass vacuously.
        _ = try await assistant?.generate(prompt: "hello", context: context)

        assistant = nil  // drop the last reference — triggers `deinit`

        // `deinit` hands teardown to a detached `Task`, which has no synchronization point this
        // test can await directly — wait for it rather than guessing how long it needs.
        try await waitUntil("deinit's detached teardown Task to close the transport") {
            await transport.closeCallCount > 0
        }
    }
}
