import Foundation
import Observation

/// The state behind Website ▸ Keep Old Mastodon Posts… (#2693): the owner chooses the archive file
/// of an old account, sees what is in it, and adds the public posts to the site.
@MainActor
@Observable
public final class OldPostsModel {
    /// What the sheet shows.
    public enum Step: Equatable, Sendable {
        /// Ask for the archive.
        case start
        case reading
        /// Show what was found, before anything is added.
        case review(Summary)
        case adding
        case removing
        /// The posts are in the site. The next publish puts them online.
        case added(OldPostsRecord)
    }

    /// What is in the chosen archive.
    public struct Summary: Equatable, Sendable {
        /// The account's name on its server, with `@` before it.
        public let name: String
        /// The host of its posts' addresses.
        public let host: String
        /// The posts that will be added.
        public let posts: Int
        /// The pictures, videos and sounds that go with the posts.
        public let media: Int
        /// The size of those together, in bytes.
        public let mediaBytes: Int
        /// Files that the site can't have: too large to publish, not in the archive, or of a kind
        /// that browsers don't show.
        public let missingMedia: Int
        /// Posts left out because not everyone could see them.
        public let privatePosts: Int
        /// Public posts that Anglesite couldn't read.
        public let unreadablePosts: Int
        /// Public posts that the check before a publish would stop at: they have something like a
        /// phone number, an ID number or a password in them. They are left out.
        public let stoppedPosts: Int
    }

    /// What went wrong. The app words each one for the owner; `detail` is for Show Details only.
    public enum Failure: Equatable, Sendable {
        case notAnArchive
        /// The download is damaged, or stopped early.
        case unreadable
        /// The file is too large to read packed. The owner can unpack it.
        case tooLarge
        case noPublicPosts
        /// The site has the posts of this other account (`@name`) of the same server.
        case anotherAccount(String)
        case tooManyPosts
        case notAdded(detail: String)
        case notRemoved(detail: String)
    }

    public private(set) var step: Step = .start
    public private(set) var failure: Failure?
    /// The accounts whose posts the site has already.
    public private(set) var accounts: [OldPostsRecord] = []
    /// The site's address, for the address of the posts. `nil` before the first publish.
    public private(set) var siteAddress: URL?
    /// Whether the model is attached to an open site.
    public private(set) var isConfigured = false
    /// Bound to the sheet.
    public var isPresented = false

    @ObservationIgnored private var store: OldPostsStore?
    @ObservationIgnored private var archive: MastodonArchive?
    @ObservationIgnored private var work: Task<Void, Never>?
    private let commit: OldPostsStore.Commit

    public convenience init() {
        self.init(commit: NativeContentOperations.processGitCommitPaths)
    }

    init(commit: @escaping OldPostsStore.Commit) {
        self.commit = commit
    }

    /// Attaches the model to the open site.
    ///
    /// - Parameter sourceDirectory: The site's `Source/` directory.
    public func configure(sourceDirectory: URL) {
        stop()
        store = OldPostsStore(sourceDirectory: sourceDirectory, commit: commit)
        isConfigured = true
        isPresented = false
        failure = nil
        step = .start
        refresh()
    }

    /// Stops the work and lets go of the archive, as when the window closes.
    public func stop() {
        work?.cancel()
        archive = nil
    }

    /// Shows the sheet. Work that is under way, and what it found, stay as they are.
    public func open() {
        if case .added = step { startOver() } else { refresh() }
        isPresented = true
    }

    /// Goes back to the first step. Posts that are in the site stay there.
    public func startOver() {
        guard !isChangingSite else { return }
        stop()
        failure = nil
        step = .start
        refresh()
    }

    private var isChangingSite: Bool { step == .adding || step == .removing }

    private func refresh() {
        guard let store else { return }
        accounts = store.accounts()
        siteAddress = DeployCoordinator.resolveSiteURL(siteDirectory: store.sourceDirectory).flatMap(URL.init(string:))
    }

    /// The live address of an account's posts, once the site has an address.
    public func address(of account: OldPostsRecord) -> URL? {
        siteAddress.flatMap { URL(string: "/\(account.path)", relativeTo: $0)?.absoluteURL }
    }

    /// Reads the archive at `url`. Nothing in the site changes.
    ///
    /// - Parameters:
    ///   - url: The ZIP file, or the folder it unpacks to.
    ///   - release: Ends the app's access to it. It runs when the model is done with the archive.
    public func choose(_ url: URL, release: @escaping @Sendable () -> Void = {}) {
        guard !isChangingSite else { return release() }
        stop()
        failure = nil
        step = .reading
        work = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(MastodonArchive, Summary), any Error> in
                Result {
                    let archive = try MastodonArchive(files: ArchiveFiles(at: url, release: release))
                    return (archive, Summary(archive))
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let (archive, summary)):
                self.archive = archive
                step = .review(summary)
            case .failure(let error):
                failure = Failure(error)
                step = .start
            }
        }
    }

    /// The owner chose something that the app couldn't open.
    ///
    /// - Parameter detail: What the system said about it.
    public func couldNotOpen(detail: String) {
        failure = .notAdded(detail: detail)
    }

    /// Adds the posts to the site.
    public func add() {
        guard case .review(let summary) = step, summary.posts > 0, let archive, let store else { return }
        failure = nil
        step = .adding
        work = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<OldPostsRecord, any Error> in
                do { return .success(try await store.add(archive)) } catch { return .failure(error) }
            }.value
            // The posts are added also when the window closed meanwhile, but nobody is told here.
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let record):
                self.archive = nil
                step = .added(record)
            case .failure(let error):
                failure = Failure(error)
                step = .review(summary)
            }
            refresh()
        }
    }

    /// Takes the posts of `account` out of the site. The next publish takes them offline.
    public func remove(_ account: OldPostsRecord) {
        guard step == .start, let store else { return }
        failure = nil
        step = .removing
        work = Task { [weak self] in
            let failed = await Task.detached(priority: .userInitiated) { () -> (any Error)? in
                do { try await store.remove(account) } catch { return error }
                return nil
            }.value
            guard let self, !Task.isCancelled else { return }
            failure = failed.map { .notRemoved(detail: "\($0)") }
            step = .start
            refresh()
        }
    }

    /// Waits for the running step, for tests.
    func settled() async { await work?.value }
}

private extension OldPostsModel.Failure {
    init(_ error: any Error) {
        self = switch error {
        case MastodonArchive.Failure.notAnArchive: .notAnArchive
        case MastodonArchive.Failure.noPublicPosts: .noPublicPosts
        case ArchiveFiles.Failure.unreadable: .unreadable
        case ArchiveFiles.Failure.tooLarge: .tooLarge
        case OldPostsStore.Failure.anotherAccount(let name): .anotherAccount(name)
        case OldPostsStore.Failure.tooManyFiles: .tooManyPosts
        default: .notAdded(detail: "\(error)")
        }
    }
}

private extension OldPostsModel.Summary {
    init(_ archive: MastodonArchive) {
        let pages = OldPostsPages(archive)
        let copies = pages.copies().filter { $0.to.hasPrefix("media/") }
        self.init(
            name: "@\(archive.account.username)", host: archive.account.host, posts: pages.posts.count,
            media: copies.count, mediaBytes: copies.reduce(0) { $0 + (archive.files.size(of: $1.from) ?? 0) },
            missingMedia: pages.posts.reduce(0) { $0 + $1.media.count } - copies.count,
            privatePosts: archive.privatePosts, unreadablePosts: archive.unreadablePosts,
            stoppedPosts: archive.posts.count - pages.posts.count)
    }
}
