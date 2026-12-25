import Foundation

/// Durable per-site POSSE ledger. Recording the returned social URL before source write-back means
/// a crash cannot silently duplicate the post: the next deploy retries write-back from this ledger.
public struct POSSESyndicationLog: Equatable, Sendable {
    /// One successful syndication: which source post went to which platform, and where it
    /// landed. Identity for dedup purposes is (the path of `canonicalURL`, `platform`) — see
    /// ``POSSESyndicationLog/contains(canonicalURL:platform:)``.
    public struct Entry: Codable, Equatable, Sendable {
        /// Site-relative path of the source file carrying the `posse:` opt-in; used for the
        /// `syndication:` frontmatter write-back.
        public let sourceFile: String
        /// The post's published URL on the owner's own site, at the address the site had then.
        public let canonicalURL: URL
        /// Normalized platform key (`"mastodon"` or `"bluesky"`), never the raw frontmatter
        /// spelling (`"fediverse"`, `"bsky"`).
        public let platform: String
        /// The URL the platform returned for the syndicated copy — the Webmention target.
        public let syndicationURL: URL
        /// When the platform accepted the post.
        public let postedAt: Date
        /// When the backfeed webmention was sent, or `nil` while it's still pending — the send
        /// waits for a *subsequent* deploy to make the written-back `u-syndication` link live.
        public var backfeedSentAt: Date?

        /// Memberwise initializer; `backfeedSentAt` defaults to `nil` because a freshly
        /// recorded entry is always pre-backfeed.
        public init(
            sourceFile: String,
            canonicalURL: URL,
            platform: String,
            syndicationURL: URL,
            postedAt: Date,
            backfeedSentAt: Date? = nil
        ) {
            self.sourceFile = sourceFile
            self.canonicalURL = canonicalURL
            self.platform = platform
            self.syndicationURL = syndicationURL
            self.postedAt = postedAt
            self.backfeedSentAt = backfeedSentAt
        }
    }

    /// The ledger's file name inside the package's `Config/` directory — app-owned state, so it
    /// lives beside `settings.plist`, never in the site's git repo.
    public static let filename = "posse-syndication.json"
    /// All recorded syndications, in the order they were posted.
    public var entries: [Entry]

    /// Creates a ledger; empty by default, matching a site that has never syndicated.
    public init(entries: [Entry] = []) { self.entries = entries }

    private struct Envelope: Codable, Sendable { let entries: [Entry] }

    /// The ledger's file in `configDirectory`, with `CodableFileStore.json`'s defaults
    /// (pretty-printed, sorted keys, ISO 8601 dates) — the settings it has always been written
    /// with (#2541).
    private static func fileStore(in configDirectory: URL) -> CodableFileStore<Envelope> {
        .json(fileURL: configDirectory.appendingPathComponent(filename))
    }

    /// Loads the ledger from `configDirectory`, or `nil` if the file is missing or unreadable.
    /// Deliberately non-throwing: a missing or corrupt ledger degrades to "never syndicated"
    /// rather than blocking the deploy pipeline, and the posting side's stable
    /// idempotency/record keys blunt the resulting re-post attempts.
    public static func load(from configDirectory: URL) -> POSSESyndicationLog? {
        guard let envelope = try? fileStore(in: configDirectory).load() else { return nil }
        return POSSESyndicationLog(entries: envelope.entries)
    }

    /// Atomically writes the ledger (creating `configDirectory` if needed). Pretty-printed with
    /// sorted keys so the file diffs cleanly when a user inspects Config/ by hand.
    public func save(to configDirectory: URL) throws {
        try Self.fileStore(in: configDirectory).save(Envelope(entries: entries))
    }

    /// Whether this post has already been syndicated to this platform — the guard that makes a
    /// re-run of the deploy pipeline a no-op instead of a double post. Only the page's path counts,
    /// so a site that gets its own domain doesn't post its old posts again (#2680).
    public func contains(canonicalURL: URL, platform: String) -> Bool {
        let path = SiteAddress.pagePath(canonicalURL)
        return entries.contains { $0.platform == platform && SiteAddress.pagePath($0.canonicalURL) == path }
    }

    /// The entry for the post in `sourceFile` on `platform`. A post can have a new address: Anglesite
    /// had the wrong one for some imported sites (#2772). It is still the same post, so it must not
    /// be posted again.
    public func entry(sourceFile: String, platform: String) -> Entry? {
        entries.first { $0.platform == platform && $0.sourceFile == sourceFile }
    }

    /// The entry for the page at `path` on `platform`, whichever of the site's addresses it was
    /// posted from: a site that got its own domain since then still has its workers.dev URLs here
    /// (#2602).
    public func entry(path: String, platform: String) -> Entry? {
        entries.first {
            $0.platform == platform
                && URL(string: path, relativeTo: $0.canonicalURL)?.absoluteURL == $0.canonicalURL
        }
    }

    /// Appends `entry` unless its page is already ledgered for its platform — recording
    /// is idempotent so callers don't need their own dedup check.
    public mutating func record(_ entry: Entry) {
        guard !contains(canonicalURL: entry.canonicalURL, platform: entry.platform) else { return }
        entries.append(entry)
    }

    /// Stamps ``Entry/backfeedSentAt`` on the ledgered entry matching `entry`'s
    /// (canonicalURL, platform) pair; a no-op if no match exists. Matching by identity pair
    /// rather than full equality means the caller's copy needn't be byte-identical to the
    /// stored one.
    public mutating func markBackfeedSent(for entry: Entry, at date: Date) {
        guard let index = entries.firstIndex(where: {
            $0.canonicalURL == entry.canonicalURL && $0.platform == entry.platform
        }) else { return }
        entries[index].backfeedSentAt = date
    }
}
