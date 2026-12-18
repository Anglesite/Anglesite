import Foundation
import Logging
import MCP
import os

/// Client-side MCP transport (the Swift MCP SDK's `Transport`): one JSON-RPC message per
/// data-channel frame on the ``P2PChannelID/mcp`` channel of a shared ``P2PConnection``.
///
/// The connection is created once per session and shared across all four logical channels (spec
/// §Architecture 1), so this transport never owns it: ``disconnect()`` finishes only this
/// transport's own stream and pump task, never the underlying connection.
public actor WebRTCTransport: MCP.Transport {
    private static let osLogger = os.Logger(subsystem: "io.dwk.anglesite", category: "WebRTCTransport")

    private enum State { case idle, connected, closed }

    public nonisolated let logger = Logging.Logger(label: "io.dwk.anglesite.mcp.webrtc")

    private let connection: any P2PConnection
    private let stream: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var pumpTask: Task<Void, Never>?
    private var state: State = .idle

    /// Wraps an already-connected ``P2PConnection``. The pump that forwards inbound `mcp` frames
    /// starts immediately, so nothing that arrives before the client starts reading is missed.
    public init(connection: any P2PConnection) {
        self.connection = connection
        (self.stream, self.continuation) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .unbounded)
        let inboundFrames = connection.inbound(.mcp)
        let continuation = self.continuation
        self.pumpTask = Task {
            for await frame in inboundFrames {
                guard (try? JSONSerialization.jsonObject(with: frame)) != nil else {
                    Self.osLogger.error("dropping undecodable inbound mcp frame (\(frame.count, privacy: .public) bytes)")
                    continue
                }
                continuation.yield(frame)
            }
            continuation.finish()
        }
    }

    /// Marks the transport connected. The ``P2PConnection`` already exists by the time this
    /// transport is constructed, so there is nothing to open.
    public func connect() async throws {
        switch state {
        case .connected: throw MCP.MCPError.alreadyConnected
        case .closed: throw MCP.MCPError.connectionClosed
        case .idle: state = .connected
        }
    }

    /// Sends `data` as one frame on the `mcp` channel.
    public func send(_ data: Data, options: TransportSendOptions) async throws {
        switch state {
        case .idle: throw MCP.MCPError.notConnected
        case .closed: throw MCP.MCPError.connectionClosed
        case .connected: try await connection.send(data, on: .mcp)
        }
    }

    /// The single stream of inbound JSON-RPC messages, fed by the pump task started in `init`.
    public func receive() async -> AsyncThrowingStream<Data, Error> { stream }

    /// Finishes this transport's own stream and cancels its pump task. Deliberately does
    /// **not** close `connection`: three other channels (`http`, `hmr`, `control`) share it.
    public func disconnect() async {
        state = .closed
        pumpTask?.cancel()
        pumpTask = nil
        continuation.finish()
    }
}
