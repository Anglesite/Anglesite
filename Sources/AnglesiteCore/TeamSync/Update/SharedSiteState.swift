import Foundation

/// What this computer knows about the shared copy of a site that several people edit. It is in the
/// site's `Config/`, so it is never part of the site.
struct SharedSiteState: Codable, Sendable, Equatable {
    /// What both people started from, for a file with a question that has no answer yet.
    struct Base: Codable, Sendable, Equatable {
        /// The text, from ``SharedTextMerge/openBase``.
        var text: String?
        /// The version that has the file, when the question is about the whole file.
        var version: String?
    }

    /// The newest version of the shared copy that this site's files have in them. `nil` while
    /// nobody has published.
    var version: String?
    /// The files with a question, by their path in `Source/`. This person's text is in the file until
    /// they answer.
    var open: [String: Base] = [:]

    /// Who publishes from this computer.
    var author: SharedCopyAuthor?
    /// The last version that was published from this computer, until it is known to be live.
    var sent: String?

    private static let filename = "shared-site.json"

    private static func store(in configDirectory: URL) -> CodableFileStore<SharedSiteState> {
        .json(fileURL: configDirectory.appendingPathComponent(filename))
    }

    /// Whether several people edit the site with this `Config/`.
    static func exists(in configDirectory: URL) -> Bool { store(in: configDirectory).exists() }

    /// The state, or `nil` when only one person edits the site.
    static func load(from configDirectory: URL) throws -> SharedSiteState? { try store(in: configDirectory).load() }

    func save(to configDirectory: URL) throws { try Self.store(in: configDirectory).saveIntoExistingDirectory(self) }
}
