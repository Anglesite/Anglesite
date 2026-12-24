import Foundation

/// Commits relative paths written by this issue's migration steps (script-file sync's create/
/// refresh/divergence-resolve, and `SecurityTxtMigrationApplier`) to the site's `Source/` git
/// repo, and retries a commit that didn't happen last time (design doc "Resumability without a
/// transaction log").
///
/// `touchedPaths` is only what gets `git add`-ed, not necessarily all of what gets committed:
/// `InboxSubmissionCommitter.processGitCommitBatch` isn't strictly path-scoped on Darwin — it
/// stages the named paths but ultimately commits whatever the index has staged. If the owner's
/// `Source/` repo already has unrelated changes staged through an external tool (VS Code, a bare
/// `git add`) at the moment a site opens, those would be swept into this migration commit too.
public enum ExistingSiteMigrationCommitter {
    /// The message of the commit that ``saveOwnText(of:sourceDirectory:gitCommitBatch:)`` makes.
    static let ownTextMessage = "chore: keep the site's own version of files that Anglesite replaces"

    /// Commits what `paths` hold now, where the site's history doesn't have it yet, so that the
    /// owner can get it back after the app puts its own copy there (#2642). Returns the paths that
    /// couldn't be committed. A site with no readable history has nothing to commit to, and none
    /// are returned for it.
    static func saveOwnText(
        of paths: [String], sourceDirectory: URL,
        gitCommitBatch: @Sendable (URL, [String], String) async -> String?
    ) async -> [String] {
        guard !paths.isEmpty, let uncommitted = await uncommittedPaths(sourceDirectory) else { return [] }
        let unsaved = paths.filter { path in
            uncommitted.contains { $0 == path || ($0.hasSuffix("/") && path.hasPrefix($0)) }
                && FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent(path).path)
        }
        guard !unsaved.isEmpty else { return [] }
        return await gitCommitBatch(sourceDirectory, unsaved, ownTextMessage) == nil ? unsaved : []
    }

    /// The paths that `git status` lists for the site: changed, or not in its history. A folder
    /// that is new as a whole can be one path, with `/` at its end. `nil` when there is no
    /// repository, or it can't be read.
    @Sendable static func uncommittedPaths(_ projectRoot: URL) async -> [String]? {
        guard let result = try? await BackupCommand.defaultRunner(projectRoot, ["status", "--porcelain"]),
              result.exitCode == 0
        else { return nil }
        // Two letters and a space, then the path.
        return result.stdout.split(separator: "\n").map { String($0.dropFirst(3)) }
    }

    /// Commits `touchedPaths` **plus** whatever `Config/existing-site-migration-pending-commit.json`
    /// already lists, deduplicated and filtered to paths that actually exist on disk **or** that
    /// the repo still tracks — a path a failed write never produced would abort the whole batch
    /// commit in `InboxSubmissionCommitter.processGitCommitBatch`, since a failed `git add` on a
    /// missing untracked path fails the entire call; a tracked path that a migration deliberately
    /// removed, such as `DeployStateRelocation`'s `Source/wrangler.toml` (#1960), is kept so its
    /// removal is committed too — via `gitCommitBatch`. Records the merged paths as pending
    /// *before* attempting the commit and clears the record only on success, so a crash between
    /// "files written" and "commit succeeded" leaves a durable retry list.
    ///
    /// The merge matters because this record has more than one writer (site-open migration and,
    /// since #1958, the deploy-time app-owned-scripts gate): without it, a still-unretried pending
    /// path from one flow's earlier failed commit would be silently overwritten — and therefore
    /// permanently forgotten by `retryPendingCommit` — by whichever flow calls `commit` next,
    /// even though its files are still sitting uncommitted in the working tree. Folding the old
    /// record into this attempt instead means either both sets land together (success clears both
    /// as committed) or the merged record survives failure intact, so nothing already pending is
    /// ever lost to a second writer's success or failure.
    ///
    /// An `.env.schema` that holds a value is left out, and out of the record too (#2374).
    ///
    /// Returns `true` when there was nothing to commit, or the commit succeeded; `false` only when
    /// there was something to commit and it failed.
    @discardableResult
    public static func commit(
        touchedPaths: [String],
        sourceDirectory: URL,
        configDirectory: URL,
        message: String,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil,
        isTracked: (@Sendable (URL, String) async -> Bool)? = nil
    ) async -> Bool {
        // #1990: an async closure parameter must not default to a function reference — Swift 6.3.3
        // (CI's Xcode 26.6) re-emits the synthesized default-argument closure in every client
        // module with a different context size and the linker mixes the copies, so the task
        // allocator aborts. Optional parameter, resolved here, is the safe shape.
        let gitCommitBatch = gitCommitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        let isTracked = isTracked ?? InboxSubmissionCommitter.isTracked
        let alreadyPending = ExistingSiteMigrationPendingCommit.load(from: configDirectory).pendingPaths
        var paths: [String] = []
        for path in Set(touchedPaths).union(alreadyPending).sorted() {
            let existsOnDisk = FileManager.default.fileExists(
                atPath: sourceDirectory.appendingPathComponent(path).path)
            if existsOnDisk {
                // #2374: a retry commits the file as it is now, and a value may have been typed
                // into the schema since the app wrote it. The safety check reports that one.
                if path == EnvSchemaFile.path,
                   !EnvSchemaFile.isCommittable(path, sourceDirectory: sourceDirectory) { continue }
                paths.append(path)
                continue
            }
            let tracked = await isTracked(sourceDirectory, path)
            if tracked {
                paths.append(path)
            }
        }
        guard !paths.isEmpty else {
            try? ExistingSiteMigrationPendingCommit().save(to: configDirectory)
            return true
        }

        try? ExistingSiteMigrationPendingCommit(pendingPaths: paths).save(to: configDirectory)
        guard await gitCommitBatch(sourceDirectory, paths, message) != nil else { return false }
        try? ExistingSiteMigrationPendingCommit().save(to: configDirectory)
        return true
    }

    /// Retries committing whatever's left in `Config/existing-site-migration-pending-commit.json`
    /// from a prior interrupted or failed run. A no-op when the list is empty (the common case,
    /// every site-open). Callers should run this *before* checking for new migration work, so a
    /// stale pending commit doesn't sit alongside a fresh one from the same pass.
    @discardableResult
    public static func retryPendingCommit(
        sourceDirectory: URL,
        configDirectory: URL,
        message: String,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil,
        isTracked: (@Sendable (URL, String) async -> Bool)? = nil
    ) async -> Bool {
        let pending = ExistingSiteMigrationPendingCommit.load(from: configDirectory)
        guard !pending.pendingPaths.isEmpty else { return true }
        return await commit(
            touchedPaths: pending.pendingPaths,
            sourceDirectory: sourceDirectory,
            configDirectory: configDirectory,
            message: message,
            gitCommitBatch: gitCommitBatch,
            isTracked: isTracked
        )
    }
}
