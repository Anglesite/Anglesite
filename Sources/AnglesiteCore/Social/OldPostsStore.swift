import Foundation

/// One old account whose posts are on the site (#2693): an entry of `Config/old-posts.json`.
public struct OldPostsRecord: Codable, Sendable, Equatable, Identifiable {
    /// The account's name on its server, without `@`.
    public let username: String
    /// The host of the old posts' addresses.
    public let host: String
    /// How many posts are on the site.
    public let posts: Int

    /// The host. The site keeps one account for each server.
    public var id: String { host }
    /// `@name@host`.
    public var handle: String { "@\(username)@\(host)" }
    /// Where the posts are, from the site's own address: no `/` first, one at the end.
    public var path: String { "\(OldPostsStore.directory)/\(host)/" }
}

/// Puts the pages for old posts in the site, and remembers which accounts have them (#2693).
struct OldPostsStore: Sendable {
    /// The folder in `Source/public/`. Each old server gets one of its own in it.
    static let directory = "old-posts"

    enum Failure: Error, Equatable {
        /// The site has the posts of someone else on the same server, and their pages would go.
        case anotherAccount(String)
        /// More files than Cloudflare publishes for one site on its free plan.
        case tooManyFiles
        case notCommitted
    }

    /// Commits paths of the site together, and returns `nil` when it couldn't.
    typealias Commit = @Sendable (_ projectRoot: URL, _ relPaths: [String], _ message: String) async -> String?

    /// Cloudflare's limit is 20,000. The rest is for the site itself.
    static let maximumFiles = 19_000

    let sourceDirectory: URL
    let configDirectory: URL
    var commit: Commit = NativeContentOperations.processGitCommitPaths

    private var records: CodableFileStore<[OldPostsRecord]> {
        .json(fileURL: configDirectory.appendingPathComponent("old-posts.json"))
    }

    /// The accounts whose pages are still in the site.
    func accounts() -> [OldPostsRecord] {
        ((try? records.load()) ?? []).filter { FileManager.default.fileExists(atPath: folder(of: $0.host).path) }
    }

    private func folder(of host: String) -> URL {
        sourceDirectory.appendingPathComponent("public/\(Self.directory)/\(host)", isDirectory: true)
    }

    /// Makes the pages for `archive` and adds them to the site's history. The posts of the same
    /// account from an earlier archive are replaced.
    /// - Throws: ``Failure``, or a file error. The site is then as it was, or has the pages but not
    ///   yet in its history.
    func add(_ archive: MastodonArchive) async throws -> OldPostsRecord {
        let account = archive.account
        let earlier = accounts()
        if let other = earlier.first(where: { $0.host == account.host && $0.username != account.username }) {
            throw Failure.anotherAccount(other.handle)
        }
        let pages = OldPostsPages(archive)
        let texts = pages.texts(), copies = pages.copies()
        guard texts.count + copies.count <= Self.maximumFiles else { throw Failure.tooManyFiles }

        let target = folder(of: account.host)
        let files = FileManager.default
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Made somewhere else first, so that a full disk leaves no half of an archive in the site.
        let scratch = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target.deletingLastPathComponent(), create: true)
        defer { try? files.removeItem(at: scratch) }
        let made = scratch.appendingPathComponent(account.host, isDirectory: true)
        for folder in ["page", "posts", "media"] {
            try files.createDirectory(at: made.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (path, text) in texts {
            try Data(text.utf8).write(to: made.appendingPathComponent(path))
        }
        for copy in copies {
            guard let data = try archive.files.contents(of: copy.from) else { throw ArchiveFiles.Failure.unreadable }
            try data.write(to: made.appendingPathComponent(copy.to))
        }
        if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
        try files.moveItem(at: made, to: target)

        let record = OldPostsRecord(username: account.username, host: account.host, posts: archive.posts.count)
        try records.save(earlier.filter { $0.host != record.host } + [record])
        // A folder: Git takes what is new in it, what changed, and what is gone.
        let path = "public/\(Self.directory)/\(account.host)"
        let message = "anglesite: keep the old posts of \(record.handle)"
        // An archive with the same posts makes the same files, and there is nothing to commit.
        guard await commit(sourceDirectory, [path], message) != nil || earlier.contains(record) else {
            throw Failure.notCommitted
        }
        return record
    }
}
