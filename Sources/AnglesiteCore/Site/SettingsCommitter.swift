import Foundation
import Synchronization

/// Commits the site files the app saved a change to, so the next publish includes it.
///
/// Publish builds only committed work (#2255). A change the app wrote to `Source/` without a
/// commit showed in the preview and was missing from the live site, with nothing to say so
/// (#2630, #2679). Each writer of settings, design, copy, code or media files commits its own files
/// here, right after it saves them.
///
/// Commits asked for here run one at a time in each site, in the order they were asked for: a switch
/// flipped twice makes two quick changes to one file. The commits themselves take turns with the
/// app's other ones that stage certain files, in `SiteHistoryQueue`. A backup and a sync between
/// Macs don't: they commit every change in the site, so they can't leave one of its files out.
///
/// A commit that is asked for keeps macOS from ending the app until it is made, and quitting waits for
/// it (``allSettled()``): the file is saved already, so nothing would ask for the commit again.
///
/// Like every in-app commit this is best effort. The change is already saved, so a commit that
/// fails is logged and reported nowhere else; the next one that includes the file picks it up.
@MainActor
public final class SettingsCommitter {
    /// Stages and commits `relPaths` (relative to `projectRoot`) together. Returns the new
    /// commit's hash, or `nil` when it made none.
    public typealias Commit = @Sendable (_ projectRoot: URL, _ relPaths: [String], _ message: String) async -> String?

    private let sourceDirectory: URL
    private let commit: Commit?
    private let logCenter: LogCenter
    /// The last commit asked for in each site, by `Source/` path; each one waits for the one before.
    nonisolated private static let last = Mutex<[String: Task<Void, Never>]>([:])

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
        Self.enqueue(relPaths, in: sourceDirectory, message: message, commit: commit, logCenter: logCenter)
    }

    /// Returns once every commit asked for so far in this site has ended.
    public func settled() async { await Self.settled(in: sourceDirectory) }

    /// Returns once every commit asked for so far in the site at `sourceDirectory` has ended.
    ///
    /// - Parameter sourceDirectory: The site's `Source/` directory.
    nonisolated public static func settled(in sourceDirectory: URL) async {
        let task = last.withLock { $0[SiteHistoryQueue.key(sourceDirectory)] }
        await task?.value
    }

    /// Returns once every commit asked for so far has ended, in every site. For quitting the app.
    nonisolated public static func allSettled() async {
        for task in last.withLock({ Array($0.values) }) { await task.value }
    }

    /// One commit, for a writer that makes a single change and keeps no committer.
    nonisolated public static func run(
        _ relPaths: [String], in sourceDirectory: URL, message: String, commit: Commit? = nil,
        logCenter: LogCenter = .shared
    ) async {
        await enqueue(relPaths, in: sourceDirectory, message: message, commit: commit, logCenter: logCenter).value
    }

    /// Commits a file that an editor saved, on its own.
    ///
    /// - Parameters:
    ///   - file: The saved file. One outside `sourceDirectory` isn't part of the site, and is left alone.
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - suddenTermination: What keeps macOS from ending the app before the commit is made.
    ///     Injectable for tests.
    ///   - commit: Injectable for tests, as in ``init(sourceDirectory:commit:logCenter:)``.
    /// - Returns: The work.
    @discardableResult
    nonisolated public static func commitEditedFile(
        _ file: URL, in sourceDirectory: URL, suddenTermination: SuddenTerminationController = .shared,
        commit: Commit? = nil
    ) -> Task<Void, Never> {
        let root = sourceDirectory.standardizedFileURL.pathComponents
        let path = file.standardizedFileURL.pathComponents
        guard path.count > root.count, path.starts(with: root) else { return Task {} }
        let relPath = path.dropFirst(root.count).joined(separator: "/")
        return enqueue(
            [relPath], in: sourceDirectory, message: "anglesite: edit \(relPath)", commit: commit, logCenter: .shared,
            suddenTermination: suddenTermination)
    }

    /// Commits the files a design change wrote, if it wrote any. A change that failed commits
    /// nothing, even when it wrote some files first: a publish then keeps the old design whole.
    ///
    /// - Parameters:
    ///   - result: What ``DesignApplyService`` answered.
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - commit: Injectable for tests, as in ``init(sourceDirectory:commit:logCenter:)``.
    /// - Returns: The work; a caller that registers an undo step or ends a request waits for it.
    @discardableResult
    nonisolated public static func commitDesign(
        _ result: Result<AppliedDesign, DesignApplyError>, in sourceDirectory: URL, commit: Commit? = nil
    ) -> Task<Void, Never> {
        guard case .success(let applied) = result else { return Task {} }
        return commitChanged(applied.writtenFiles, in: sourceDirectory, message: "anglesite: update design", commit: commit)
    }

    /// Commits files that a change wrote or removed. The removed ones go in a commit of their own,
    /// because one that was never committed has nothing to record, and must not hold back the rest.
    ///
    /// - Parameters:
    ///   - relPaths: The changed files, relative to `sourceDirectory`. Commits nothing when empty.
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - message: The message of each commit.
    ///   - commit: Injectable for tests, as in ``init(sourceDirectory:commit:logCenter:)``.
    ///   - logCenter: Where a commit that fails is logged.
    /// - Returns: The work.
    @discardableResult
    nonisolated public static func commitChanged(
        _ relPaths: [String], in sourceDirectory: URL, message: String, commit: Commit? = nil,
        logCenter: LogCenter = .shared
    ) -> Task<Void, Never> {
        let written = relPaths.filter {
            FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path)
        }
        let removed = relPaths.filter { !written.contains($0) }
        var task = Task<Void, Never> {}
        if !written.isEmpty {
            task = enqueue(written, in: sourceDirectory, message: message, commit: commit, logCenter: logCenter)
        }
        if !removed.isEmpty {
            task = enqueue(
                removed, in: sourceDirectory, message: message, commit: commit, logCenter: logCenter, removed: true)
        }
        return task
    }

    /// - Parameter removed: Whether the files are gone from disk. When the site's history has none of
    ///   them there is nothing to record, so a commit that isn't made is normal and isn't logged.
    nonisolated private static func enqueue(
        _ relPaths: [String], in sourceDirectory: URL, message: String, commit: Commit?, logCenter: LogCenter,
        removed: Bool = false, suddenTermination: SuddenTerminationController = .shared
    ) -> Task<Void, Never> {
        // Resolved here, not as a default argument (#1990).
        let commit = commit ?? NativeContentOperations.processGitCommitPaths
        // Taken before this returns: the caller drops its own as soon as its file is saved.
        let lease = suddenTermination.acquire()
        return last.withLock { last in
            let previous = last[SiteHistoryQueue.key(sourceDirectory)]
            let task = Task {
                defer { lease.release() }
                await previous?.value
                var hasWork = !removed
                for path in relPaths where !hasWork {
                    hasWork = await InboxSubmissionCommitter.isTracked(sourceDirectory, path)
                }
                guard await commit(sourceDirectory, relPaths, message) == nil, hasWork else { return }
                await logCenter.append(
                    source: "settings", stream: .stderr,
                    text: "\(relPaths.joined(separator: ", ")) wasn't added to the site's history, so the next publish may leave this change out (\(message))")
            }
            last[SiteHistoryQueue.key(sourceDirectory)] = task
            return task
        }
    }
}
