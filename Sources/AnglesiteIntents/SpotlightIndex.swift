import AppIntents
import CoreSpotlight
import Foundation
import OSLog

/// The app's own named Spotlight index, and the only place that talks to `CSSearchableIndex`.
///
/// Apple keeps the default index for prototypes, and calls it a programming error to use a named
/// index from two threads at the same time. So the site indexer, the content indexer and
/// Spotlight's own requests to index again all come through this actor, which runs one job at a time.
actor SpotlightIndex {
    /// The name the system files the entries under. A new name starts an empty index and leaves the
    /// old entries behind, so don't change it.
    static let name = "io.dwk.anglesite.content"
    private static let oldEntriesRemovedKey = "spotlight.defaultIndexCleared"

    static let shared = SpotlightIndex(
        oldEntriesAreRemoved: { UserDefaults.standard.bool(forKey: SpotlightIndex.oldEntriesRemovedKey) },
        recordRemoval: { UserDefaults.standard.set(true, forKey: SpotlightIndex.oldEntriesRemovedKey) },
        removeOldEntries: { try await SpotlightIndex.removeEntriesFromDefaultIndex() }
    )

    private let log = Logger(subsystem: "io.dwk.anglesite", category: "spotlight-index")
    private let oldEntriesAreRemoved: @Sendable () -> Bool
    private let recordRemoval: @Sendable () -> Void
    private let removeOldEntries: @Sendable () async throws -> Void
    private var triedRemoval = false
    /// The newest job. Each job waits for the one before it: an actor alone doesn't do that,
    /// because it takes the next call while a job waits for the system.
    private var newestJob: Task<Void, any Error>?

    /// The closures are the test seam: the live index has none.
    init(
        oldEntriesAreRemoved: @escaping @Sendable () -> Bool,
        recordRemoval: @escaping @Sendable () -> Void,
        removeOldEntries: @escaping @Sendable () async throws -> Void
    ) {
        self.oldEntriesAreRemoved = oldEntriesAreRemoved
        self.recordRemoval = recordRemoval
        self.removeOldEntries = removeOldEntries
    }

    /// Adds these entities, or replaces the entries that have the same ids.
    func index<Entity: IndexedEntity>(_ entities: [Entity]) async throws {
        try await run {
            try await CSSearchableIndex(name: SpotlightIndex.name).indexAppEntities(entities)
        }
    }

    /// Removes the entries with these ids. An id that isn't in the index is not an error.
    func delete<Entity: IndexedEntity>(_ type: Entity.Type, identifiers: [String]) async throws
    where Entity.ID == String {
        try await run {
            try await CSSearchableIndex(name: SpotlightIndex.name)
                .deleteAppEntities(identifiedBy: identifiers, ofType: type)
        }
    }

    /// Runs `job` after every job that came before it, whether or not those succeeded.
    func run(_ job: @escaping @Sendable () async throws -> Void) async throws {
        let previous = newestJob
        let task = Task {
            _ = await previous?.result
            await removeOldEntriesIfNeeded()
            try await job()
        }
        newestJob = task
        try await task.value
    }

    /// Before #2758 the entries were in the default index. They must go, or Spotlight shows each
    /// page twice. A failure doesn't stop the new entries: the next launch tries again.
    private func removeOldEntriesIfNeeded() async {
        guard !triedRemoval, !oldEntriesAreRemoved() else { return }
        triedRemoval = true
        do {
            try await removeOldEntries()
            recordRemoval()
        } catch {
            log.error("old entries not removed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func removeEntriesFromDefaultIndex() async throws {
        try await CSSearchableIndex.default().deleteAppEntities(ofType: SiteEntity.self)
        try await CSSearchableIndex.default().deleteAppEntities(ofType: PageEntity.self)
        try await CSSearchableIndex.default().deleteAppEntities(ofType: PostEntity.self)
        try await CSSearchableIndex.default().deleteAppEntities(ofType: ImageEntity.self)
    }
}

/// What a query does when Spotlight asks for some of its entries again.
enum SpotlightReindex {
    /// Writes the entries that Anglesite still finds, and removes the rest: Spotlight asks about an
    /// id because it has an entry for it, and that entry would open nothing. Leave out the ids of a
    /// site that couldn't be read (`ContentGraphLoader.settledIDs`), so that their entries stay.
    static func replace<Entity: Identifiable & Sendable>(
        _ identifiers: [String],
        with entities: [Entity],
        index: ([Entity]) async throws -> Void,
        delete: ([String]) async throws -> Void
    ) async throws where Entity.ID == String {
        let found = Set(entities.map(\.id))
        let gone = identifiers.filter { !found.contains($0) }
        if !gone.isEmpty { try await delete(gone) }
        if !entities.isEmpty { try await index(entities) }
    }
}
