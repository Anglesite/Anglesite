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
        last: SiteSettings.LastPublished? = published, publishedBefore: Bool = false,
        changedAt: Date = t0.addingTimeInterval(60), paused: Bool = false
    ) -> PublishStatus {
        PublishStatus(queueState: state, isPublishing: publishing, lastPublished: last,
                      hasPublishedBefore: publishedBefore, queueStateChangedAt: changedAt, isPaused: paused)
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
        #expect(status(.paused) == .paused)
    }

    @Test("paused reads as paused even after a Publish Site")
    func paused() {
        #expect(status(.paused, changedAt: Self.t0.addingTimeInterval(-60)) == .paused)
        #expect(status(.paused, publishing: true) == .publishing)
        #expect(PublishStatus.paused.symbolName == "pause.circle")
        #expect(PublishStatus.waitingToPublish(reason: "x").symbolName != PublishStatus.paused.symbolName)
        #expect(!PublishStatus.paused.isTransient)
        // The app announces "Publishing resumed" when the owner resumes, so the Live that
        // follows isn't announced again.
        #expect(!PublishStatus.shouldAnnounce(from: .paused, to: .live))
    }

    @Test("a failure while paused shows until a Publish Site supersedes it, then paused shows again")
    func failureWhilePaused() {
        // A publish that was running when the owner paused fails: the failure is current.
        #expect(status(.failed(reason: "boom"), paused: true) == .failed(reason: "boom"))
        #expect(status(.blocked(failureCount: 1), paused: true) == .blocked(failureCount: 1))
        // The owner then chooses Publish Site, and it succeeds: still paused, not Live.
        let later = Self.t0.addingTimeInterval(-60)
        #expect(status(.failed(reason: "boom"), changedAt: later, paused: true) == .paused)
        #expect(status(.blocked(failureCount: 1), changedAt: later, paused: true) == .paused)
        // Whatever else the queue holds while paused reads as paused.
        #expect(status(.idle, paused: true) == .paused)
        #expect(status(.deferred(reason: "x"), paused: true) == .paused)
        #expect(status(.paused, publishing: true, paused: true) == .publishing)
        #expect(status(.publishing, paused: true) == .publishing)
    }

    @Test("a site published before publishes were recorded reads Live, not \"Not published yet\"")
    func publishedBeforeRecordingIsLive() {
        #expect(status(.idle, last: nil, publishedBefore: true) == .live)
        #expect(status(.idle, last: nil, publishedBefore: false) == .notPublishedYet)
    }

    @Test("until the first publish, nothing the queue holds changes \"Not published yet\"")
    func neverPublished() {
        let states: [InvisiblePublishQueue.State] = [
            .idle, .debouncing, .queuedOffline, .publishing, .blocked(failureCount: 1), .failed(reason: "x"),
            .deferred(reason: "the site hasn't been published yet"), .paused,
        ]
        for state in states {
            #expect(status(state, last: nil) == .notPublishedYet, "\(state)")
            #expect(status(state, last: nil, paused: true) == .notPublishedYet, "\(state)")
        }
        // The owner's own first publish still shows.
        #expect(status(.deferred(reason: "x"), publishing: true, last: nil) == .publishing)
    }

    @Test("a site counts as published from its record, or from a publish before there was a record")
    func hasBeenPublished() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("publish-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: config) }
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        #expect(await !PublishStatus.hasBeenPublished(configDirectory: config))

        let store = SiteConfigStore(configDirectory: config)
        try await store.save(SiteSettings(displayName: "Bakery"))
        #expect(await !PublishStatus.hasBeenPublished(configDirectory: config))

        try await store.update { @Sendable in $0.workerDeployed = true }
        #expect(await PublishStatus.hasBeenPublished(configDirectory: config))

        try await store.update { @Sendable in $0.workerDeployed = nil }
        await PublishStatus.recordPublished(url: URL(string: "https://bakery.example")!, configDirectory: config)
        #expect(await PublishStatus.hasBeenPublished(configDirectory: config))
    }

    @Test("VoiceOver hears problems when they begin and Live only when it ends one, never a routine edit")
    func announcements() {
        let announce = PublishStatus.shouldAnnounce
        // A routine edit cycle stays quiet.
        #expect(!announce(.live, .changesWaiting))
        #expect(!announce(.changesWaiting, .publishing))
        #expect(!announce(.publishing, .live))
        // Problems are announced when they begin.
        #expect(announce(.publishing, .failed(reason: "x")))
        #expect(announce(.publishing, .blocked(failureCount: 1)))
        #expect(announce(.changesWaiting, .waitingForConnection))
        // ...and Live when it ends one.
        #expect(announce(.failed(reason: "x"), .live))
        #expect(announce(.blocked(failureCount: 2), .live))
        #expect(announce(.waitingForConnection, .live))
        #expect(announce(.waitingToPublish(reason: "x"), .live))
        // A new reason or count for the same outcome isn't news.
        #expect(!announce(.failed(reason: "a"), .failed(reason: "b")))
        #expect(!announce(.blocked(failureCount: 1), .blocked(failureCount: 3)))
        // The drawer already says "Publishing stopped" (#2315); the toolbar doesn't repeat it.
        #expect(!announce(.live, .paused))
        #expect(!PublishStatus.paused.isTransient)
        // The view compares against the last settled status, skipping the transient ones.
        #expect(PublishStatus.changesWaiting.isTransient && PublishStatus.publishing.isTransient)
        #expect(!PublishStatus.live.isTransient && !PublishStatus.failed(reason: "x").isTransient)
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
        // A pause (#2315) stays until the owner publishes again, however recent the last publish.
        #expect(status(.paused, last: later) == .paused)
    }

    @Test("only a block opens the blocked-publish sheet; every status has a symbol for no-color mode")
    func presentation() {
        let all: [PublishStatus] = [.live, .notPublishedYet, .changesWaiting, .waitingToPublish(reason: "r"),
                                    .publishing, .waitingForConnection, .blocked(failureCount: 1), .failed(reason: "r"), .paused]
        #expect(all.filter(\.opensBlockedSheet) == [.blocked(failureCount: 1)])
        #expect(Set(all.map(\.symbolName)).count == all.count)
        #expect(PublishStatus.live.tone == .good)
        #expect(PublishStatus.failed(reason: "r").tone == .problem)
        #expect(PublishStatus.blocked(failureCount: 1).tone == .attention)
        #expect(PublishStatus.paused.tone == .waiting)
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

    /// A finding shaped like the scan's PII report: masked excerpt, the mailto fix (#2306/#2323).
    private static let maskedFailure = PreDeployCheck.ScanFailure(
        category: .piiEmail, message: "Possible email address found", file: "dist/about/index.html",
        location: .init(line: 12, column: 5, excerpt: "jo…om"), fix: .mailtoLink)

    @Test("a blocked publish is stored as the scan reported it, and outlives a fresh read (#2490)")
    func recordsLastBlockedPublish() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("publish-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: config) }
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let store = SiteConfigStore(configDirectory: config)
        try await store.save(SiteSettings(displayName: "Bakery"))
        let warning = PreDeployCheck.ScanWarning(category: .mixedContent, message: "Mixed content", file: "dist/index.html")

        let recorded = await PublishStatus.recordBlocked(
            failures: [Self.maskedFailure], warnings: [warning], at: Self.t0, configDirectory: config)

        // A new store reads the file back, as a window opened after the block would.
        let settings = try await SiteConfigStore(configDirectory: config).load()
        #expect(settings.lastBlockedPublish == recorded)
        #expect(settings.lastBlockedPublish?.failures == [Self.maskedFailure])
        #expect(settings.lastBlockedPublish?.warnings == [warning])
        #expect(settings.lastBlockedPublish?.date == Self.t0)
        #expect(settings.displayName == "Bakery")
        // Only the masked excerpt is kept: the scan never reports the matched value.
        #expect(settings.lastBlockedPublish?.failures.first?.location?.excerpt == "jo…om")
    }

    @Test("a later block replaces the stored one, and a successful publish drops it (#2490)")
    func successfulPublishDropsBlockedPublish() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("publish-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: config) }
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let store = SiteConfigStore(configDirectory: config)
        let later = PreDeployCheck.ScanFailure(category: .keystaticRoute, message: "Keystatic admin route found")

        await PublishStatus.recordBlocked(failures: [Self.maskedFailure], warnings: [], at: Self.t0, configDirectory: config)
        await PublishStatus.recordBlocked(
            failures: [later], warnings: [], at: Self.t0.addingTimeInterval(60), configDirectory: config)
        #expect(try await store.load().lastBlockedPublish?.failures == [later])

        await PublishStatus.recordPublished(
            url: URL(string: "https://bakery.example")!, at: Self.t0.addingTimeInterval(120), configDirectory: config)
        let settings = try await store.load()
        #expect(settings.lastBlockedPublish == nil)
        #expect(settings.lastPublished?.url.absoluteString == "https://bakery.example")
    }
}
