import Foundation
#if canImport(Darwin)
import SwiftGit2
#endif

/// The app's commit of several files at once, which every feature that writes to a site's `Source/`
/// uses. In-process SwiftGit2 (libgit2) on Darwin, where `/usr/bin/git` cannot execute under App
/// Sandbox (#640), and subprocess git off-Darwin.
///
/// It is named for its first use, the messages from a site's form (#587). Those don't go in git any
/// more (`FormMessageStore`).
public enum InboxSubmissionCommitter {
    #if canImport(Darwin)
    /// Stages and commits multiple relative paths in one commit — the batched counterpart to
    /// `NativeContentOperations.processGitCommit`, which only ever commits a single path.
    /// Via SwiftGit2 (in-process libgit2, #640): `/usr/bin/git` cannot execute at all under App
    /// Sandbox. Same two behavioral caveats as `processGitCommit` (commits whatever is staged
    /// rather than a path-scoped commit; no shell hooks) — see its doc comment for why both are
    /// acceptable here.
    @Sendable public static func processGitCommitBatch(
        _ projectRoot: URL, _ relPaths: [String], _ message: String
    ) async -> String? {
        await SiteHistoryQueue.run(in: projectRoot) { () -> String? in
            SwiftGit2Bootstrap.ensureInitialized
            guard case .success(let repo) = Repository.at(projectRoot) else { return nil }
            // Resolved before anything is staged, so nothing else runs between staging and committing.
            let signature = await GitIdentity.signature(for: repo)
            for relPath in relPaths {
                // `add(path:)` is `git_index_add_all`, which leaves a deleted file's index entry in
                // place — a path that's gone from the working tree (a migration
                // removed it) is staged as a removal
                // instead, the way `git add <deleted-path>` records it.
                if FileManager.default.fileExists(atPath: projectRoot.appendingPathComponent(relPath).path) {
                    guard case .success = repo.add(path: relPath) else { return nil }
                } else {
                    guard case .success = repo.remove(path: relPath) else { return nil }
                }
            }
            guard case .success(let commit) = repo.commit(message: message, signature: signature) else { return nil }
            return commit.oid.description
        }
    }

    /// Whether `relPath` is tracked by the repo at `projectRoot` — specifically, whether the
    /// index still carries it even though the working tree no longer does (`git status`'s
    /// "deleted" state). `false` for an untracked path, or when `projectRoot` isn't a repo at
    /// all. `ExistingSiteMigrationCommitter` uses this to keep a deliberately removed tracked
    /// file in its batch so ``processGitCommitBatch(_:_:_:)`` commits the removal (#1960).
    @Sendable public static func isTracked(_ projectRoot: URL, _ relPath: String) async -> Bool {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(projectRoot),
              case .success(let entries) = repo.status(options: [])
        else { return false }
        return entries.contains { entry in
            (entry.status.contains(.workTreeDeleted) || entry.status.contains(.indexDeleted))
                && (entry.indexToWorkDir?.oldFile?.path == relPath || entry.headToIndex?.oldFile?.path == relPath)
        }
    }
    #else
    /// Stages and commits multiple relative paths in one commit — the batched counterpart to
    /// `NativeContentOperations.processGitCommit`, which only ever commits a single path.
    /// Off-Darwin there's no App Sandbox to route around, so plain subprocess git remains
    /// correct here rather than a gap to fill.
    @Sendable public static func processGitCommitBatch(
        _ projectRoot: URL, _ relPaths: [String], _ message: String
    ) async -> String? {
        await SiteHistoryQueue.run(in: projectRoot) { () -> String? in
            let git = URL(fileURLWithPath: "/usr/bin/git")
            func run(_ args: [String]) async -> ProcessSupervisor.RunResult? {
                let result = try? await ProcessSupervisor.shared.run(
                    source: "git:inbox", executable: git, arguments: args, currentDirectoryURL: projectRoot)
                guard let result, result.exitCode == 0 else { return nil }
                return result
            }
            guard await run(["rev-parse", "--git-dir"]) != nil,
                  await run(["add", "--"] + relPaths) != nil,
                  await run(["commit", "-m", message, "--"] + relPaths) != nil,
                  let head = await run(["rev-parse", "HEAD"])
            else { return nil }
            return head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Off-Darwin counterpart of the Darwin `isTracked` above: `git ls-files --error-unmatch`
    /// exits 0 only for a path the index knows.
    @Sendable public static func isTracked(_ projectRoot: URL, _ relPath: String) async -> Bool {
        let git = URL(fileURLWithPath: "/usr/bin/git")
        let result = try? await ProcessSupervisor.shared.run(
            source: "git:inbox", executable: git, arguments: ["ls-files", "--error-unmatch", "--", relPath],
            currentDirectoryURL: projectRoot)
        return result?.exitCode == 0
    }
    #endif
}
