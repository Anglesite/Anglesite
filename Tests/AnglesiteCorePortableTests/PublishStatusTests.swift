import Testing
import Foundation
@testable import AnglesiteCore

/// `PublishStatus` (#2212): what the site window's toolbar says visitors see.
@Suite("PublishStatus")
struct PublishStatusTests {
    private static let t0 = Date(timeIntervalSince1970: 1_000_000)
    private static let published = SiteSettings.LastPublished(url: URL(string: "https://example.com")!, date: t0)

    private func status(
        _ state: InvisiblePublishQueue.State, publishing: Bool = false,
        last: SiteSettings.LastPublished? = published, changedAt: Date = t0.addingTimeInterval(60)
    ) -> PublishStatus {
        PublishStatus(queueState: state, isPublishing: publishing, lastPublished: last, queueStateChangedAt: changedAt)
    }

    @Test("each queue state maps to the issue's states")
    func mapsQueueStates() {
        #expect(status(.idle) == .live)
        #expect(status(.idle, last: nil) == .notPublishedYet)
        #expect(status(.debouncing) == .changesWaiting)
        #expect(status(.queuedOffline) == .waitingForConnection)
        #expect(status(.publishing) == .publishing)
        #expect(status(.blocked(failureCount: 2)) == .blocked(failureCount: 2))
        #expect(status(.failed(reason: "boom")) == .failed(reason: "boom"))
        #expect(status(.deferred(reason: "the site runtime is not ready")) == .waitingToPublish(reason: "the site runtime is not ready"))
    }

    @Test("a Publish Site run shows as publishing whatever the background queue says")
    func foregroundPublishWins() {
        #expect(status(.idle, publishing: true) == .publishing)
        #expect(status(.failed(reason: "x"), publishing: true) == .publishing)
    }

    @Test("a publish that finished after a background failure, block or wait shows the site as live")
    func laterPublishSupersedesStaleProblem() {
        let later = SiteSettings.LastPublished(url: Self.published.url, date: Self.t0.addingTimeInterval(120))
        #expect(status(.failed(reason: "x"), last: later) == .live)
        #expect(status(.blocked(failureCount: 1), last: later) == .live)
        #expect(status(.deferred(reason: "x"), last: later) == .live)
        // Pending edits are still pending, however recent the last publish.
        #expect(status(.debouncing, last: later) == .changesWaiting)
        #expect(status(.queuedOffline, last: later) == .waitingForConnection)
    }

    @Test("only a block opens the blocked-publish sheet; every status has a symbol for no-color mode")
    func presentation() {
        let all: [PublishStatus] = [.live, .notPublishedYet, .changesWaiting, .waitingToPublish(reason: "r"),
                                    .publishing, .waitingForConnection, .blocked(failureCount: 1), .failed(reason: "r")]
        #expect(all.filter(\.opensBlockedSheet) == [.blocked(failureCount: 1)])
        #expect(Set(all.map(\.symbolName)).count == all.count)
        #expect(PublishStatus.live.tone == .good)
        #expect(PublishStatus.failed(reason: "r").tone == .problem)
        #expect(PublishStatus.blocked(failureCount: 1).tone == .attention)
    }

    @Test("a successful publish is recorded in the site's settings, beside what's already there")
    func recordsLastPublished() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("publish-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: config) }
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let store = SiteConfigStore(configDirectory: config)
        try await store.save(SiteSettings(displayName: "Bakery"))

        let recorded = await PublishStatus.recordPublished(
            url: URL(string: "https://bakery.example")!, at: Self.t0, configDirectory: config)

        let settings = try await store.load()
        #expect(settings.lastPublished == recorded)
        #expect(settings.lastPublished?.url.absoluteString == "https://bakery.example")
        #expect(settings.lastPublished?.date == Self.t0)
        #expect(settings.displayName == "Bakery")
    }
}
