import AnglesiteCore
import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
@testable import AnglesiteP2P

/// How a device asks its Mac for a session (#1432).
@Suite("PairedMacConnector", .timeLimit(.minutes(1)))
struct PairedMacConnectorTests {
    /// The mailbox: a request waits until `take` is called, or right away if `takesAtOnce`.
    private actor Mailbox: RemoteSessionRequestPosting {
        let takesAtOnce: Bool
        private(set) var posted: [RemoteSessionRequest] = []
        private(set) var withdrawn: [String] = []

        init(takesAtOnce: Bool) { self.takesAtOnce = takesAtOnce }

        func post(_ request: RemoteSessionRequest) { posted.append(request) }
        func isWaiting(sessionID: String) -> Bool { !takesAtOnce }
        func withdraw(sessionID: String) { withdrawn.append(sessionID) }
    }

    /// A signaling channel that nothing comes in on.
    private actor SilentSignaling: SignalingChannel {
        private nonisolated let pair = AsyncStream<SignalingEnvelope>.makeStream()
        func send(_ envelope: SignalingEnvelope) {}
        nonisolated func envelopes() -> AsyncStream<SignalingEnvelope> { pair.stream }
        func close() { pair.continuation.finish() }
    }

    private static let phone = RemoteDeviceIdentity(key: DevicePairingKeyPair(), displayName: "iPhone")
    private static let macKey = DevicePairingKeyPair()
    private static let mac = PairedDevice(
        deviceID: "mac-1", displayName: "My Mac", pinnedPublicKey: macKey.publicKeyData, pairedAt: Date())

    /// A handshake that only its cancellation ends.
    @Sendable private static func neverConnects(_: any SignalingChannel) async throws -> any P2PConnection {
        try await Task.sleep(for: .seconds(60)) // sleep-is-subject: a handshake that never finishes
        throw P2PConnectionError.closed
    }

    private func makeConnector(
        _ mailbox: Mailbox, mac: PairedDevice? = Self.mac, startTimeout: Duration = .seconds(30),
        openPeer: @escaping @Sendable (any SignalingChannel) async throws -> any P2PConnection
    ) -> PairedMacConnector {
        PairedMacConnector(
            pairedMac: { mac }, identity: { Self.phone }, announce: { _, _ in }, requests: mailbox,
            openSignaling: { _ in SilentSignaling() }, openPeer: openPeer,
            answerTimeout: .milliseconds(50), startTimeout: startTimeout, pollInterval: .milliseconds(5))
    }

    @Test("asks with a request that the Mac can check, and connects")
    func connects() async throws {
        let mailbox = Mailbox(takesAtOnce: true)
        let pair = InProcessP2PPair.make()
        _ = try await makeConnector(mailbox) { _ in pair.a }.connect(siteID: "site-1") {}
        let request = try #require(await mailbox.posted.first)
        #expect(request.siteID == "site-1")
        #expect(request.macPublicKey == Self.macKey.publicKeyData)
        #expect(request.deviceID == Self.phone.deviceID)
        #expect(request.isSigned(by: Self.phone.key.publicKeyData))
    }

    @Test("says when the Mac answered, before the handshake is done")
    func reportsAnswer() async throws {
        let mailbox = Mailbox(takesAtOnce: true)
        let pair = InProcessP2PPair.make()
        let (answered, continuation) = AsyncStream<Void>.makeStream()
        _ = try await makeConnector(mailbox) { _ in
            for await _ in answered { break }
            return pair.a
        }.connect(siteID: "site-1") { continuation.yield() }
    }

    @Test("without a paired Mac, nothing goes out")
    func notPaired() async {
        let mailbox = Mailbox(takesAtOnce: true)
        await #expect(throws: MacConnectionError.notPaired) {
            _ = try await makeConnector(mailbox, mac: nil, openPeer: Self.neverConnects).connect(siteID: "site-1") {}
        }
        #expect(await mailbox.posted.isEmpty)
    }

    @Test("a Mac that doesn't take the request gives an error, and the request is withdrawn")
    func noAnswer() async throws {
        let mailbox = Mailbox(takesAtOnce: false)
        await #expect(throws: MacConnectionError.noAnswer) {
            _ = try await makeConnector(mailbox, openPeer: Self.neverConnects).connect(siteID: "site-1") {}
        }
        try await waitUntil("the request is withdrawn") { await mailbox.withdrawn.count == 1 }
    }

    @Test("a Mac that took the request but never connects gives an error")
    func unreachable() async {
        await #expect(throws: MacConnectionError.unreachable) {
            _ = try await makeConnector(
                Mailbox(takesAtOnce: true), startTimeout: .milliseconds(20), openPeer: Self.neverConnects
            ).connect(siteID: "site-1") {}
        }
    }

    @Test("a Mac that says goodbye first gives an error at once")
    func refused() async {
        await #expect(throws: MacConnectionError.refused) {
            _ = try await makeConnector(Mailbox(takesAtOnce: true)) { _ in throw P2PConnectionError.closed }
                .connect(siteID: "site-1") {}
        }
    }
}
