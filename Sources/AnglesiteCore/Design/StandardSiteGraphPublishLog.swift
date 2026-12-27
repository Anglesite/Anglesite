import Foundation

/// Ledger for ``StandardSiteGraphPublishCommand``, mirroring ``StandardSitePublishLog``'s shape.
/// Lives in the site's `Config/` directory (app-owned state, not the site's git repo). Names a
/// blogroll entry by `sourceFile` (its content-file path), not `path`, since blogroll entries have
/// no routed canonical page the way a post's `path` does.
public struct StandardSiteGraphPublishLog: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let sourceFile: String
        public let uri: String
        public let lastPublishedAt: Date

        public init(sourceFile: String, uri: String, lastPublishedAt: Date) {
            self.sourceFile = sourceFile
            self.uri = uri
            self.lastPublishedAt = lastPublishedAt
        }
    }

    public static let filename = "standard-site-graph-publish.json"
    public var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    private struct Envelope: Codable, Sendable { let entries: [Entry] }

    /// The ledger's file in `configDirectory`, with `CodableFileStore.json`'s defaults
    /// (pretty-printed, sorted keys, ISO 8601 dates) — the settings it has always been written
    /// with (#2541).
    private static func fileStore(in configDirectory: URL) -> CodableFileStore<Envelope> {
        .json(fileURL: configDirectory.appendingPathComponent(filename))
    }

    public static func load(from configDirectory: URL) -> StandardSiteGraphPublishLog? {
        guard let envelope = try? fileStore(in: configDirectory).load() else { return nil }
        return StandardSiteGraphPublishLog(entries: envelope.entries)
    }

    public func save(to configDirectory: URL) throws {
        try Self.fileStore(in: configDirectory).save(Envelope(entries: entries))
    }

    /// Records or replaces the ledgered entry for `entry.uri`. An entry for the same file with
    /// another `uri` stays, because its record is still in the account.
    public mutating func record(_ entry: Entry) {
        if let index = entries.firstIndex(where: { $0.uri == entry.uri }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }
}
