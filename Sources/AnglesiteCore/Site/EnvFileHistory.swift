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
/// Only commits `origin` doesn't have are read: everything reachable from `HEAD` and not from
/// `origin`'s remote-tracking refs (`refs/remotes/origin/*`) — the remote a backup and a publish
/// push to. Other remotes (a template's `upstream`, say) don't count as sent. A site never pushed
/// reads its whole history. In each such commit, a path counts when the commit adds or changes it
/// (against each parent; every path of a root commit). A path still in `HEAD` is left out: the
/// source scan already reports it, with its own repair.
///
/// Known limit (#2350 review): the tracking refs are this Mac's last view of `origin`, read
/// without a fetch. A ref left from before `origin` was pointed elsewhere (`git remote set-url`,
/// or a repository deleted and created again under the same address) can hide commits the new
/// remote never had. Anglesite never changes `origin` itself; a fresh view needs the network
/// (follow-up #2389).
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

    /// Narrows each diff to candidate names (#2350 review). Both libgit2 and the git CLI match a
    /// pathspec `*` across `/`, so `*/.env` reaches any depth. ``isEnvFile`` stays the rule.
    static let pathspec = [".env", ".env.*", "*/.env", "*/.env.*"]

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
              git_revwalk_hide_glob(walk, "refs/remotes/origin/*") == GIT_OK.rawValue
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

    /// Paths `to` adds or changes against `from` (`nil`: the empty tree), limited to
    /// ``pathspec``; the caller still applies ``isEnvFile``.
    private static func changedPaths(repo: Repository, from: OpaquePointer?, to: OpaquePointer) -> [String]? {
        var diff: OpaquePointer?
        var options = git_diff_options()
        guard git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)) == GIT_OK.rawValue else { return nil }
        var patterns: [UnsafeMutablePointer<CChar>?] = pathspec.map { strdup($0) }
        defer { patterns.forEach { free($0) } }
        let result = patterns.withUnsafeMutableBufferPointer { buffer in
            options.pathspec = git_strarray(strings: buffer.baseAddress, count: buffer.count)
            return git_diff_tree_to_tree(&diff, repo.pointer, from, to, &options)
        }
        guard result == GIT_OK.rawValue, let diff else { return nil }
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

    // Off-Darwin there's no App Sandbox, so plain subprocess git, as `BackupCommand` does.
    static func subprocessUnpushedEnvFiles(_ root: URL) async -> [String]? {
        func git(_ args: [String]) async -> ProcessSupervisor.RunResult? {
            let result = try? await ProcessSupervisor.shared.run(
                source: "git:safety-check", executable: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["git"] + args, currentDirectoryURL: root)
            guard let result, result.exitCode == 0 else { return nil }
            return result
        }
        guard await git(["rev-parse", "--git-dir"]) != nil else { return nil }
        guard await git(["rev-parse", "--verify", "--quiet", "HEAD"]) != nil else { return [] }
        // `-z`: paths come NUL-separated and unquoted, so a non-ASCII path isn't `core.quotePath`-quoted.
        guard let log = await git([
            "log", "HEAD", "--not", "--remotes=origin", "--format=", "--name-only", "-z", "--diff-filter=ACMRT", "-m",
            "--no-renames", "--",
        ] + pathspec) else { return nil }
        var found: [String] = []
        let paths = log.stdout.split(separator: "\0").map { $0.trimmingCharacters(in: .newlines) }
        for path in Set(paths) where isEnvFile(path) {
            if await git(["cat-file", "-e", "HEAD:\(path)"]) == nil { found.append(path) }
        }
        return found.sorted()
    }
    #endif
}
