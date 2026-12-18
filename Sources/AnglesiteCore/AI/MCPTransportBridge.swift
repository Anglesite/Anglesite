import Foundation
import Logging
import MCP

/// Carries an app ``MCPTransport`` (JSON-RPC as ``JSONValue``) as a Swift MCP SDK
/// `Transport` (JSON-RPC as `Data`), so ``MCPClient`` can drive it with `MCP.Client`.
///
/// Two transports use it: ``HTTPTransport`` (kept because `LoopbackMCPBridge` relays raw
/// messages through it, and because it is what recognizes a pre-2026-07-28 sidecar — see
/// ``HTTPTransport/HTTPError/staleSidecarProtocol(detail:)``) and the `JSONValue` fakes in the
/// tests. The stdio and WebRTC transports conform to the SDK protocol directly.
actor MCPTransportBridge: MCP.Transport {
    private enum State { case idle, connected, closed }

    nonisolated let logger = Logger(label: "io.dwk.anglesite.mcp.bridge")

    private let base: any MCPTransport
    private var state: State = .idle
    private var forwarder: Task<Void, Never>?
    private let stream: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    init(_ base: any MCPTransport) {
        self.base = base
        (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    func connect() async throws {
        switch state {
        case .connected: throw MCP.MCPError.alreadyConnected
        case .closed: throw MCP.MCPError.connectionClosed
        case .idle: break
        }
        try await base.open()
        state = .connected
        // Forward before the first send: HTTPTransport yields a response while `send` is still
        // running, and the stream buffers it until the client reads.
        let inbound = base.inbound()
        let continuation = self.continuation
        forwarder = Task {
            let encoder = JSONEncoder()
            for await message in inbound {
                guard let data = try? encoder.encode(message) else { continue }
                continuation.yield(data)
            }
            continuation.finish()
        }
    }

    func disconnect() async {
        guard state != .closed else { return }
        state = .closed
        forwarder?.cancel()
        forwarder = nil
        await base.close()
        continuation.finish()
    }

    func send(_ data: Data, options: TransportSendOptions) async throws {
        switch state {
        case .idle: throw MCP.MCPError.notConnected
        case .closed: throw MCP.MCPError.connectionClosed
        case .connected: break
        }
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        guard let message = JSONValue.from(object) else {
            throw MCP.MCPError.parseError("message is not plain JSON")
        }
        try await base.send(message)
    }

    func receive() async -> AsyncThrowingStream<Data, Error> { stream }
}
