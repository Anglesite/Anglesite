import Foundation
import Testing
@testable import AnglesiteCore

/// What Siri, Shortcuts and AppleScript say before publishing over an earlier version (#2604).
/// No entry here has a recorded commit, so newer work can't be checked and the answer is "may".
/// `SourceRestoreTests` covers the check itself.
@Suite("EarlierVersionOnShow (#2604)")
struct EarlierVersionOnShowTests {
    private static let published = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ id: String, _ origin: PublishHistoryEntry.Origin = .edit, restoredFrom: String? = nil) -> PublishHistoryEntry {
        PublishHistoryEntry(
            versionID: id, deploymentID: "d-\(id)",
            publishedAt: id == "v1" ? Self.published : Self.published + 60,
            origin: origin, restoredFrom: restoredFrom)
    }

    private func read(_ history: [PublishHistoryEntry], paused: Bool) async throws -> EarlierVersionOnShow? {
        let config = FileManager.default.temporaryDirectory
            .appendingPathComponent("EarlierVersionOnShowTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: config) }
        let store = PublishHistoryStore(configDirectory: config)
        for entry in history { try await store.append(entry) }
        let queue = InvisiblePublishQueue(configDirectory: config, publisher: { .deferred(reason: "not in this test") })
        await queue.start(isOnline: false)
        if paused { await queue.pause() }
        #expect(InvisiblePublishQueue.isPublishingPaused(configDirectory: config) == paused)
        return await EarlierVersionOnShow.read(sourceDirectory: config, configDirectory: config)
    }

    @Test("only a site that is paused after going back is showing an earlier version")
    func rule() async throws {
        let wentBack = [entry("v1"), entry("v2"), entry("v3", .wentBack, restoredFrom: "v1")]
        #expect(try await read(wentBack, paused: true)
            == EarlierVersionOnShow(publishedAt: Self.published, newerWorkConfirmed: false))
        #expect(try await read(wentBack, paused: false) == nil)
        #expect(try await read([entry("v1"), entry("v2")], paused: true) == nil)
        #expect(try await read([], paused: true) == nil)
    }

    @Test("the texts name the version, and claim newer changes only when they're known")
    func texts() {
        let recent = EarlierVersionOnShow(publishedAt: Self.published, newerWorkConfirmed: true)
        let weekday = Self.published.formatted(.dateTime.weekday(.wide))
        let now = Self.published + 24 * 60 * 60
        #expect(recent.confirmation(siteName: "Bakery", now: now)
            == "Bakery is showing the version from \(weekday). You have newer changes that aren't on it, and publishing replaces that version. Publish Bakery?")
        #expect(recent.refusal(siteName: "Bakery", now: now)
            == "Bakery is showing the version from \(weekday), and publishing would replace it. Nothing was published. Open Bakery in Anglesite and choose Publish Site there.")

        let old = EarlierVersionOnShow(publishedAt: Self.published, newerWorkConfirmed: false)
        let day = Self.published.formatted(.dateTime.month(.wide).day())
        let text = old.confirmation(siteName: "Bakery", now: Self.published + 30 * 24 * 60 * 60)
        #expect(text.contains("the version from \(day). You may have newer changes"))
    }
}
