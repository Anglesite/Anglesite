import Testing
import Foundation
@testable import AnglesiteCore

/// A dedicated `URLProtocol` stub for these tests — modeled on `HTTPTransportTests.swift`'s
/// `StubURLProtocol` (and `ACPHTTPTransportTests.swift`'s `ACPStubURLProtocol`) but a separate
/// type/instance so this suite's per-test queue mutations can never race with those suites',
/// even though Swift Testing can run all three concurrently (each is independently `.serialized`,
/// which only serializes tests *within* a suite, not across suites — see
/// `Tests/AnglesiteCoreTests/ACPHTTPTransportTests.swift:5-8`'s identical rationale).
/// Request handling is shared with the other bridge suites in `MCPBridgeStub`.
final class SafariMCPBridgeClientStubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var queue: [MCPBridgeStub.Response] = []
    nonisolated(unsafe) static var lastSessionHeaders: [String?] = []
    /// Each JSON-RPC message the client sent, decoded, in order.
    nonisolated(unsafe) static var sentMessages: [[String: Any]] = []

    static func reset() { queue = []; lastSessionHeaders = []; sentMessages = [] }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastSessionHeaders.append(request.value(forHTTPHeaderField: "Mcp-Session-Id"))
        let message = MCPBridgeStub.message(of: request)
        if let message { Self.sentMessages.append(message) }
        MCPBridgeStub.send(MCPBridgeStub.reply(to: request, message: message, queue: &Self.queue), for: request, on: self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
struct SafariMCPBridgeClientTests {
    /// The stub answers every request at once, from memory, so this limit only has to outlast
    /// scheduler delay on a busy CI runner — not a real network round trip. It replaces the tighter
    /// limits these tests used before (`connect(timeout: 10)` and `listTools`' 5 s
    /// `NetworkTimeouts.mcpToolsListRequest` default): on a starved CI runner, "connect sends a
    /// real initialize request…" took 42 s to pass and "listTools decodes the tools array" then
    /// failed with `.timeout` (#2466). Same pattern as `SafariVerificationPassTests.ciConnectTimeout`.
    /// The failure tests still end at once, because an empty queue answers HTTP 500 immediately.
    private let ciTimeout: TimeInterval = 30

    private static func json(_ body: String) -> MCPBridgeStub.Response {
        MCPBridgeStub.Response(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8))
    }

    private func makeClient(logCenter: LogCenter = LogCenter()) -> SafariMCPBridgeClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SafariMCPBridgeClientStubURLProtocol.self]
        return SafariMCPBridgeClient(
            endpoint: URL(string: "http://127.0.0.1:4399/mcp")!,
            urlSession: URLSession(configuration: config),
            logCenter: logCenter
        )
    }

    @Test("connect sends a real initialize request and decodes serverInfo") func connectDecodesServerInfo() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize())

        let logCenter = LogCenter()
        let client = makeClient(logCenter: logCenter)
        let info = try await client.connect(timeout: ciTimeout)
        #expect(info == SafariMCPBridgeClient.ServerInfo(name: "Safari", version: "1.0.0", protocolVersion: "2024-11-05"))

        // The initialize request (the first one) has no session header yet. [String?].first
        // returns Optional<Optional<String>>, so compare against the array directly.
        #expect(!SafariMCPBridgeClientStubURLProtocol.lastSessionHeaders.isEmpty && SafariMCPBridgeClientStubURLProtocol.lastSessionHeaders[0] == nil)
        // The client sent initialize, then notifications/initialized once the server answered.
        let methods = SafariMCPBridgeClientStubURLProtocol.sentMessages.compactMap { $0["method"] as? String }
        #expect(Array(methods.prefix(2)) == ["initialize", "notifications/initialized"])

        let logged = await logCenter.snapshot()
        #expect(logged.contains { $0.source == "safari-mcp" && $0.stream == .stdout && $0.text.contains("Safari") })
        await client.close()
    }

    @Test("connect offers the newest handshake revision and accepts an older one") func connectNegotiatesVersion() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize())

        let client = makeClient()
        let info = try await client.connect(timeout: ciTimeout)
        let initialize = SafariMCPBridgeClientStubURLProtocol.sentMessages.first { $0["method"] as? String == "initialize" }
        let offered = (initialize?["params"] as? [String: Any])?["protocolVersion"] as? String
        // The hand-built client asked for 2024-11-05 only; the SDK offers the newest revision it
        // implements and settles on the one the server answers with.
        #expect(offered == "2025-11-25")
        #expect(info.protocolVersion == "2024-11-05")
        // Nothing sent `server/discover`: the bridge only speaks the initialize handshake.
        #expect(!SafariMCPBridgeClientStubURLProtocol.sentMessages.contains { $0["method"] as? String == "server/discover" })
        await client.close()
    }

    @Test("connect strips control characters from the server's self-reported name") func connectSanitizesServerInfo() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"result":{"protocolVersion":"2024-11-05","capabilities":{},"serverInfo":{"name":"Saf\nari","version":"1.0.0"}}}"#
        ))
        let client = makeClient()
        let info = try await client.connect(timeout: ciTimeout)
        #expect(info.name == "Safari")
        await client.close()
    }

    @Test("listTools decodes the tools array") func listToolsDecodes() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize())
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"result":{"tools":[{"name":"browser_console_messages","description":"Read console","inputSchema":{"type":"object"}}]}}"#
        ))

        let client = makeClient()
        _ = try await client.connect(timeout: ciTimeout)
        let tools = try await client.listTools(timeout: ciTimeout)
        #expect(tools == [.init(name: "browser_console_messages", description: "Read console")])
        await client.close()
    }

    @Test("listTools follows nextCursor to the last page") func listToolsPaginates() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize())
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"result":{"tools":[{"name":"a","inputSchema":{"type":"object"}}],"nextCursor":"page-2"}}"#
        ))
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"result":{"tools":[{"name":"b","inputSchema":{"type":"object"}}]}}"#
        ))

        let client = makeClient()
        _ = try await client.connect(timeout: ciTimeout)
        let tools = try await client.listTools(timeout: ciTimeout)
        #expect(tools.map(\.name) == ["a", "b"])
        await client.close()
    }

    @Test("listTools stops when the bridge repeats a cursor") func listToolsStopsOnRepeatedCursor() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize())
        for _ in 0..<3 {
            SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
                #"{"jsonrpc":"2.0","id":0,"result":{"tools":[{"name":"a","inputSchema":{"type":"object"}}],"nextCursor":"same"}}"#
            ))
        }

        let client = makeClient()
        _ = try await client.connect(timeout: ciTimeout)
        await #expect(throws: SafariMCPBridgeClient.ClientError.invalidResponse("tools/list pagination did not terminate")) {
            _ = try await client.listTools(timeout: ciTimeout)
        }
        await client.close()
    }

    @Test("connect treats an empty server version as absent") func connectTreatsEmptyVersionAsAbsent() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"result":{"protocolVersion":"2024-11-05","capabilities":{},"serverInfo":{"name":"Safari","version":""}}}"#
        ))
        let client = makeClient()
        let info = try await client.connect(timeout: ciTimeout)
        #expect(info.version == nil)
        await client.close()
    }

    @Test("a JSON-RPC error response surfaces as ClientError.rpcError") func rpcErrorSurfaces() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"error":{"code":-32000,"message":"nope"}}"#
        ))
        let client = makeClient()
        do {
            _ = try await client.connect(timeout: ciTimeout)
            Issue.record("expected ClientError.rpcError to be thrown")
        } catch SafariMCPBridgeClient.ClientError.rpcError(let code, let message) {
            #expect(code == -32000)
            #expect(message == "nope")
        }
        await client.close()
    }

    @Test("connection failure logs to LogCenter and rethrows") func connectionFailureLogs() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        // Empty queue -> the stub answers 500 by default.
        let logCenter = LogCenter()
        let client = makeClient(logCenter: logCenter)
        await #expect(throws: (any Error).self) {
            _ = try await client.connect(timeout: ciTimeout)
        }
        let logged = await logCenter.snapshot()
        #expect(logged.contains { $0.source == "safari-mcp" && $0.stream == .stderr })
        await client.close()
    }

    @Test("a request before connect throws instead of hanging") func requestBeforeConnectThrows() async throws {
        let client = makeClient()
        await #expect(throws: (any Error).self) {
            _ = try await client.listTools(timeout: ciTimeout)
        }
    }

    @Test("callTool decodes text and image content blocks") func callToolDecodesContent() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize())
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(#"""
            {"jsonrpc":"2.0","id":0,"result":{"isError":false,"content":[
              {"type":"text","text":"hello"},
              {"type":"image","data":"YWJj","mimeType":"image/png"}
            ]}}
            """#))

        let client = makeClient()
        _ = try await client.connect(timeout: ciTimeout)
        let result = try await client.callTool(name: "get_page_content", arguments: .object(["url": .string("https://example.com/")]))
        #expect(result.content == [
            .init(type: "text", text: "hello", data: nil, mimeType: nil),
            .init(type: "image", text: nil, data: "YWJj", mimeType: "image/png"),
        ])
        let call = SafariMCPBridgeClientStubURLProtocol.sentMessages.first { $0["method"] as? String == "tools/call" }
        let params = call?["params"] as? [String: Any]
        #expect(params?["name"] as? String == "get_page_content")
        #expect((params?["arguments"] as? [String: Any])?["url"] as? String == "https://example.com/")
        await client.close()
    }

    @Test("callTool throws ClientError.toolError when isError is true") func callToolSurfacesToolError() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize())
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"result":{"isError":true,"content":[{"type":"text","text":"boom"}]}}"#
        ))

        let client = makeClient()
        _ = try await client.connect(timeout: ciTimeout)
        do {
            _ = try await client.callTool(name: "navigate_to_url")
            Issue.record("expected ClientError.toolError to be thrown")
        } catch SafariMCPBridgeClient.ClientError.toolError(let message) {
            #expect(message == "boom")
        }
        await client.close()
    }

    @Test("callTool replays the captured Mcp-Session-Id") func callToolReplaysSessionID() async throws {
        SafariMCPBridgeClientStubURLProtocol.reset()
        SafariMCPBridgeClientStubURLProtocol.queue.append(MCPBridgeStub.initialize(sessionID: "sess-77"))
        SafariMCPBridgeClientStubURLProtocol.queue.append(Self.json(
            #"{"jsonrpc":"2.0","id":0,"result":{"isError":false,"content":[]}}"#
        ))

        let client = makeClient()
        _ = try await client.connect(timeout: ciTimeout)
        _ = try await client.callTool(name: "get_page_content")
        #expect(SafariMCPBridgeClientStubURLProtocol.lastSessionHeaders.last == "sess-77")
        await client.close()
    }
}
