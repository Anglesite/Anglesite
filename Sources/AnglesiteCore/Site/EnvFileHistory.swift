import Foundation
#if canImport(Darwin)
import Clibgit2
import SwiftGit2
#endif

/// Finds environment files (`.env`, `.env.*`) that a push would send in **history**, not in the
/// current files (#2350; owner decisions 2026-12-08). "Remove It" (#2306) and the source scan only
/// see the committed tip, so a file removed there can still be in earlier commits, and a backup or
/// "Publish to GitHub" pushes those commits too.
///
/// Only commits the remote doesn't have are read: everything reachable from `HEAD` and not from
/// any remote-tracking ref (`refs/remotes/*`). What is already on a remote is already out, and a
/// site never pushed reads its whole history. A stale remote-tracking ref only makes the range
/// larger, never smaller. In each such commit, a path counts when the commit adds or changes it
/// (against each parent; every path of a root commit). A path still in `HEAD` is left out: the
/// source scan already reports it, with its own repair.
///
/// The values in the files are never read.
public enum EnvFileHistory {
    /// The scan's dotenv rule (`isDotenvFile` in `pre-deploy-check.ts`), on the last path segment.
    public static func isEnvFile(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return name == ".env" || name.hasPrefix(".env.")
    }

    /// The env files the unpushed commits add or change and `HEAD` no longer has, sorted; `[]`
    /// when there are none or there is no commit yet. `nil` when the repository can't be read —
    /// the gate treats that as "couldn't check", never as a pass.
    public typealias Check = @Sendable (_ sourceDirectory: URL) async -> [String]?

    #if canImport(Darwin)
    public static let live: Check = { root in await libgit2UnpushedEnvFiles(root) }

    static func libgit2UnpushedEnvFiles(_ root: URL) async -> [String]? {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(root) else { return nil }
        guard case .success = repo.HEAD() else { return [] }  // no commit yet

        var walk: OpaquePointer?
        guard git_revwalk_new(&walk, repo.pointer) == GIT_OK.rawValue, let walk else { return nil }
        defer { git_revwalk_free(walk) }
        guard git_revwalk_push_head(walk) == GIT_OK.rawValue,
              git_revwalk_hide_glob(walk, "refs/remotes/*") == GIT_OK.rawValue
        else { return nil }

        var found = Set<String>()
        var oid = git_oid()
        while git_revwalk_next(&oid, walk) == GIT_OK.rawValue {
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, repo.pointer, &oid) == GIT_OK.rawValue, let commit else { return nil }
            defer { git_commit_free(commit) }
            var tree: OpaquePointer?
            guard git_commit_tree(&tree, commit) == GIT_OK.rawValue, let tree else { return nil }
            defer { git_tree_free(tree) }

            let parentCount = git_commit_parentcount(commit)
            if parentCount == 0 {
                guard let paths = changedPaths(repo: repo, from: nil, to: tree) else { return nil }
                found.formUnion(paths.filter(isEnvFile))
            }
            for index in 0..<parentCount {
                var parent: OpaquePointer?
                guard git_commit_parent(&parent, commit, index) == GIT_OK.rawValue, let parent else { return nil }
                defer { git_commit_free(parent) }
                var parentTree: OpaquePointer?
                guard git_commit_tree(&parentTree, parent) == GIT_OK.rawValue, let parentTree else { return nil }
                defer { git_tree_free(parentTree) }
                guard let paths = changedPaths(repo: repo, from: parentTree, to: tree) else { return nil }
                found.formUnion(paths.filter(isEnvFile))
            }
        }
        return found.filter { !repo.headHasEntry(atPath: $0) }.sorted()
    }

    /// Paths `to` adds or changes against `from` (`nil`: the empty tree).
    private static func changedPaths(repo: Repository, from: OpaquePointer?, to: OpaquePointer) -> [String]? {
        var diff: OpaquePointer?
        guard git_diff_tree_to_tree(&diff, repo.pointer, from, to, nil) == GIT_OK.rawValue, let diff else { return nil }
        defer { git_diff_free(diff) }
        var paths: [String] = []
        for index in 0..<git_diff_num_deltas(diff) {
            guard let delta = git_diff_get_delta(diff, index) else { continue }
            let status = delta.pointee.status
            guard status == GIT_DELTA_ADDED || status == GIT_DELTA_MODIFIED || status == GIT_DELTA_RENAMED
                || status == GIT_DELTA_COPIED || status == GIT_DELTA_TYPECHANGE,
                  let path = delta.pointee.new_file.path
            else { continue }
            paths.append(String(cString: path))
        }
        return paths
    }
    #else
    public static let live: Check = { root in await subprocessUnpushedEnvFiles(root) }

    // Off-Darwin there's no App Sandbox, so plain subprocess git, as `InboxSubmissionCommitter` does.
    static func subprocessUnpushedEnvFiles(_ root: URL) async -> [String]? {
        func git(_ args: [String]) async -> ProcessSupervisor.RunResult? {
            let result = try? await ProcessSupervisor.shared.run(
                source: "git:safety-check", executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: args, currentDirectoryURL: root)
            guard let result, result.exitCode == 0 else { return nil }
            return result
        }
        guard await git(["rev-parse", "--git-dir"]) != nil else { return nil }
        guard await git(["rev-parse", "--verify", "--quiet", "HEAD"]) != nil else { return [] }
        guard let log = await git([
            "log", "HEAD", "--not", "--remotes", "--format=", "--name-only", "--diff-filter=ACMRT", "-m", "--no-renames",
        ]) else { return nil }
        var found: [String] = []
        for path in Set(log.stdout.split(whereSeparator: \.isNewline).map(String.init)) where isEnvFile(path) {
            if await git(["cat-file", "-e", "HEAD:\(path)"]) == nil { found.append(path) }
        }
        return found.sorted()
    }
    #endif
}
