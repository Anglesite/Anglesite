import AnglesiteCore
import AnglesiteP2P
import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
@testable import AnglesiteRemote

/// Which session requests this Mac serves (#1432).
@Suite("RemoteSessionListener", .timeLimit(.minutes(1)))
struct RemoteSessionListenerTests {
    private static let mac = DevicePairingKeyPair()
    private static let phone = DevicePairingKeyPair()

    private struct Events {
        var taken: [String] = []
        var served: [String] = []
        var ended: [String] = []
    }

    private final class Recorder: Sendable {
        let events = Mutex(Events())
    }

    @Sendable private static func paired(_ deviceID: String) -> PairedDevice? {
        guard deviceID == "phone-1" else { return nil }
        return PairedDevice(
            deviceID: deviceID, displayName: "iPhone", pinnedPublicKey: phone.publicKeyData, pairedAt: Date())
    }

    private func request(
        site: String, mac: DevicePairingKeyPair = Self.mac, signer: DevicePairingKeyPair = Self.phone,
        device: String = "phone-1", at date: Date = Date()
    ) throws -> RemoteSessionRequest {
        try .signed(siteID: site, deviceID: device, macPublicKey: mac.publicKeyData, with: signer, now: date)
    }

    /// Runs `requests` through a listener. A session of site "stays" lasts until it is canceled.
    private func run(
        _ requests: [RemoteSessionRequest],
        pairedDevice: @escaping @Sendable (String) -> PairedDevice? = Self.paired(_:)
    ) async -> Events {
        let recorder = Recorder()
        let listener = RemoteSessionListener(
            macPublicKey: Self.mac.publicKeyData, pairedDevice: pairedDevice,
            take: { id in recorder.events.withLock { $0.taken.append(id) } },
            serve: { request, _ in
                recorder.events.withLock { $0.served.append(request.siteID) }
                if request.siteID == "stays" {
                    try? await Task.sleep(for: .seconds(60)) // sleep-is-subject: a session that only its cancellation ends
                }
                recorder.events.withLock { $0.ended.append(request.siteID) }
            },
            onLog: { _ in }, pairingWait: .milliseconds(50), pairingPollInterval: .milliseconds(5))
        await listener.run(AsyncStream { continuation in
            for request in requests { continuation.yield(request) }
            continuation.finish()
        })
        return recorder.events.withLock { $0 }
    }

    @Test("serves a paired device's request, and takes it first")
    func serves() async throws {
        let wanted = try request(site: "site-1")
        let events = await run([wanted])
        #expect(events.taken == [wanted.sessionID])
        #expect(events.served == ["site-1"])
    }

    @Test("a new request ends the session before it")
    func replaces() async throws {
        let events = await run([try request(site: "stays"), try request(site: "site-2")])
        #expect(events.ended == ["stays", "site-2"])
    }

    @Test("a request for another Mac stays where it is")
    func otherMac() async throws {
        let events = await run([try request(site: "site-1", mac: DevicePairingKeyPair())])
        #expect(events.taken.isEmpty)
        #expect(events.served.isEmpty)
    }

    @Test("a stranger's request starts nothing")
    func strangers() async throws {
        let events = await run([
            try request(site: "forged", signer: DevicePairingKeyPair()),
            try request(site: "unknown", device: "phone-2"),
        ])
        #expect(events.served.isEmpty)
    }

    @Test("an old request is only cleared away")
    func old() async throws {
        let left = try request(site: "site-1", at: Date(timeIntervalSinceNow: -3600))
        let events = await run([left])
        #expect(events.taken == [left.sessionID])
        #expect(events.served.isEmpty)
    }

    @Test("a request that is faster than the pairing waits for it")
    func pairingArrivesLate() async throws {
        final class Looks: Sendable { let count = Mutex(0) }
        let looks = Looks()
        let events = await run([try request(site: "site-1")]) { deviceID in
            let look = looks.count.withLock { count in
                count += 1
                return count
            }
            return look > 2 ? Self.paired(deviceID) : nil
        }
        #expect(events.served == ["site-1"])
    }
}
