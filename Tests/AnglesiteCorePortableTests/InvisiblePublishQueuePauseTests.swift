import Foundation
import Testing
@testable import AnglesiteCore

/// Pausing automatic publishing (#2213, design doc §4). Portable, unlike the rest of the queue's
/// suite, so it runs on the Linux lane too. The debounce never elapses here (its sleep waits
/// until cancelled), so every publish these tests see comes from `resume()`, reconnecting or
/// `retryPending()`, never from a timer.
@Suite("Invisible publish queue: pause (#2213)")
struct InvisiblePublishQueuePauseTests {
    private actor Probe {
        private(set) var calls = 0
        private var gate: CheckedContinuation<Void, Never>?
        private var holds = false

        func holdNext() { holds = true }
        func release() { gate?.resume(); gate = nil }
        func waitUntilHeld() async { while gate == nil { await Task.yield() } }

        func publish() async -> InvisiblePublishQueue.Result {
            calls += 1
            if holds {
                holds = false
                await withCheckedContinuation { gate = $0 }
            }
            return .succeeded(url: URL(string: "https://example.com")!)
        }
    }

    private actor States {
        private(set) var seen: [InvisiblePublishQueue.State] = []
        func append(_ state: InvisiblePublishQueue.State) { seen.append(state) }
    }

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InvisiblePublishQueuePauseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func queue(_ dir: URL, _ probe: Probe, states: States? = nil) -> InvisiblePublishQueue {
        InvisiblePublishQueue(
            configDirectory: dir,
            publisher: { await probe.publish() },
            onStateChange: { state in Task { await states?.append(state) } },
            // The debounce never elapses on its own: these tests drive publishing by pausing
            // and resuming, so a timer firing would publish behind their back.
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) })  // sleep-is-subject
    }

    private func settle(_ queue: InvisiblePublishQueue, _ until: @escaping @Sendable () async -> Bool) async throws {
        for _ in 0..<10_000 {
            if await until() { return }
            await Task.yield()
        }
        Issue.record("the queue didn't settle")
    }

    private func recordFile(_ dir: URL) -> URL { dir.appendingPathComponent(InvisiblePublishQueue.filename) }

    @Test("the owner's own publish ends the wait of the edits that it included")
    func ownerPublishIncludesEarlierEdits() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Probe()
        let q = queue(dir, probe)
        await q.start(isOnline: true)
        await q.recordEdit()
        await q.ownerPublished(upTo: q.editMark())

        #expect(await q.currentState() == .idle)
        #expect(await !q.hasPendingPublish())
        #expect(!FileManager.default.fileExists(atPath: recordFile(dir).path), "the next open publishes nothing again")
        #expect(await probe.calls == 0)
    }

    @Test("an edit made while the owner's own publish ran goes online next")
    func editDuringOwnerPublish() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let q = InvisiblePublishQueue(
            configDirectory: dir,
            publisher: { .deferred(reason: "another site operation is running") },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) })  // sleep-is-subject
        await q.start(isOnline: true)
        let mark = await q.editMark()
        await q.recordEdit()
        await q.retryPending()
        try await settle(q) { await q.currentState() == .deferred(reason: "another site operation is running") }

        await q.ownerPublished(upTo: mark)
        #expect(await q.currentState() == .debouncing)
        #expect(await q.hasPendingPublish())
    }

    @Test("while paused, edits only wait: no debounce, and reconnecting or retrying doesn't publish")
    func pausedEditsWait() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Probe()
        let q = queue(dir, probe)
        await q.start(isOnline: false)
        await q.pause()
        #expect(await q.currentState() == .paused)

        await q.recordEdit()
        await q.setOnline(true)
        await q.retryPending()
        #expect(await q.currentState() == .paused)
        #expect(await q.hasPendingPublish())
        #expect(await probe.calls == 0)
    }

    @Test("resuming after Publish Site puts waiting changes back on the normal schedule")
    func resumeOnSchedule() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Probe()
        let q = queue(dir, probe)
        await q.start(isOnline: true)
        await q.pause()
        await q.recordEdit()
        // Publish Site publishes itself (#2315), so the queue debounces rather than publishing too.
        await q.resume()
        #expect(await q.currentState() == .debouncing)
        #expect(await probe.calls == 0)
        #expect(await !q.isPublishingPaused())
    }

    @Test("resuming publishes waiting changes at once, or settles idle when nothing waits")
    func resume() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Probe()
        let q = queue(dir, probe)
        await q.start(isOnline: true)
        await q.pause()
        await q.resume(publishingNow: true)
        #expect(await q.currentState() == .idle)
        #expect(!FileManager.default.fileExists(atPath: recordFile(dir).path), "nothing to remember")

        await q.pause()
        await q.recordEdit()
        await q.resume(publishingNow: true)
        try await settle(q) { await q.currentState() == .idle }
        #expect(await probe.calls == 1)
        #expect(await !q.hasPendingPublish())
        #expect(await !q.isPublishingPaused())
    }

    @Test("resuming offline waits for the connection")
    func resumeOffline() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Probe()
        let q = queue(dir, probe)
        await q.start(isOnline: false)
        await q.pause()
        await q.recordEdit()
        await q.resume(publishingNow: true)
        #expect(await q.currentState() == .queuedOffline)
        await q.setOnline(true)
        try await settle(q) { await probe.calls == 1 }
    }

    @Test("a pause survives a relaunch, with or without changes waiting")
    func persisted() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Probe()
        let first = queue(dir, probe)
        await first.start(isOnline: true)
        await first.pause()
        await first.stop()

        let second = queue(dir, probe)
        await second.start(isOnline: true)
        #expect(await second.currentState() == .paused)
        #expect(await second.isPublishingPaused())
        #expect(await !second.hasPendingPublish())

        await second.recordEdit()
        await second.stop()
        let third = queue(dir, probe)
        await third.start(isOnline: true)
        #expect(await third.currentState() == .paused)
        #expect(await third.hasPendingPublish())
        #expect(await probe.calls == 0)
    }

    @Test("a record written before pausing existed still reads, as not paused")
    func legacyRecord() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"version":1,"pending":true,"lastEditedAt":0}"#.utf8).write(to: recordFile(dir))
        let probe = Probe()
        let q = queue(dir, probe)
        await q.start(isOnline: false)
        #expect(await q.currentState() == .queuedOffline)
        #expect(await !q.isPublishingPaused())
    }

    @Test("a publish running when the owner pauses finishes, then settles paused")
    func pauseDuringPublish() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Probe()
        let states = States()
        let q = queue(dir, probe, states: states)
        await q.start(isOnline: false)
        await q.recordEdit()
        await probe.holdNext()
        await q.setOnline(true)
        await probe.waitUntilHeld()
        #expect(await q.currentState() == .publishing)

        await q.pause()
        #expect(await q.currentState() == .publishing, "the running publish isn't cut short")
        await q.recordEdit()
        await probe.release()
        try await settle(q) { await q.currentState() == .paused }
        #expect(await q.hasPendingPublish(), "the edit made mid-publish still waits")
        #expect(await probe.calls == 1)
    }

    /// A site whose window closed while a go-back ran: paused by the go-back, with `history` since then.
    private func closedWhileGoingBack(
        _ history: [PublishHistoryEntry], pausedAgain: Bool = false
    ) async throws -> (InvisiblePublishQueue, Probe, URL) {
        let dir = try directory()
        let store = PublishHistoryStore(configDirectory: dir)
        try await store.append(entry("v1", .edit))
        let probe = Probe()
        let first = queue(dir, probe)
        await first.start(isOnline: false)
        await first.recordEdit()
        await first.pause(goingBackFrom: "d-v1")
        if pausedAgain { await first.pause() }
        await first.stop()
        #expect(InvisiblePublishQueue.isPublishingPaused(configDirectory: dir), "while it runs, nothing else publishes")
        for entry in history { try await store.append(entry) }

        let second = queue(dir, probe)
        await second.start(isOnline: false)
        return (second, probe, dir)
    }

    private func entry(_ id: String, _ origin: PublishHistoryEntry.Origin) -> PublishHistoryEntry {
        PublishHistoryEntry(
            versionID: id, deploymentID: "d-\(id)", publishedAt: Date(timeIntervalSince1970: 1_800_000_000), origin: origin,
            restoredFrom: origin == .wentBack ? "v0" : nil)
    }

    @Test("a go-back that the closing window cut short doesn't leave publishing paused (#2483)")
    func unfinishedGoBack() async throws {
        let (q, probe, dir) = try await closedWhileGoingBack([])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await !q.isPublishingPaused())
        #expect(await q.currentState() == .queuedOffline)
        #expect(!InvisiblePublishQueue.isPublishingPaused(configDirectory: dir))

        await q.setOnline(true)
        try await settle(q) { await q.currentState() == .idle }
        #expect(await probe.calls == 1, "the waiting edit publishes")
    }

    @Test("a go-back that finished after the window closed leaves publishing paused (#2483)")
    func finishedGoBack() async throws {
        let (q, _, dir) = try await closedWhileGoingBack([entry("v2", .wentBack)])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await q.currentState() == .paused)

        // The pause is the owner's now, so a later publish doesn't end it at the next open.
        await q.stop()
        try await PublishHistoryStore(configDirectory: dir).append(entry("v3", .edit))
        let third = queue(dir, Probe())
        await third.start(isOnline: false)
        #expect(await third.currentState() == .paused)
    }

    @Test("pausing again during a go-back makes the pause a lasting one (#2483)")
    func pausedAgainDuringGoBack() async throws {
        let (q, _, dir) = try await closedWhileGoingBack([], pausedAgain: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await q.currentState() == .paused)
    }
}
