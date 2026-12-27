import AnglesiteCore
import AnglesiteP2P
import Foundation

/// Decides which session requests this Mac serves, and serves them one after the other (#1432).
///
/// A request counts only if it names this Mac, is recent, and is signed with the key that this Mac
/// pinned for a paired device. A new request ends the session before it: a device that lost its
/// connection asks again, and the Mac runs one site for devices at a time.
public actor RemoteSessionListener {
    /// How old a request may be. The device gives up after a minute, so an older one is left over from
    /// a time when this Mac was off. The rest allows for clocks that differ.
    static let freshness: TimeInterval = 300

    private let macPublicKey: Data
    private let pairedDevice: @Sendable (_ deviceID: String) throws -> PairedDevice?
    private let take: @Sendable (_ sessionID: String) async -> Void
    private let serve: @Sendable (RemoteSessionRequest, PairedDevice) async -> Void
    private let onLog: @Sendable (String) -> Void
    private let now: @Sendable () -> Date
    private let pairingWait: Duration
    private let pairingPollInterval: Duration
    private var session: Task<Void, Never>?

    /// Creates a listener.
    ///
    /// - Parameters:
    ///   - macPublicKey: This Mac's own pairing key, which a request must name.
    ///   - pairedDevice: Finds a paired device by its identifier.
    ///   - take: Removes a request, which tells the device that its Mac answered.
    ///   - serve: Runs one session until it ends or its task is canceled.
    ///   - onLog: Gets a line for the helper's own log.
    ///   - now: The time, for tests.
    ///   - pairingWait: How long to wait for the pairing of a device that isn't known yet. A phone
    ///     sends both right after it scanned the code, and iCloud keeps no order.
    ///   - pairingPollInterval: How often to look for it.
    public init(
        macPublicKey: Data,
        pairedDevice: @escaping @Sendable (_ deviceID: String) throws -> PairedDevice?,
        take: @escaping @Sendable (_ sessionID: String) async -> Void,
        serve: @escaping @Sendable (RemoteSessionRequest, PairedDevice) async -> Void,
        onLog: @escaping @Sendable (String) -> Void,
        now: @escaping @Sendable () -> Date = { Date() },
        pairingWait: Duration = .seconds(30),
        pairingPollInterval: Duration = .seconds(1)
    ) {
        self.macPublicKey = macPublicKey
        self.pairedDevice = pairedDevice
        self.take = take
        self.serve = serve
        self.onLog = onLog
        self.now = now
        self.pairingWait = pairingWait
        self.pairingPollInterval = pairingPollInterval
    }

    /// Takes requests until the stream ends, then waits for the last session.
    public func run(_ requests: AsyncStream<RemoteSessionRequest>) async {
        for await request in requests { await handle(request) }
        await session?.value
    }

    private func handle(_ request: RemoteSessionRequest) async {
        // Another Mac of the same owner takes it.
        guard request.macPublicKey == macPublicKey else { return }
        guard abs(now().timeIntervalSince(request.createdAt)) <= Self.freshness else {
            onLog("removing session request \(request.sessionID): it's from \(request.createdAt)")
            return await take(request.sessionID)
        }
        guard let device = await device(request.deviceID) else {
            return onLog("ignoring session request \(request.sessionID): device \(request.deviceID) isn't paired")
        }
        guard request.isSigned(by: device.pinnedPublicKey) else {
            return onLog("ignoring session request \(request.sessionID): \(device.displayName) didn't sign it")
        }
        await take(request.sessionID)
        session?.cancel()
        await session?.value
        onLog("\(device.displayName) opens site \(request.siteID)")
        session = Task { [serve] in await serve(request, device) }
    }

    private func device(_ deviceID: String) async -> PairedDevice? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: pairingWait)
        while true {
            do {
                if let device = try pairedDevice(deviceID) { return device }
            } catch {
                onLog("couldn't read the paired devices: \(error)")
            }
            guard clock.now < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: pairingPollInterval)
        }
    }
}
