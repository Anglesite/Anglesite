import Testing
import Foundation
import AnglesiteCore
import MCP
@testable import AnglesiteP2P

/// The transport now speaks the SDK's `Data` frames; these helpers keep the tests in `JSONValue`.
private extension WebRTCTransport {
    func sendJSON(_ value: JSONValue) async throws {
        try await send(JSONSerialization.data(withJSONObject: value.rawValue), options: TransportSendOptions())
    }
}

private func nextJSON(_ it: inout AsyncThrowingStream<Data, Error>.Iterator) async throws -> JSONValue? {
    guard let data = try await it.next() else { return nil }
    return JSONValue.from(try JSONSerialization.jsonObject(with: data))
}

@Suite struct WebRTCTransportTests {
    @Test func requestCrossesBridgeAndResponseReturns() async throws {
        let pair = InProcessP2PPair.make()
        let responder = MCPChannelResponder(connection: pair.b) { message in
            guard case let .object(fields) = message, fields["id"] != nil else { return nil }
            return .object(["jsonrpc": .string("2.0"), "id": fields["id"]!, "result": .object(["ok": .bool(true)])])
        }
        let serverTask = Task { await responder.run() }
        let transport = WebRTCTransport(connection: pair.a)
        try await transport.connect()
        let inbound = await transport.receive()
        try await transport.sendJSON(.object(["jsonrpc": .string("2.0"), "id": .int(1), "method": .string("initialize")]))
        var it = inbound.makeAsyncIterator()
        let reply = try await nextJSON(&it)
        guard case let .object(fields)? = reply else { Issue.record("no reply"); return }
        #expect(fields["result"] == .object(["ok": .bool(true)]))
        serverTask.cancel()
    }

    @Test func notificationGetsNoReply() async throws {
        let pair = InProcessP2PPair.make()
        let responder = MCPChannelResponder(connection: pair.b) { _ in nil }
        let serverTask = Task { await responder.run() }
        let transport = WebRTCTransport(connection: pair.a)
        try await transport.connect()
        try await transport.sendJSON(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/x")]))
        // Close the far end; the transport's inbound stream must finish without emitting.
        await pair.b.close()
        var it = await transport.receive().makeAsyncIterator()
        #expect(try await it.next() == nil)
        serverTask.cancel()
    }

    /// `disconnect()` must finish only this transport's own stream, never the shared `P2PConnection` —
    /// three other channels (`http`, `hmr`, `control`) depend on it staying up.
    @Test func closeFinishesOwnStreamButLeavesConnectionShared() async throws {
        let pair = InProcessP2PPair.make()
        let transport = WebRTCTransport(connection: pair.a)
        let inbound = await transport.receive()

        await transport.disconnect()
        var it = inbound.makeAsyncIterator()
        #expect(try await it.next() == nil)

        // The underlying connection must still carry traffic on another channel.
        let controlInbound = pair.b.inbound(.control)
        try await pair.a.send(Data("still-alive".utf8), on: .control)
        var controlIt = controlInbound.makeAsyncIterator()
        #expect(await controlIt.next() == Data("still-alive".utf8))
    }

    /// An undecodable frame on the `mcp` channel must be logged and skipped, never stall the
    /// pump — the next well-formed message still has to arrive.
    @Test func undecodableInboundFrameIsSkippedNotStalled() async throws {
        let pair = InProcessP2PPair.make()
        let transport = WebRTCTransport(connection: pair.a)
        let peerTransport = WebRTCTransport(connection: pair.b)
        try await peerTransport.connect()
        var it = await transport.receive().makeAsyncIterator()

        try await pair.b.send(Data([0xFF, 0x00, 0x01]), on: .mcp)
        let wellFormed: JSONValue = .object(["jsonrpc": .string("2.0"), "id": .int(7), "method": .string("ping")])
        try await peerTransport.sendJSON(wellFormed)
        #expect(try await nextJSON(&it) == wellFormed)
    }

    /// Same skip-not-stall guarantee on the host side: `MCPChannelResponder.run()` must not wedge
    /// on a garbage frame and must still answer the next well-formed request.
    @Test func responderSkipsUndecodableFrameThenAnswersNextRequest() async throws {
        let pair = InProcessP2PPair.make()
        let responder = MCPChannelResponder(connection: pair.b) { message in
            guard case let .object(fields) = message, fields["id"] != nil else { return nil }
            return .object(["jsonrpc": .string("2.0"), "id": fields["id"]!, "result": .object(["ok": .bool(true)])])
        }
        let serverTask = Task { await responder.run() }
        let transport = WebRTCTransport(connection: pair.a)
        try await transport.connect()
        var it = await transport.receive().makeAsyncIterator()

        try await pair.a.send(Data([0xFF, 0x00, 0x01]), on: .mcp)
        try await transport.sendJSON(.object(["jsonrpc": .string("2.0"), "id": .int(9), "method": .string("initialize")]))
        let reply = try await nextJSON(&it)
        guard case let .object(fields)? = reply else { Issue.record("no reply"); return }
        #expect(fields["result"] == .object(["ok": .bool(true)]))
        serverTask.cancel()
    }
}
