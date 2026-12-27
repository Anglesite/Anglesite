import Foundation

/// Reads and writes `Source/saved-links.json`: the links of a site that died, each with the copy at
/// the Internet Archive that visitors get instead (#2807).
///
/// The template's `scripts/saved-links.ts` reads it when the site builds. It is in `Source/`, in git,
/// because a clone that is built anywhere else must show the same links. The file only exists while
/// the site has a dead link with a copy.
public struct SavedLinksStore: Sendable {
    /// One dead link and its copy.
    public struct SavedLink: Codable, Sendable, Equatable {
        /// The link's own address, without a fragment, as the site's pages have it.
        public let url: String
        /// The copy's address at the Wayback Machine.
        public let savedURL: String
        /// The day the copy was made, `YYYY-MM-DD`. Visitors see its month.
        public let savedOn: String

        /// Memberwise.
        public init(url: String, savedURL: String, savedOn: String) {
            self.url = url
            self.savedURL = savedURL
            self.savedOn = savedOn
        }
    }

    /// The file. Not `private`: Swift 6.4 then fails to compile every file that uses this store's
    /// layout ("Global is external, but doesn't have external or weak linkage").
    struct Envelope: Codable, Sendable {
        var version = 1
        let links: [SavedLink]
    }

    /// The file's path in `Source/`.
    public static let relativePath = "saved-links.json"

    private let store: CodableFileStore<Envelope>
    private let fileManager: FileManager

    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - fileManager: Injectable for tests.
    public init(sourceDirectory: URL, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.store = .json(
            fileURL: sourceDirectory.appendingPathComponent(Self.relativePath), fileManager: fileManager,
            outputFormatting: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// The saved links. Empty without a file, and for one that can't be read.
    public func load() -> [SavedLink] {
        store.loadOrDefault(Envelope(links: [])).links
    }

    /// Writes `links`, sorted by address, or removes the file when there are none.
    ///
    /// - Returns: Whether anything changed, so that the caller has something to commit.
    @discardableResult
    public func save(_ links: [SavedLink]) throws -> Bool {
        let sorted = links.sorted { $0.url < $1.url }
        if sorted.isEmpty {
            guard store.exists() else { return false }
            try fileManager.removeItem(at: store.url)
            return true
        }
        guard sorted != load() else { return false }
        try store.saveIntoExistingDirectory(Envelope(links: sorted), fileManager: fileManager)
        return true
    }
}
