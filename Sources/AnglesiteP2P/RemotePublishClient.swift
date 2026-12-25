import AnglesiteCore
import Foundation

/// The device's end of a publish over the ``P2PChannelID/control`` channel (#1432): asks the Mac,
/// and turns its ``ControlMessage/deployEvent(id:update:)`` messages into one stream.
///
/// The `control` channel has one reader, the session's ``ControlHeartbeat``. So whoever runs that
/// heartbeat passes each message on to ``handle(_:)``, and calls ``connectionClosed()`` when it ends.
public actor RemotePublishClient: RemotePublishing {
    private let connection: any P2PConnection
    /// The publish that updates are expected for.
    private var current: (id: String, continuation: AsyncStream<RemotePublishUpdate>.Continuation)?

    /// - Parameter connection: The session's connection. This sends on its `control` channel only.
    public init(connection: any P2PConnection) {
        self.connection = connection
    }

    /// See `RemotePublishing`. A newer request ends the stream of an earlier one.
    public func publish(replacingEarlierVersion: Bool) async throws -> AsyncStream<RemotePublishUpdate> {
        let id = UUID().uuidString
        let (stream, continuation) = AsyncStream<RemotePublishUpdate>.makeStream()
        endCurrent()
        // Set before the request goes out, so that the first answer finds it.
        current = (id, continuation)
        do {
            try await send(.deployRequest(id: id, replacesEarlierVersion: replacingEarlierVersion))
        } catch {
            if current?.id == id { endCurrent() }
            throw error
        }
        return stream
    }

    /// See `RemotePublishing`.
    public func stopPublishing() async {
        guard let id = current?.id else { return }
        // A send that fails means the connection is gone, which ends the stream by itself.
        try? await send(.deployStop(id: id))
    }

    /// Takes one message from the `control` channel. Ignores the ones that aren't about the current
    /// publish.
    ///
    /// - Parameter message: The message, as ``ControlHeartbeat`` passes it on.
    public func handle(_ message: ControlMessage) {
        guard case .deployEvent(let id, let update) = message, let current, current.id == id else { return }
        current.continuation.yield(update)
        if case .finished = update { endCurrent() }
    }

    /// Ends the current stream without an outcome: the connection is gone, and the Mac goes on alone.
    public func connectionClosed() {
        endCurrent()
    }

    private func endCurrent() {
        current?.continuation.finish()
        current = nil
    }

    private func send(_ message: ControlMessage) async throws {
        try await connection.send(try JSONEncoder().encode(message), on: .control)
    }
}
