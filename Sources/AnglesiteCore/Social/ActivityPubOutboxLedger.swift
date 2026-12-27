import Foundation

/// Durable per-site record of which content entries have already been backfilled into the
/// ActivityPub outbox (#926) — `Config/activitypub-outbox.json`, app-owned, never in git. Same
/// shape and crash-safety contract as `POSSESyndicationLog`, but deliberately a separate file:
/// POSSE tracks outbound copies posted to *other* platforms, this tracks entries synced into
/// *this site's own* outbox — different concepts that happen to share a JSON-ledger pattern.
public struct ActivityPubOutboxLedger: Codable, Equatable, Sendable {
    /// One synced content entry.
    public struct Entry: Codable, Equatable, Sendable {
        /// The entry's canonical page URL — the dedupe key ``ActivityPubOutboxLedger/contains(canonicalURL:)``
        /// and ``ActivityPubOutboxLedger/record(_:)`` match on. Chosen over the activity id
        /// because it's the identity that's stable across deploys and known *before* the POST.
        /// Unlike `POSSESyndicationLog`, the site's address counts: at a new address, the site has
        /// a new actor, whose outbox has none of the entries (#2680).
        public let canonicalURL: String
        /// The activity id the outbox DO returned for this insert.
        public let activityID: String
        /// When the outbox accepted the entry (the backfill run's reference date — not the
        /// content's own publish date, which lives in the activity itself).
        public let syncedAt: Date

        /// Memberwise init, public so `ActivityPubOutboxBackfill` (and tests) can record
        /// entries directly.
        public init(canonicalURL: String, activityID: String, syncedAt: Date) {
            self.canonicalURL = canonicalURL
            self.activityID = activityID
            self.syncedAt = syncedAt
        }
    }

    /// A publish that brought the outbox up to date with the site (#2810).
    struct Publish: Codable, Equatable, Sendable {
        /// The actor's address. Another actor has other followers and an outbox of its own.
        let actor: String
        let date: Date
    }

    /// An entry that a publish found, and that the outbox doesn't have yet.
    struct Waiting: Codable, Equatable, Sendable {
        let canonicalURL: String
        /// When a publish found the entry first.
        let seenAt: Date
        /// Whether followers get the entry. Only the publish that finds an entry decides this, because
        /// a later one can't tell a new post from an old one that it failed to add.
        var isNew: Bool
    }

    /// The ledger's filename inside the site's `Config/` directory — app-owned state beside the
    /// repo, never inside it (see the type doc).
    public static let filename = "activitypub-outbox.json"

    /// All recorded entries, in sync order. `private(set)` so the only mutation path is
    /// ``record(_:)`` and its idempotent-insert contract can't be bypassed.
    public private(set) var entries: [Entry]

    /// The actor whose outbox holds the entries, by the last part of its address
    /// (`ActivityPubActor.slug`, #2684). Another actor's outbox has none of them.
    public let actorSlug: String

    /// The last publish, or `nil` when that isn't known. Then no post can be told to be new.
    private(set) var lastPublish: Publish?

    /// The entries that no request has put in the outbox yet, as far as the app knows.
    private(set) var waiting: [Waiting] = []

    /// Starts a ledger, empty by default — "brand-new site" and `load(from:)` returning `nil`
    /// deliberately collapse to the same starting state.
    public init(entries: [Entry] = [], actorSlug: String = ActivityPubActor.defaultSlug) {
        self.entries = entries
        self.actorSlug = actorSlug
    }

    /// Whether `canonicalURL` has already been synced — the filter `ActivityPubOutboxBackfill`
    /// applies before POSTing anything.
    public func contains(canonicalURL: String) -> Bool {
        entries.contains { $0.canonicalURL == canonicalURL }
    }

    /// No-ops if `entry.canonicalURL` is already recorded — the first successful sync wins,
    /// matching `POSSESyndicationLog.record`'s idempotent-insert contract.
    public mutating func record(_ entry: Entry) {
        guard !contains(canonicalURL: entry.canonicalURL) else { return }
        entries.append(entry)
        waiting.removeAll { $0.canonicalURL == entry.canonicalURL }
    }

    /// Whether a publish has seen the page at `path`, on any address of the site.
    func knows(path: String) -> Bool {
        (entries.map(\.canonicalURL) + waiting.map(\.canonicalURL)).contains {
            URL(string: $0).map(ActivityPubOutboxBackfill.pageKey) == path
        }
    }

    /// The canonical URLs of the entries that followers get when they go in the outbox (#2810).
    var newPosts: Set<String> { Set(waiting.filter(\.isNew).map(\.canonicalURL)) }

    /// Records a publish, and decides for each entry that no earlier publish saw whether it is new.
    ///
    /// Other servers can keep a post that was sent to them, so an entry is new only when all of this
    /// is certain: an earlier publish put the site's entries in the outbox of this same actor, the
    /// entry's date is on or after the day of the last publish, and the entry isn't one that the
    /// outbox can have under another address. Save the ledger before the first request: a publish
    /// that stops halfway must not decide again.
    ///
    /// - Parameters:
    ///   - planned: All the entries that the site shows now.
    ///   - actor: The address of the site's actor.
    ///   - date: The time of this publish.
    ///   - timeZone: The owner's time zone, for the day of the last publish.
    ///   - staysQuiet: Whether an entry is never new, whatever its date.
    ///   - mayBeMoved: Whether something else than the ledger says that an entry can be an earlier post
    ///     at another address. Only asked for an entry that is new otherwise.
    /// - Returns: The entries that would be new, but that can be an earlier post at another address.
    mutating func beginPublish(
        of planned: [OutboxBackfillPlan.Entry], by actor: URL, at date: Date, timeZone: TimeZone,
        staysQuiet: (OutboxBackfillPlan.Entry) -> Bool = { _ in false },
        mayBeMoved: (OutboxBackfillPlan.Entry) -> Bool = { _ in false }
    ) -> [OutboxBackfillPlan.Entry] {
        let actor = actor.absoluteString.lowercased()
        if lastPublish?.actor != actor { forgetLastPublish() }
        let firstNewDate = lastPublish.map { Self.start(ofDayOf: $0.date, in: timeZone) }

        // The page of a post that was renamed is gone, and the same post is at another address. So an
        // entry that went out on or after the new one's date can be the same post.
        let pages = Set(planned.map { SiteAddress.pagePath($0.canonicalURL) })
        let goneSince = (entries.map { ($0.canonicalURL, $0.syncedAt) } + waiting.map { ($0.canonicalURL, $0.seenAt) })
            .filter { address, _ in !pages.contains(URL(string: address).map(SiteAddress.pagePath) ?? address) }
            .map(\.1).max()

        var possiblyMoved: [OutboxBackfillPlan.Entry] = []
        let known = Set(entries.map(\.canonicalURL) + waiting.map(\.canonicalURL))
        for entry in planned where !known.contains(entry.canonicalURL.absoluteString) {
            var isNew = false
            if let firstNewDate, entry.publishedAt >= firstNewDate, !staysQuiet(entry) {
                let isAfterGone = goneSince.map { $0 < Self.start(ofDayOf: entry.publishedAt, in: timeZone) } ?? true
                isNew = isAfterGone && !mayBeMoved(entry)
                if !isNew { possiblyMoved.append(entry) }
            }
            waiting.append(.init(canonicalURL: entry.canonicalURL.absoluteString, seenAt: date, isNew: isNew))
        }
        lastPublish = Publish(actor: actor, date: date)
        return possiblyMoved
    }

    /// After this, the next publish sends nothing to followers. For a publish that leaves the outbox
    /// alone, such as one with the Fediverse turned off: the posts of that time aren't new later.
    private mutating func forgetLastPublish() {
        lastPublish = nil
        for index in waiting.indices { waiting[index].isNew = false }
    }

    /// Records in `configDirectory` that a publish left the outbox alone (see `forgetLastPublish()`).
    /// A site without a ledger stays without one.
    ///
    /// - Parameter configDirectory: The site's `Config/`.
    public static func recordPublishWithoutOutbox(in configDirectory: URL) {
        guard var ledger = load(from: configDirectory), ledger.lastPublish != nil else { return }
        ledger.forgetLastPublish()
        try? ledger.save(to: configDirectory)
    }

    /// The start of the day of `date`, as `PostDate` reads a post's date: without a time, it is
    /// midnight in UTC. The app writes the day in UTC and an owner writes their own, so the earlier
    /// of the two counts.
    private static func start(ofDayOf date: Date, in timeZone: TimeZone) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var own = utc
        own.timeZone = timeZone
        let ownDay = utc.date(from: own.dateComponents([.year, .month, .day], from: date))
        return min(utc.startOfDay(for: date), ownDay ?? date)
    }

    private struct Envelope: Codable, Sendable {
        let entries: [Entry]
        /// `nil` for the default actor, so the file of a site that has it stays as it always was.
        let actorSlug: String?
        /// `nil` in a file from before #2810.
        let lastPublish: Publish?
        /// `nil` when nothing waits.
        let waiting: [Waiting]?
    }

    /// The ledger's file in `configDirectory`, with `CodableFileStore.json`'s defaults
    /// (pretty-printed, sorted keys, ISO 8601 dates) — the settings it has always been written
    /// with (#2541).
    private static func fileStore(in configDirectory: URL) -> CodableFileStore<Envelope> {
        .json(fileURL: configDirectory.appendingPathComponent(filename))
    }

    /// Reads the ledger from `configDirectory` — `nil` for a missing *or* undecodable file.
    /// Both collapse to "start fresh" on purpose: the worst consequence is re-posting entries
    /// the outbox already accepted, which is preferable to a corrupt ledger blocking the whole
    /// backfill. No follower gets those, because a fresh ledger knows no earlier publish.
    public static func load(from configDirectory: URL) -> ActivityPubOutboxLedger? {
        guard let envelope = try? fileStore(in: configDirectory).load() else { return nil }
        var ledger = ActivityPubOutboxLedger(
            entries: envelope.entries, actorSlug: envelope.actorSlug ?? ActivityPubActor.defaultSlug)
        ledger.lastPublish = envelope.lastPublish
        ledger.waiting = envelope.waiting ?? []
        return ledger
    }

    /// Writes the ledger atomically (a crash mid-write leaves the previous file intact, per the
    /// crash-safety contract in the type doc), creating `configDirectory` if needed. Output is
    /// pretty-printed with sorted keys so successive writes diff cleanly.
    public func save(to configDirectory: URL) throws {
        try Self.fileStore(in: configDirectory).save(Envelope(
            entries: entries, actorSlug: actorSlug == ActivityPubActor.defaultSlug ? nil : actorSlug,
            lastPublish: lastPublish, waiting: waiting.isEmpty ? nil : waiting))
    }
}
