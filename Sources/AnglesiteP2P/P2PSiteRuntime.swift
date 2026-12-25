import AnglesiteCore
import Foundation
import OSLog

/// Runs an "Edit Site" session on an iPhone or iPad through the paired Mac (#1208 P4, #1432): the
/// site runs on the Mac, and this shows its preview and publishes it over one connection.
public actor P2PSiteRuntime: RemotePublishingSiteRuntime, RemotePreviewingSiteRuntime {
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "P2PSiteRuntime")

    /// Never connected: nothing on the device edits the page yet (#571).
    public let mcpClient = MCPClient(supervisor: ProcessSupervisor())
    /// See `RemotePublishingSiteRuntime`.
    public private(set) var remotePublisher: (any RemotePublishing)?
    /// See `RemotePreviewingSiteRuntime`.
    public private(set) var remotePreview: (any RemotePreviewLoading)?

    private let connector: any MacConnecting
    private let heartbeatInterval: Duration
    private let stateMachine = SiteRuntimeStateMachine()
    private var connection: (any P2PConnection)?
    private var attempt: Task<Void, Never>?

    /// - Parameters:
    ///   - connector: Opens the connection to the Mac.
    ///   - heartbeatInterval: How often to check that the Mac is still there. Three misses in a row
    ///     end the session.
    public init(connector: any MacConnecting, heartbeatInterval: Duration = .seconds(10)) {
        self.connector = connector
        self.heartbeatInterval = heartbeatInterval
    }

    /// Connects to the Mac, and settles when the preview can load or when it's clear that it can't.
    public func start(siteID: String, siteDirectory: URL) async {
        let generation = stateMachine.beginAttempt()
        // So that a second failure for the same reason is still a change that observers see.
        stateMachine.settle(gen: generation, to: .idle)
        await endSession()
        guard stateMachine.isCurrent(generation) else { return }
        let attempt = Task { await self.run(siteID: siteID, generation: generation) }
        self.attempt = attempt
        await attempt.value
    }

    /// Ends the session. The Mac's helper stops the site when the connection closes.
    public func stop() async {
        let generation = stateMachine.beginAttempt()
        await endSession()
        stateMachine.settle(gen: generation, to: .idle)
    }

    /// See `SiteRuntime`.
    public nonisolated func observe() -> AsyncStream<SiteRuntimeState> {
        stateMachine.observe()
    }

    private func run(siteID: String, generation: Int) async {
        let stateMachine = stateMachine
        let connection: any P2PConnection
        do {
            connection = try await connector.connect(siteID: siteID) {
                stateMachine.settle(gen: generation, to: .starting(siteID: siteID))
            }
        } catch {
            guard !(error is CancellationError) else { return }
            Self.logger.error("no connection to the Mac: \(String(describing: error), privacy: .public)")
            stateMachine.settle(gen: generation, to: .failed(siteID: siteID, message: Self.message(for: error)))
            return
        }
        guard stateMachine.isCurrent(generation), let previewURL = Self.previewURL(siteID: siteID) else {
            await connection.close()
            return
        }
        let publisher = RemotePublishClient(connection: connection)
        self.connection = connection
        remotePublisher = publisher
        remotePreview = BridgedPreview(client: FetchBridgeClient(connection: connection))
        let heartbeat = ControlHeartbeat(
            connection: connection, interval: heartbeatInterval, missLimit: 3,
            onMiss: { _ in Task { await connection.close() } },
            onMessage: { await publisher.handle($0) })
        Task {
            await heartbeat.run()
            await publisher.connectionClosed()
            await self.connectionEnded(siteID: siteID, generation: generation)
        }
        stateMachine.settle(gen: generation, to: .ready(siteID: siteID, url: previewURL))
    }

    /// The connection closed by itself: the network changed, the Mac went to sleep, or this app was in
    /// the background for too long.
    private func connectionEnded(siteID: String, generation: Int) async {
        guard stateMachine.isCurrent(generation) else { return }
        await endSession()
        stateMachine.settle(gen: generation, to: .failed(
            siteID: siteID,
            message: String(localized: "The connection to your Mac was lost. A publish that already began goes on there.")))
    }

    private func endSession() async {
        attempt?.cancel()
        attempt = nil
        let ending = connection
        connection = nil
        remotePublisher = nil
        remotePreview = nil
        await ending?.close()
    }

    /// The preview's address. Its scheme is served by the app itself, from ``remotePreview``.
    private static func previewURL(siteID: String) -> URL? {
        URL(string: "\(remotePreviewScheme)://\(siteID.lowercased())/")
    }

    private static func message(for error: any Error) -> String {
        switch error as? MacConnectionError {
        case .notPaired:
            String(localized: "This device isn't paired with a Mac.")
        case .noAnswer:
            String(localized: "Your Mac didn't answer. Check that it's on, awake and online, that it uses the same Apple Account, and that Anglesite's settings there let your devices connect.")
        case .refused:
            String(localized: "Your Mac couldn't start this site. Open the site in Anglesite on your Mac to see why, then try again.")
        case .unreachable:
            String(localized: "Your Mac answered, but this network blocks a direct connection to it. Try again on the same Wi-Fi network as your Mac.")
        case nil:
            String(localized: "This device couldn't ask your Mac to connect. Check that you're online and signed in to iCloud, then try again.")
        }
    }
}

/// Loads the preview's pages and files from the Mac, over the ``P2PChannelID/http`` channel.
private struct BridgedPreview: RemotePreviewLoading {
    let client: FetchBridgeClient

    func load(method: String, path: String, headers: [String: String], body: Data?) async throws -> RemotePreviewResponse {
        let (head, body) = try await client.perform(
            BridgeRequestHead(method: method, path: path, headers: headers), body: body)
        return RemotePreviewResponse(status: head.status, headers: head.headers, body: body)
    }
}
