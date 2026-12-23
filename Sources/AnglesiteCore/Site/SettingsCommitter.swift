import Foundation
import Synchronization

/// Commits the site files the app saved a change to, so the next publish includes it.
///
/// Publish builds only committed work (#2255). A change the app wrote to `Source/` without a
/// commit showed in the preview and was missing from the live site, with nothing to say so
/// (#2630, #2679). Each writer of settings, design, copy or media files commits its own files
/// here, right after it saves them.
///
/// Commits to one site run one at a time, in the order they were asked for, whichever part of the
/// app asks: a switch flipped twice makes two quick changes to one file, and two commits at once
/// can fail on the repository's lock or take in each other's files.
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
        let task = last.withLock { $0[key(sourceDirectory)] }
        await task?.value
    }

    /// One commit, for a writer that makes a single change and keeps no committer.
    nonisolated public static func run(
        _ relPaths: [String], in sourceDirectory: URL, message: String, commit: Commit? = nil,
        logCenter: LogCenter = .shared
    ) async {
        await enqueue(relPaths, in: sourceDirectory, message: message, commit: commit, logCenter: logCenter).value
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
    /// - Returns: The work.
    @discardableResult
    nonisolated public static func commitChanged(
        _ relPaths: [String], in sourceDirectory: URL, message: String, commit: Commit? = nil
    ) -> Task<Void, Never> {
        let written = relPaths.filter {
            FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path)
        }
        let removed = relPaths.filter { !written.contains($0) }
        var task = Task<Void, Never> {}
        if !written.isEmpty {
            task = enqueue(written, in: sourceDirectory, message: message, commit: commit, logCenter: .shared)
        }
        if !removed.isEmpty {
            task = enqueue(removed, in: sourceDirectory, message: message, commit: commit, logCenter: nil)
        }
        return task
    }

    /// - Parameter logCenter: Where a commit that fails is logged; `nil` when that can be normal.
    nonisolated private static func enqueue(
        _ relPaths: [String], in sourceDirectory: URL, message: String, commit: Commit?, logCenter: LogCenter?
    ) -> Task<Void, Never> {
        // Resolved here, not as a default argument (#1990).
        let commit = commit ?? NativeContentOperations.processGitCommitPaths
        return last.withLock { last in
            let previous = last[key(sourceDirectory)]
            let task = Task {
                await previous?.value
                guard await commit(sourceDirectory, relPaths, message) == nil else { return }
                await logCenter?.append(
                    source: "settings", stream: .stderr,
                    text: "\(relPaths.joined(separator: ", ")) wasn't added to the site's history, so the next publish may leave this change out (\(message))")
            }
            last[key(sourceDirectory)] = task
            return task
        }
    }

    nonisolated private static func key(_ sourceDirectory: URL) -> String { sourceDirectory.standardizedFileURL.path }
}
