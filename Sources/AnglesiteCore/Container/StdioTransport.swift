import Foundation
import Logging
import MCP

/// The SDK `Transport` over a supervised subprocess's stdio. `connect()` launches the child
/// through ``ProcessSupervisor`` (never the SDK's own `StdioTransport`, so process spawning
/// stays in one place); `send` writes one newline-framed JSON-RPC message to the child's stdin;
/// `receive()` yields each stdout line (filtered to this transport's `source`) that parses as
/// JSON. The child's output also reaches ``LogCenter`` under `source`, so the Debug pane shows
/// the protocol traffic.
///
/// The transport outlives a crash: on a supervised respawn the supervisor points stdin at the
/// fresh process, the stream keeps running, and `onReconnect` fires so ``MCPClient`` can fail
/// the requests the dead process can never answer and re-probe the new one.
public actor StdioTransport: MCP.Transport {
    /// A stdin write failed, most likely because the child is between a crash and its respawn.
    /// Deliberately not the SDK's `MCPError.connectionClosed`: that would end the whole client
    /// connection, and the next respawn is expected to bring stdin back.
    public struct WriteError: Error, Sendable {
        /// What the supervisor's write threw.
        public let underlying: String
    }

    private enum State { case idle, connected, closed }

    public nonisolated let logger: Logger

    private let supervisor: ProcessSupervisor
    private let logCenter: LogCenter
    private let source: String
    private let executable: URL
    private let arguments: [String]
    private let environment: [String: String]
    private let currentDirectoryURL: URL?
    private let restartPolicy: ProcessSupervisor.RestartPolicy
    private let onReconnect: @Sendable () async -> Void

    private var state: State = .idle
    private var handle: ProcessSupervisor.Handle?
    private var subscription: LogCenter.Subscription?
    private var forwardTask: Task<Void, Never>?

    private let stream: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    /// Creates a transport that will spawn `executable` under `supervisor` when connected.
    /// `source` is the ``LogCenter`` tag the child's output is filed under; it doubles as the
    /// filter key `receive()` uses to pick this process's stdout lines out of the shared log
    /// stream, so it must be unique per transport. `onReconnect` fires after every supervised
    /// respawn (never for the initial launch).
    public init(
        supervisor: ProcessSupervisor,
        logCenter: LogCenter,
        source: String,
        executable: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectoryURL: URL?,
        restartPolicy: ProcessSupervisor.RestartPolicy,
        onReconnect: @escaping @Sendable () async -> Void
    ) {
        self.supervisor = supervisor
        self.logCenter = logCenter
        self.source = source
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectoryURL = currentDirectoryURL
        self.restartPolicy = restartPolicy
        self.onReconnect = onReconnect
        self.logger = Logger(label: "io.dwk.anglesite.mcp.stdio.\(source)")
        (self.stream, self.continuation) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .unbounded)
    }

    /// Launches the supervised child with a stdin pipe attached and starts forwarding its stdout
    /// into the stream. The log subscription is opened before the launch so no early output can
    /// slip past the forwarder.
    public func connect() async throws {
        switch state {
        case .connected: throw MCP.MCPError.alreadyConnected
        case .closed: throw MCP.MCPError.connectionClosed
        case .idle: break
        }
        let sub = await logCenter.subscribe()
        self.subscription = sub
        let h: ProcessSupervisor.Handle
        do {
            h = try await supervisor.launch(
                source: source,
                executable: executable,
                arguments: arguments,
                environment: environment,
                currentDirectoryURL: currentDirectoryURL,
                restartPolicy: restartPolicy,
                attachStdin: true,
                onRespawn: { [onReconnect] in await onReconnect() },
                logCenter: logCenter
            )
        } catch {
            sub.cancel()
            subscription = nil
            throw error
        }
        self.handle = h
        self.state = .connected
        // Forward stdout lines that parse as JSON. Other stdout output (a server's own logging)
        // stays in LogCenter only. Captures no `self`, so the task doesn't keep the transport
        // alive.
        forwardTask = Task { [source, continuation] in
            for await line in sub.stream {
                guard line.source == source, line.stream == .stdout else { continue }
                let data = Data(line.text.utf8)
                guard (try? JSONSerialization.jsonObject(with: data)) != nil else { continue }
                continuation.yield(data)
            }
        }
    }

    /// Writes `data` to the child's stdin as one newline-terminated line.
    public func send(_ data: Data, options: TransportSendOptions) async throws {
        switch state {
        case .idle: throw MCP.MCPError.notConnected
        case .closed: throw MCP.MCPError.connectionClosed
        case .connected: break
        }
        guard let handle else { throw MCP.MCPError.notConnected }
        var line = data
        line.append(0x0A)  // '\n': one JSON-RPC message per line.
        do {
            try await supervisor.writeStdin(handle, line)
        } catch {
            throw WriteError(underlying: String(describing: error))
        }
    }

    /// The single stream of stdout messages. Created in `init`, so it exists before `connect()`.
    public func receive() async -> AsyncThrowingStream<Data, Error> { stream }

    /// Stops forwarding, terminates the child (SIGTERM with a 2 s SIGKILL escalation), waits for
    /// its exit, and finishes the stream, in that order, so no consumer sees the stream end
    /// while the process could still write. Safe to call more than once.
    public func disconnect() async {
        guard state != .closed else { return }
        state = .closed
        forwardTask?.cancel()
        forwardTask = nil
        subscription?.cancel()
        subscription = nil
        if let h = handle {
            await supervisor.terminate(h, timeout: ProcessSupervisor.fastTerminationGrace)
            _ = await supervisor.waitForExit(h)
        }
        handle = nil
        continuation.finish()
    }
}
