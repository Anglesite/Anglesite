import Foundation

/// Durable per-site Standard.site publish ledger. Records have deterministic keys, so re-publishing
/// is always safe without this ledger — it exists for debug-pane history, and to find the records
/// to delete: those of removed posts, and those that a record with another key replaced.
public struct StandardSitePublishLog: Equatable, Sendable {
    /// One successfully published `site.standard.document` record.
    public struct Entry: Codable, Equatable, Sendable {
        /// The document's URL path, e.g. `/blog/hello-world/`. Two entries can have the same one,
        /// until the record that the newer one replaced is deleted.
        public let path: String
        /// The record's resulting at-URI (`at://<did>/site.standard.document/<rkey>`), which
        /// identifies the entry.
        public let uri: String
        /// The record's `publishedAt` value.
        public let publishedAt: Date
        /// When this record was last successfully written (put), as opposed to `publishedAt`
        /// which reflects the content's own publish date.
        public let lastPublishedAt: Date
        /// Identifies the record's exact content, so an unchanged EmDash article isn't written
        /// again. `nil` for a site whose articles are files, where every record is written on
        /// every publish.
        public let fingerprint: String?

        /// Memberwise initializer.
        public init(
            path: String, uri: String, publishedAt: Date, lastPublishedAt: Date, fingerprint: String? = nil
        ) {
            self.path = path
            self.uri = uri
            self.publishedAt = publishedAt
            self.lastPublishedAt = lastPublishedAt
            self.fingerprint = fingerprint
        }
    }

    /// The ledger's file name inside the package's `Config/` directory — app-owned state, so it
    /// lives beside `settings.plist`, never in the site's git repo.
    public static let filename = "standard-site-publish.json"
    /// The site's `site.standard.publication` record's at-URI, once first published. When its key
    /// changes, this stays the earlier record's until that one is deleted.
    public var publicationURI: String?
    /// All recorded documents, in the order they were first published.
    public var entries: [Entry]
    /// The Bluesky account whose DID is in `.site-config` (`accountKey(for:)`), so a publish
    /// signs in before the build only when the account is new or has changed.
    public var account: String?

    /// Creates a ledger; empty by default, matching a site that has never published.
    public init(publicationURI: String? = nil, entries: [Entry] = [], account: String? = nil) {
        self.publicationURI = publicationURI
        self.entries = entries
        self.account = account
    }

    /// Names the account `bluesky` signs in to: its server and its handle or email, never the
    /// password.
    static func accountKey(for bluesky: POSSECredentials.Bluesky) -> String {
        "\(bluesky.pdsURL.absoluteString) \(bluesky.identifier)"
    }

    private struct Envelope: Codable, Sendable {
        let publicationURI: String?
        let entries: [Entry]
        let account: String?
    }

    /// The ledger's file in `configDirectory`, with `CodableFileStore.json`'s defaults
    /// (pretty-printed, sorted keys, ISO 8601 dates) — the settings it has always been written
    /// with (#2541).
    private static func fileStore(in configDirectory: URL) -> CodableFileStore<Envelope> {
        .json(fileURL: configDirectory.appendingPathComponent(filename))
    }

    /// Loads the ledger from `configDirectory`, or `nil` if the file is missing or unreadable.
    /// Deliberately non-throwing: a missing or corrupt ledger degrades to "never published"
    /// rather than blocking the deploy pipeline — deterministic rkeys make every record safe to
    /// re-put regardless.
    public static func load(from configDirectory: URL) -> StandardSitePublishLog? {
        guard let envelope = try? fileStore(in: configDirectory).load() else { return nil }
        return StandardSitePublishLog(
            publicationURI: envelope.publicationURI, entries: envelope.entries, account: envelope.account)
    }

    /// Atomically writes the ledger (creating `configDirectory` if needed). Pretty-printed with
    /// sorted keys so the file diffs cleanly when a user inspects Config/ by hand.
    public func save(to configDirectory: URL) throws {
        try Self.fileStore(in: configDirectory).save(
            Envelope(publicationURI: publicationURI, entries: entries, account: account))
    }

    /// Records or replaces the ledgered entry for `entry.uri` — a re-publish overwrites the
    /// prior entry in place rather than accumulating duplicates. An entry for the same page with
    /// another `uri` stays, because its record is still in the account.
    public mutating func record(_ entry: Entry) {
        if let index = entries.firstIndex(where: { $0.uri == entry.uri }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }
}
