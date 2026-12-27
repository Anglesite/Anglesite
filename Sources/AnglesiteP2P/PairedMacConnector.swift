import AnglesiteCore
import CryptoKit
import Foundation
import Synchronization

/// Opens a connection to the Mac that a site is edited through. ``PairedMacConnector`` in production.
public protocol MacConnecting: Sendable {
    /// Connects, and returns when all channels are open.
    ///
    /// - Parameters:
    ///   - siteID: The site's stable package UUID.
    ///   - onAnswer: Called once the Mac took the request, and before it has started the site.
    /// - Throws: ``MacConnectionError``, `CancellationError`, or the error of a failed request.
    func connect(siteID: String, onAnswer: @escaping @Sendable () async -> Void) async throws -> any P2PConnection
}

/// Why no connection to the Mac came about.
public enum MacConnectionError: Error, Equatable {
    /// No Mac is paired with this device.
    case notPaired
    /// No Mac took the request: it's off, asleep or offline, or it doesn't let devices connect.
    case noAnswer
    /// The Mac took the request, then said that it can't start the site.
    case refused
    /// The Mac took the request, but the two didn't find a way to each other in time.
    case unreachable
}

/// This device's own identity towards the Macs that it is paired with (#1432).
public struct RemoteDeviceIdentity: Sendable {
    /// The key that this device signs with. The Mac pinned its public half.
    public let key: DevicePairingKeyPair
    /// How a Mac shows this device in its list.
    public let displayName: String

    /// Creates an identity from a key.
    public init(key: DevicePairingKeyPair, displayName: String) {
        self.key = key
        self.displayName = displayName
    }

    /// The device's identifier. It comes from the public key, so it needs no storage of its own and
    /// can't go out of step with the key.
    public var deviceID: String {
        SHA256.hash(data: key.publicKeyData).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads this device's key from `secrets`, and makes one the first time.
    ///
    /// - Throws: An error if the key can't be read or stored. A key that isn't stored would have to be
    ///   paired again after each start.
    public static func load(from secrets: any SecretStore, displayName: String) throws -> RemoteDeviceIdentity {
        if let key = try secrets.readDevicePairingKeyPair() {
            return RemoteDeviceIdentity(key: key, displayName: displayName)
        }
        let key = DevicePairingKeyPair()
        try secrets.writeDevicePairingKeyPair(key)
        return RemoteDeviceIdentity(key: key, displayName: displayName)
    }
}

/// A signaling channel that notes whether the far end answered the offer.
private final class AnswerNotingChannel: SignalingChannel {
    private let inner: any SignalingChannel
    private let answer = Mutex(false)

    init(wrapping inner: any SignalingChannel) { self.inner = inner }

    var sawAnswer: Bool { answer.withLock { $0 } }

    func send(_ envelope: SignalingEnvelope) async throws { try await inner.send(envelope) }

    func envelopes() -> AsyncStream<SignalingEnvelope> {
        let (stream, continuation) = AsyncStream<SignalingEnvelope>.makeStream()
        let envelopes = inner.envelopes()
        let forwarding = Task {
            for await envelope in envelopes {
                if envelope.kind == .answer { answer.withLock { $0 = true } }
                continuation.yield(envelope)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in forwarding.cancel() }
        return stream
    }

    func close() async { await inner.close() }
}

/// Connects to the paired Mac (#1432): announces this device after a pairing, leaves a signed
/// ``RemoteSessionRequest``, and runs the handshake once the Mac takes it.
public struct PairedMacConnector: MacConnecting {
    private let pairedMac: @Sendable () throws -> PairedDevice?
    private let identity: @Sendable () throws -> RemoteDeviceIdentity
    private let announce: @Sendable (PairedDevice, RemoteDeviceIdentity) async throws -> Void
    private let requests: any RemoteSessionRequestPosting
    private let openSignaling: @Sendable (_ sessionID: String) -> any SignalingChannel
    private let openPeer: @Sendable (any SignalingChannel) async throws -> any P2PConnection
    private let answerTimeout: Duration
    private let startTimeout: Duration
    private let pollInterval: Duration

    /// Creates a connector.
    ///
    /// - Parameters:
    ///   - pairedMac: The Mac to connect to, or `nil` when none is paired.
    ///   - identity: This device's identity.
    ///   - announce: Tells the Mac this device's key, if it wasn't told since the pairing.
    ///   - requests: Where the request goes.
    ///   - openSignaling: The unsigned signaling channel of a session. The connector signs over it.
    ///   - openPeer: Runs the handshake as the end that offers.
    ///   - answerTimeout: How long the Mac may take to take the request.
    ///   - startTimeout: How long it may then take to start the site and connect.
    ///   - pollInterval: How often to look whether the Mac took the request.
    public init(
        pairedMac: @escaping @Sendable () throws -> PairedDevice?,
        identity: @escaping @Sendable () throws -> RemoteDeviceIdentity,
        announce: @escaping @Sendable (PairedDevice, RemoteDeviceIdentity) async throws -> Void,
        requests: any RemoteSessionRequestPosting,
        openSignaling: @escaping @Sendable (_ sessionID: String) -> any SignalingChannel,
        openPeer: @escaping @Sendable (any SignalingChannel) async throws -> any P2PConnection,
        answerTimeout: Duration = .seconds(60),
        startTimeout: Duration = .seconds(300),
        pollInterval: Duration = .seconds(2)
    ) {
        self.pairedMac = pairedMac
        self.identity = identity
        self.announce = announce
        self.requests = requests
        self.openSignaling = openSignaling
        self.openPeer = openPeer
        self.answerTimeout = answerTimeout
        self.startTimeout = startTimeout
        self.pollInterval = pollInterval
    }

    /// See ``MacConnecting``.
    public func connect(
        siteID: String, onAnswer: @escaping @Sendable () async -> Void
    ) async throws -> any P2PConnection {
        guard let mac = try pairedMac() else { throw MacConnectionError.notPaired }
        let identity = try identity()
        try await announce(mac, identity)
        let request = try RemoteSessionRequest.signed(
            siteID: siteID, deviceID: identity.deviceID, macPublicKey: mac.pinnedPublicKey, with: identity.key)
        try await requests.post(request)
        let signaling = AnswerNotingChannel(wrapping: SignedSignalingChannel(
            wrapping: openSignaling(request.sessionID), signingKey: identity.key, peerPublicKey: mac.pinnedPublicKey))
        do {
            return try await firstConnection(over: signaling, sessionID: request.sessionID, onAnswer: onAnswer)
        } catch {
            // In a task of its own, because this one may be canceled.
            Task { await requests.withdraw(sessionID: request.sessionID) }
            await signaling.close()
            throw error
        }
    }

    /// The handshake against the clock.
    private func firstConnection(
        over signaling: AnswerNotingChannel, sessionID: String, onAnswer: @escaping @Sendable () async -> Void
    ) async throws -> any P2PConnection {
        try await withThrowingTaskGroup(of: (any P2PConnection)?.self) { group in
            group.addTask {
                do {
                    return try await openPeer(signaling)
                } catch P2PConnectionError.closed {
                    // The Mac answers the handshake only once the site runs. So a goodbye before that
                    // is about the site, and one after it, or a lost route, is about the network.
                    throw signaling.sawAnswer ? MacConnectionError.unreachable : .refused
                }
            }
            group.addTask {
                try await waitForAnswer(sessionID: sessionID)
                await onAnswer()
                try await Task.sleep(for: startTimeout)
                throw MacConnectionError.unreachable
            }
            do {
                while let result = try await group.next() {
                    guard let connection = result else { continue }
                    group.cancelAll()
                    return connection
                }
                throw MacConnectionError.unreachable
            } catch {
                group.cancelAll()
                // A handshake that finished at the last moment leaves nobody who would close it.
                while let late = await group.nextResult() {
                    if case .success(let connection?) = late { await connection.close() }
                }
                throw error
            }
        }
    }

    private func waitForAnswer(sessionID: String) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: answerTimeout)
        while true {
            // A failed look is no answer: the network may be back at the next one.
            if (try? await requests.isWaiting(sessionID: sessionID)) == false { return }
            guard clock.now < deadline else { throw MacConnectionError.noAnswer }
            try await Task.sleep(for: pollInterval)
        }
    }
}
