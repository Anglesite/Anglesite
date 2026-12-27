import AnglesiteCore
import AnglesiteP2P
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteRemote

/// The Mac helper's end of a publish from an iPhone or iPad (#1432).
@Suite("RemotePublishResponder", .timeLimit(.minutes(1)))
struct RemotePublishResponderTests {
    private actor Device {
        private(set) var messages: [ControlMessage] = []
        private var isGone = false

        func receive(_ message: ControlMessage) throws {
            guard !isGone else { throw P2PConnectionError.closed }
            messages.append(message)
        }
        func leave() { isGone = true }

        var outcomes: [RemotePublishOutcome] {
            messages.compactMap {
                guard case .deployEvent(_, .finished(let outcome)) = $0 else { return nil }
                return outcome
            }
        }
    }

    private static let published = RemotePublishOutcome.published(address: URL(string: "https://example.com")!)

    private func makeMailbox() -> RemotePublishMailbox {
        RemotePublishMailbox(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("publish-responder-\(UUID().uuidString)", isDirectory: true))
    }

    /// The app: takes requests once it is opened, and holds each until its task is canceled if told to.
    private func makeApp(_ mailbox: RemotePublishMailbox, waitsForStop: Bool = false) -> RemotePublishInbox {
        RemotePublishInbox(
            mailbox: mailbox, watcher: UnavailableFileWatcher(), logCenter: LogCenter(),
            stopPollInterval: .milliseconds(5)
        ) { request, onUpdate in
            onUpdate(.log(text: request.siteID, isError: false))
            guard waitsForStop else { return Self.published }
            try? await Task.sleep(for: .seconds(60)) // sleep-is-subject: a publish that only its cancellation ends
            return .stopped
        }
    }

    private func makeResponder(
        _ mailbox: RemotePublishMailbox?, app: RemotePublishInbox?, device: Device
    ) -> RemotePublishResponder {
        RemotePublishResponder(
            siteID: "site-1", mailbox: mailbox, openApp: { await app?.start() },
            send: { try await device.receive($0) }, onLog: { _ in })
    }

    @Test("opens the app, sends what it writes, and cleans up")
    func relays() async throws {
        let mailbox = makeMailbox()
        defer { try? FileManager.default.removeItem(at: mailbox.directory) }
        let device = Device()
        let responder = makeResponder(mailbox, app: makeApp(mailbox), device: device)

        await responder.handle(.deployRequest(id: "a", replacesEarlierVersion: false))
        try await waitUntil("the outcome arrived") { await device.outcomes == [Self.published] }
        #expect(await device.messages.first == .deployEvent(id: "a", update: .log(text: "site-1", isError: false)))
        try await waitUntil("the request was removed") {
            (try? FileManager.default.contentsOfDirectory(atPath: mailbox.directory.path)) == []
        }
    }

    @Test("one publish at a time, and Stop ends it")
    func oneAtATime() async throws {
        let mailbox = makeMailbox()
        defer { try? FileManager.default.removeItem(at: mailbox.directory) }
        let device = Device()
        let responder = makeResponder(mailbox, app: makeApp(mailbox, waitsForStop: true), device: device)

        await responder.handle(.deployRequest(id: "a", replacesEarlierVersion: false))
        await responder.handle(.deployRequest(id: "a", replacesEarlierVersion: false))
        await responder.handle(.deployRequest(id: "b", replacesEarlierVersion: false))
        #expect(await device.outcomes == [
            .notPublished(reason: RemotePublishResponder.alreadyPublishingReason, findings: [])
        ])

        await responder.handle(.deployStop(id: "b"))
        await responder.handle(.deployStop(id: "a"))
        try await waitUntil("the publish stopped") { await device.outcomes.last == .stopped }
        #expect(await device.outcomes.count == 2)
    }

    @Test("says so when this Mac has no folder to share with the app")
    func unavailable() async throws {
        let device = Device()
        await makeResponder(nil, app: nil, device: device)
            .handle(.deployRequest(id: "a", replacesEarlierVersion: false))
        #expect(await device.outcomes == [
            .notPublished(reason: RemotePublishResponder.unavailableReason, findings: [])
        ])
    }

    @Test("a device that is gone doesn't stop the publish")
    func deviceGone() async throws {
        let mailbox = makeMailbox()
        defer { try? FileManager.default.removeItem(at: mailbox.directory) }
        let device = Device()
        await device.leave()
        let responder = makeResponder(mailbox, app: makeApp(mailbox, waitsForStop: true), device: device)
        await responder.handle(.deployRequest(id: "a", replacesEarlierVersion: false))
        try await waitUntil("the app took the request") {
            let requests = try? FileManager.default.contentsOfDirectory(atPath: mailbox.directory.path)
            guard let id = requests?.first else { return false }
            return !mailbox.stopRequested(id) && mailbox.waitingRequests().isEmpty
        }
    }
}
