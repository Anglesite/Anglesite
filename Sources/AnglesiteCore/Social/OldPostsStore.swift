import Foundation

/// One old account whose posts are on the site (#2693): `account.json` in the folder of its pages.
///
/// It is with the pages, not in `Config/`, because a site that was cloned or imported again has no
/// `Config/`, and the posts are still someone's.
public struct OldPostsRecord: Codable, Sendable, Equatable, Identifiable {
    /// The account's name on its server, without `@`.
    public let username: String
    /// The host of the old posts' addresses.
    public let host: String
    /// How many posts are on the site.
    public let posts: Int
    /// The paths of the addresses that servers use for the posts, without the number, such as
    /// `/users/name/statuses/`. `nil` in a record from before #2693's second part.
    var postPaths: [String]?

    /// The host. The site keeps one account for each server.
    public var id: String { host }
    /// `@name`.
    public var name: String { "@\(username)" }
    /// Where the posts are, from the site's own address: no `/` first, one at the end.
    public var path: String { "\(OldPostsStore.directory)/\(host)/" }
}

/// Puts the pages for old posts in the site, and takes them out again (#2693).
struct OldPostsStore: Sendable {
    /// The folder in `Source/public/`. Each old server gets one of its own in it.
    static let directory = "old-posts"
    private static let recordName = "account.json"

    enum Failure: Error, Equatable {
        /// The site has the posts of someone else on the same server, and their pages would go.
        case anotherAccount(String)
        /// The folder for the pages has files that Anglesite didn't make.
        case folderInUse(String)
        /// More files than Cloudflare publishes for one site on its free plan.
        case tooManyFiles
        /// The check before a publish would stop at this page, and it isn't the page of one post.
        case stopsPublish(String)
        case notCommitted
    }

    /// Commits paths of the site together, and returns `nil` when it couldn't.
    typealias Commit = @Sendable (_ projectRoot: URL, _ relPaths: [String], _ message: String) async -> String?

    /// Cloudflare's limit is 20,000. The rest is for the site itself.
    static let maximumFiles = 19_000

    let sourceDirectory: URL
    var commit: Commit = NativeContentOperations.processGitCommitPaths

    /// The accounts whose pages are in the site.
    func accounts() -> [OldPostsRecord] {
        let hosts = (try? FileManager.default.contentsOfDirectory(
            atPath: sourceDirectory.appendingPathComponent("public/\(Self.directory)").path)) ?? []
        return hosts.sorted().compactMap(account(on:))
    }

    private func account(on host: String) -> OldPostsRecord? {
        guard let data = try? Data(contentsOf: folder(of: host).appendingPathComponent(Self.recordName)),
              let record = try? JSONDecoder().decode(OldPostsRecord.self, from: data), record.host == host
        else { return nil }
        return record
    }

    private func path(of host: String) -> String { "public/\(Self.directory)/\(host)" }
    private func folder(of host: String) -> URL {
        sourceDirectory.appendingPathComponent(path(of: host), isDirectory: true)
    }

    /// Makes the pages for `archive` and adds them to the site's history. The posts of the same
    /// account from an earlier archive are replaced.
    /// - Throws: ``Failure``, or a file error. The site is then as it was, or has the pages but not
    ///   yet in its history. Adding them again finishes that.
    func add(_ archive: MastodonArchive) async throws -> OldPostsRecord {
        let account = archive.account
        let target = folder(of: account.host)
        let files = FileManager.default
        let isThere = files.fileExists(atPath: target.path)
        if let other = self.account(on: account.host) {
            guard other.username == account.username else { throw Failure.anotherAccount(other.name) }
        } else if isThere, try !files.contentsOfDirectory(atPath: target.path).isEmpty {
            throw Failure.folderInUse(path(of: account.host))
        }
        let pages = OldPostsPages(archive)
        // One that `_redirects` can't hold, or that is the page's own address, is no use there.
        let paths = Set(pages.posts.map(\.serverPath)).filter {
            $0.wholeMatch(of: #/(/[A-Za-z0-9_.~-]+)+//#) != nil
        }
        let record = OldPostsRecord(
            username: account.username, host: account.host, posts: pages.posts.count, postPaths: paths.isEmpty ? nil : paths.sorted())
        var texts = pages.texts()
        let encoder = JSONEncoder()
        // The same archive makes the same file.
        encoder.outputFormatting = .sortedKeys
        texts[Self.recordName] = String(decoding: try encoder.encode(record), as: UTF8.self)
        let copies = pages.copies()
        guard texts.count + copies.count <= Self.maximumFiles else { throw Failure.tooManyFiles }
        if let stopped = texts.first(where: { OldPostCheck.stopsPublish($0.value) }) { throw Failure.stopsPublish(stopped.key) }

        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Made somewhere else first, so that a full disk leaves no half of an archive in the site.
        let scratch = try scratchDirectory()
        defer { try? files.removeItem(at: scratch) }
        let made = scratch.appendingPathComponent("new", isDirectory: true)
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
        let earlier = scratch.appendingPathComponent("earlier", isDirectory: true)
        if isThere { try files.moveItem(at: target, to: earlier) }
        do {
            try files.moveItem(at: made, to: target)
        } catch {
            if isThere { try files.moveItem(at: earlier, to: target) }
            throw error
        }
        try await save(account.host, message: "anglesite: keep the old posts of \(record.name) on \(record.host)")
        return record
    }

    /// Takes the pages of `account` out of the site. The site's history still has them.
    /// - Throws: ``Failure/notCommitted``, or a file error.
    func remove(_ account: OldPostsRecord) async throws {
        let target = folder(of: account.host)
        let files = FileManager.default
        let scratch = try scratchDirectory()
        defer { try? files.removeItem(at: scratch) }
        let earlier = scratch.appendingPathComponent("earlier", isDirectory: true)
        try files.moveItem(at: target, to: earlier)
        do {
            // Empty, so that Git finds the folder and sees that its files are gone.
            try files.createDirectory(at: target, withIntermediateDirectories: false)
            try await save(account.host, message: "anglesite: remove the old posts of \(account.name) on \(account.host)")
        } catch {
            try? files.removeItem(at: target)
            try files.moveItem(at: earlier, to: target)
            throw error
        }
        try? files.removeItem(at: target)
    }

    /// A new folder on the site's disk, so that a move from it or to it is one step.
    private func scratchDirectory() throws -> URL {
        try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: sourceDirectory.appendingPathComponent("public", isDirectory: true), create: true)
    }

    /// Commits the folder for `host`: what is new in it, what changed, and what is gone.
    private func save(_ host: String, message: String) async throws {
        let path = path(of: host)
        if await commit(sourceDirectory, [path], message) != nil { return }
        // No commit is right when the history has these files already, as for the same archive again.
        guard let uncommitted = await ExistingSiteMigrationCommitter.uncommittedPaths(sourceDirectory),
              !uncommitted.contains(where: { $0.hasPrefix(path + "/") || ($0.hasSuffix("/") && "\(path)/".hasPrefix($0)) })
        else { throw Failure.notCommitted }
    }
}
