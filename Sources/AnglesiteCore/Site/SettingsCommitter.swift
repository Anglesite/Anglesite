import Foundation

/// Commits the site files a settings change was saved to, so the next publish includes it.
///
/// Publish builds only committed work (#2255). A setting the app wrote to `Source/` without a
/// commit showed in the preview and was missing from the live site, with nothing to say so
/// (#2630). Each settings writer commits its own files here, right after it saves them.
///
/// Commits run one at a time, in the order they were asked for: a switch flipped twice makes two
/// quick changes to one file, and two commits at once can fail on the repository's lock.
///
/// Like every in-app commit this is best effort. The setting is already saved, so a commit that
/// fails is logged and reported nowhere else; the next one that includes the file picks it up.
@MainActor
public final class SettingsCommitter {
    /// Stages and commits `relPaths` (relative to `projectRoot`) together. Returns the new
    /// commit's hash, or `nil` when it made none.
    public typealias Commit = @Sendable (_ projectRoot: URL, _ relPaths: [String], _ message: String) async -> String?

    private let sourceDirectory: URL
    private let commit: Commit?
    private let logCenter: LogCenter
    private var last: Task<Void, Never>?

    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - commit: Injectable for tests; the default is `NativeContentOperations.processGitCommitPaths`.
    ///   - logCenter: Where a commit that fails is logged.
    public init(sourceDirectory: URL, commit: Commit? = nil, logCenter: LogCenter = .shared) {
        self.sourceDirectory = sourceDirectory
        self.commit = commit
        self.logCenter = logCenter
    }

    /// Commits `relPaths` in one commit, after any commit already asked for.
    ///
    /// - Returns: The work, for a caller that must have it done first, such as one about to publish.
    @discardableResult
    public func callAsFunction(_ relPaths: [String], _ message: String) -> Task<Void, Never> {
        let previous = last
        let task = Task { [sourceDirectory, commit, logCenter] in
            await previous?.value
            await Self.run(relPaths, in: sourceDirectory, message: message, commit: commit, logCenter: logCenter)
        }
        last = task
        return task
    }

    /// Returns once every commit asked for so far has ended.
    public func settled() async { await last?.value }

    /// One commit, for a writer that makes a single change and keeps no committer.
    nonisolated public static func run(
        _ relPaths: [String], in sourceDirectory: URL, message: String, commit: Commit? = nil,
        logCenter: LogCenter = .shared
    ) async {
        // Resolved here, not as a default argument (#1990).
        let commit = commit ?? NativeContentOperations.processGitCommitPaths
        guard await commit(sourceDirectory, relPaths, message) == nil else { return }
        await logCenter.append(
            source: "settings", stream: .stderr,
            text: "\(relPaths.joined(separator: ", ")) wasn't added to the site's history, so the next publish may leave this change out (\(message))")
    }
}
