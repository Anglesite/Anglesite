import Foundation

/// Durable, debounced scheduler for the local-first publish pipeline.
///
/// The site's git working tree remains the content source of truth. This queue persists only the
/// fact that the working tree still needs publishing, so an offline edit survives an app restart
/// without duplicating source data in app-owned state.
public actor InvisiblePublishQueue {
    /// The queue's lifecycle, surfaced through the `onStateChange` observer so the UI can
    /// mirror background publish activity without polling the actor.
    public enum State: Sendable, Equatable {
        /// Nothing pending: the working tree is published (or was never edited).
        case idle
        /// An edit landed and the idle window is counting down toward a publish.
        case debouncing
        /// Pending work is parked until connectivity returns; reconnection publishes
        /// immediately (the offline period already served as the debounce).
        case queuedOffline
        /// A publish attempt is running; its ``Result`` decides the next state.
        case publishing
        /// The pre-deploy security gate blocked the publish; mirrors
        /// ``Result/blocked(failureCount:)``. The pending marker persists.
        case blocked(failureCount: Int)
        /// The publish failed; mirrors ``Result/failed(reason:)``. The pending marker persists
        /// so a later edit or retry can drain it.
        case failed(reason: String)
        /// A local prerequisite isn't ready; mirrors ``Result/deferred(reason:)``.
        case deferred(reason: String)
        /// Automatic publishing is paused: the owner paused it (#2213) or stopped a publish
        /// (#2315). Edits still mark the queue pending, and the pause survives an app restart.
        case paused
    }

    /// Terminal outcome the injected ``Publisher`` reports for one publish attempt. Every
    /// non-`succeeded` case leaves the durable pending marker in place.
    public enum Result: Sendable, Equatable {
        /// The deploy finished; `url` is the live site. Clears the pending marker — unless an
        /// edit landed mid-publish, in which case the newer working tree is rescheduled.
        case succeeded(url: URL)
        /// The pre-deploy security gate refused the deploy; `failureCount` is the number of
        /// check failures it reported. Distinct from `failed` so the app can route it to the
        /// security-block notification path instead of a generic error.
        case blocked(failureCount: Int)
        /// The attempt failed with a user-presentable reason; the queue stays pending.
        case failed(reason: String)
        /// A local prerequisite such as the container runtime or API token is not ready. The
        /// durable queue remains pending and `retryPending()` may drain it later.
        case deferred(reason: String)
    }

    /// Runs one complete publish of the current working tree and reports its terminal
    /// ``Result``. The queue never inspects site content itself — this closure owns the whole
    /// pipeline (build, security gate, deploy), which is what keeps the queue's persisted
    /// state down to a single "still needs publishing" bit.
    public typealias Publisher = @Sendable () async -> Result
    /// Receives each distinct ``State`` transition (duplicates are suppressed). Invoked from
    /// the actor as transitions happen — hop to the main actor before touching UI.
    public typealias StateObserver = @Sendable (State) -> Void
    /// Debounce timer seam. Production always uses `Task.sleep`; tests can substitute a
    /// manually-triggered gate so the debounce "elapses" only when the test says so, instead of
    /// racing a real timer against actor scheduling under CI load (#762).
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private struct Record: Codable, Sendable {
        static let currentVersion = 1

        let version: Int
        let pending: Bool
        let lastEditedAt: Date
        /// Optional so a record written before pausing existed still decodes (as not paused).
        let paused: Bool?
        /// Set while the pause belongs to a go-back that is still running (#2483): the newest
        /// deployment in the publish history when it began. See ``pause(goingBackFrom:)``.
        var goingBackFrom: String?
    }

    /// Name of the durable pending-marker file, written under the site's app-owned `Config/`
    /// directory (never inside the `Source/` git repo — see the type doc).
    public static let filename = "invisible-publish-queue.json"

    /// The pending-marker file. Written compact, with unsorted keys and `Date`'s default
    /// (seconds since 2001) encoding, as a plain `JSONEncoder()` always wrote it, so a marker left
    /// by an earlier build still reads back the same (#2541).
    private let recordStore: CodableFileStore<Record>
    private let configDirectory: URL
    private let debounce: Duration
    private let publisher: Publisher
    private let onStateChange: StateObserver?
    private let now: @Sendable () -> Date
    private let sleep: Sleep

    private var state: State = .idle
    private var isOnline = false
    private var isPending = false
    private var isPaused = false
    /// See ``Record/goingBackFrom``.
    private var goingBackFrom: String?
    private var generation: UInt64 = 0
    private var lastEditedAt = Date.distantPast
    private var debounceTask: Task<Void, Never>?
    private var publishTask: Task<Void, Never>?

    /// Creates a queue for one site. Call `start(isOnline:)` to load any persisted pending
    /// marker and begin scheduling.
    ///
    /// - Parameters:
    ///   - configDirectory: The site's app-owned `Config/` directory; the pending marker is
    ///     persisted here as ``InvisiblePublishQueue/filename``.
    ///   - debounce: Idle window after the last edit before a publish begins.
    ///   - publisher: The closure that performs an actual publish — see ``Publisher``.
    ///   - onStateChange: Optional observer of state transitions — see ``StateObserver``.
    ///   - now: Clock seam; tests substitute a fixed date to make `lastEditedAt` deterministic.
    ///   - sleep: Debounce timer seam — see ``Sleep``.
    public init(
        configDirectory: URL,
        debounce: Duration = .seconds(3),
        publisher: @escaping Publisher,
        onStateChange: StateObserver? = nil,
        now: @escaping @Sendable () -> Date = { Date.now },
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.recordStore = Self.recordStore(configDirectory: configDirectory)
        self.configDirectory = configDirectory
        self.debounce = debounce
        self.publisher = publisher
        self.onStateChange = onStateChange
        self.now = now
        self.sleep = sleep
    }

    private static func recordStore(configDirectory: URL) -> CodableFileStore<Record> {
        .json(
            fileURL: configDirectory.appendingPathComponent(filename),
            outputFormatting: [],
            dateEncodingStrategy: .deferredToDate,
            dateDecodingStrategy: .deferredToDate)
    }

    /// Whether publishing is paused for the site with this `Config/`, as saved, for a caller with
    /// no queue of its own (Siri, Shortcuts, AppleScript: #2604). Reads a missing or unreadable
    /// record as not paused, as ``start(isOnline:)`` does.
    public static func isPublishingPaused(configDirectory: URL) -> Bool {
        guard let record = try? recordStore(configDirectory: configDirectory).load(),
              record.version == Record.currentVersion
        else { return false }
        return record.paused ?? false
    }

    /// Loads a pending marker and the paused flag from disk and begins scheduling against the
    /// current connectivity. Ends a pause that a go-back left behind without going back (#2483): the
    /// window closed, or the app quit, while it ran.
    public func start(isOnline: Bool) async {
        self.isOnline = isOnline
        if let record = loadRecord(), record.version == Record.currentVersion {
            isPaused = record.paused ?? false
            goingBackFrom = record.goingBackFrom
            if record.pending {
                isPending = true
                lastEditedAt = record.lastEditedAt
                generation &+= 1
            }
        }
        if let previous = goingBackFrom {
            let entries = await PublishHistoryStore(configDirectory: configDirectory).entries()
            let wentBack = EarlierVersions.isGoneBack(in: entries) && entries.last?.deploymentID != previous
            isPaused = wentBack
            goingBackFrom = nil
            persistRecord()
        }
        if isPaused {
            transition(to: .paused)
            return
        }
        guard isPending else {
            transition(to: .idle)
            return
        }
        if isOnline {
            scheduleDebounce()
        } else {
            transition(to: .queuedOffline)
        }
    }

    /// Marks the working tree dirty and restarts the idle debounce window.
    public func recordEdit() {
        isPending = true
        generation &+= 1
        lastEditedAt = now()
        persistRecord()

        guard publishTask == nil, !isPaused else { return }
        if isOnline {
            scheduleDebounce()
        } else {
            transition(to: .queuedOffline)
        }
    }

    /// Connectivity updates are idempotent. Reconnection drains a pending queue immediately;
    /// it does not impose another edit debounce because the offline period already supplied one.
    public func setOnline(_ online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        guard !isPaused else { return }
        if !online {
            debounceTask?.cancel()
            debounceTask = nil
            if isPending, publishTask == nil, !isPaused { transition(to: .queuedOffline) }
        } else if isPending, publishTask == nil, !isPaused {
            beginPublish()
        }
    }

    /// Retries a durable item when a non-network prerequisite becomes available (for example,
    /// after the site's container reaches its ready state).
    public func retryPending() {
        guard isPending, isOnline, publishTask == nil, !isPaused else { return }
        beginPublish()
    }

    /// Which edits the site's files had at one moment, from ``editMark()``.
    public struct EditMark: Sendable, Equatable {
        fileprivate let generation: UInt64
    }

    /// The edits up to now. Take one as the owner's own publish starts, for
    /// ``ownerPublished(upTo:)``.
    public func editMark() -> EditMark { EditMark(generation: generation) }

    /// The owner's own publish, which this queue doesn't run, put the site online. With no edit
    /// after `mark`, nothing waits any more. An edit that arrived while it ran was put off, and
    /// goes back on the normal schedule.
    public func ownerPublished(upTo mark: EditMark) {
        guard isPending, publishTask == nil else { return }
        if generation == mark.generation {
            debounceTask?.cancel()
            debounceTask = nil
            isPending = false
            persistRecord()
            transition(to: isPaused ? .paused : .idle)
        } else if !isPaused {
            if isOnline { scheduleDebounce() } else { transition(to: .queuedOffline) }
        }
    }

    /// Pauses background publishing until ``resume(publishingNow:)``: the owner chose Pause
    /// Automatic Publishing (#2213) or Stop Publishing (#2315). Cancels a pending debounce and
    /// persists the pause. Doesn't cancel a publish that is already running (see ``stop()`` for
    /// why); its result is recorded and the queue then stays paused.
    ///
    /// - Parameter deploymentID: For a pause that a go-back makes for itself (#2483), the newest
    ///   deployment in the publish history. If the site is closed before the go-back ends, the next
    ///   ``start(isOnline:)`` keeps the pause only when the history has a go-back since then.
    ///   Pausing again without it makes the pause a lasting one.
    public func pause(goingBackFrom deploymentID: String? = nil) {
        guard !isPaused else {
            if goingBackFrom != nil, deploymentID == nil {
                goingBackFrom = nil
                persistRecord()
            }
            return
        }
        isPaused = true
        goingBackFrom = deploymentID
        debounceTask?.cancel()
        debounceTask = nil
        persistRecord()
        if publishTask == nil { transition(to: .paused) }
    }

    /// Ends a ``pause(goingBackFrom:)``. With `publishingNow`, pending work publishes at once when online
    /// (Resume Publishing, #2213: the pause already served as the debounce). Without it, pending
    /// work goes back on the normal schedule (the owner chose Publish Site, #2315, which publishes
    /// itself): debounced when online, parked when offline.
    public func resume(publishingNow: Bool = false) {
        guard isPaused else { return }
        isPaused = false
        goingBackFrom = nil
        persistRecord()
        guard publishTask == nil else { return }
        if !isPending {
            transition(to: .idle)
        } else if isOnline {
            if publishingNow { beginPublish() } else { scheduleDebounce() }
        } else {
            transition(to: .queuedOffline)
        }
    }

    /// Whether background publishing is paused — see ``pause(goingBackFrom:)``.
    public func isPublishingPaused() -> Bool { isPaused }

    /// The queue's current lifecycle state.
    public func currentState() -> State { state }
    /// Whether the working tree still needs publishing — stays true while a publish is in
    /// flight, until an attempt succeeds for the latest edit generation.
    public func hasPendingPublish() -> Bool { isPending }

    /// Cancels the debounce and re-persists the pending marker for the next launch.
    ///
    /// Deliberately does *not* cancel an in-flight publish: a real deploy is intentionally
    /// allowed to reach its terminal result, because cancelling the wrapper task would cancel
    /// its child subprocess and leave remote state unclear.
    public func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        if isPending || isPaused { persistRecord() }
    }

    private func scheduleDebounce() {
        debounceTask?.cancel()
        transition(to: .debouncing)
        let delay = debounce
        debounceTask = Task { [weak self, sleep] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self?.beginPublish()
        }
    }

    private func beginPublish() {
        guard isPending, isOnline, publishTask == nil, !isPaused else { return }
        debounceTask?.cancel()
        debounceTask = nil
        let publishingGeneration = generation
        transition(to: .publishing)
        // Keep the queue alive until the real publish reaches a terminal result, even if its site
        // window closes. `finish` clears `publishTask`, breaking the temporary self/task cycle.
        publishTask = Task { [self, publisher] in
            let result = await publisher()
            finish(result, publishingGeneration: publishingGeneration)
        }
    }

    private func finish(_ result: Result, publishingGeneration: UInt64) {
        publishTask = nil
        switch result {
        case .succeeded:
            if generation == publishingGeneration {
                isPending = false
                persistRecord()
                transition(to: isPaused ? .paused : .idle)
            } else if isPaused {
                persistRecord()
                transition(to: .paused)
            } else {
                // An edit landed while the publish was running. The completed deploy covers the
                // old generation only, so debounce and publish the newer working tree.
                persistRecord()
                if isPaused {
                    transition(to: .paused)
                } else if isOnline {
                    scheduleDebounce()
                } else {
                    transition(to: .queuedOffline)
                }
            }
        case .blocked(let failureCount):
            persistRecord()
            transition(to: isPaused ? .paused : .blocked(failureCount: failureCount))
        case .failed(let reason):
            persistRecord()
            transition(to: isPaused ? .paused : .failed(reason: reason))
        case .deferred(let reason):
            persistRecord()
            // Waiting on a prerequisite isn't news while paused: nothing would publish anyway.
            transition(to: isPaused ? .paused : .deferred(reason: reason))
        }
    }

    private func transition(to newState: State) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
    }

    /// Writes the record, or removes it when there's nothing to remember (nothing pending, not
    /// paused), so a published, unpaused site leaves no file behind.
    private func persistRecord() {
        guard isPending || isPaused else {
            try? FileManager.default.removeItem(at: recordStore.url)
            return
        }
        let record = Record(
            version: Record.currentVersion, pending: isPending, lastEditedAt: lastEditedAt,
            paused: isPaused ? true : nil, goingBackFrom: goingBackFrom)
        // Best effort, as before: a failed write only loses the "publish when back online" hint.
        try? recordStore.save(record)
    }

    private func loadRecord() -> Record? {
        try? recordStore.load()
    }
}
