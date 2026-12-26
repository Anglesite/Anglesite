import Foundation

/// What the app knows about each link of a site to another site (#2807), in
/// `Config/link-archive.json`: whether the Internet Archive was asked to save it, what the weekly
/// checks found, and the copy that visitors get. App-owned, so never in `Source/`; losing the file
/// only starts the work again.
struct LinkArchiveState: Codable, Sendable, Equatable {
    /// One link.
    struct Link: Codable, Sendable, Equatable {
        let url: String
        /// The day of the earliest post that has it, or of the publish that first showed it: which
        /// copy a visitor should get.
        var day: String
        /// When the archive had a recent copy or made one.
        var savedAt: Date?
        /// How many times the archive couldn't save the page, and when it last tried.
        var failedSaves = 0
        var lastSaveAttempt: Date?
        var lastCheck: Date?
        /// How many checks in a row found the page gone.
        var goneChecks = 0
        /// The copy that visitors get, while the page is gone.
        var copy: WebArchiveCopy?

        init(url: String, day: String) {
            self.url = url
            self.day = day
        }
    }

    /// Those of the newest posts first, which is the order in which they are saved.
    var links: [Link] = []
    /// No request to the archive before this time, after it turned one down.
    var archiveRestsUntil: Date?

    /// The links after a publish: new ones are added, ones that no page has any more go, and the
    /// others keep what is known about them.
    mutating func update(from published: OutboundLinks, today: String) {
        let known = Dictionary(links.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        links = published.links.map { link in
            var state = known[link.url] ?? Link(url: link.url, day: today)
            if let day = link.published { state.day = day }
            return state
        }
    }

    static let filename = "link-archive.json"

    private static func store(in configDirectory: URL) -> CodableFileStore<LinkArchiveState> {
        .json(fileURL: configDirectory.appendingPathComponent(filename), outputFormatting: [])
    }

    static func load(from configDirectory: URL) -> LinkArchiveState {
        store(in: configDirectory).loadOrDefault(LinkArchiveState())
    }

    func save(to configDirectory: URL) throws {
        try Self.store(in: configDirectory).saveIntoExistingDirectory(self)
    }
}
