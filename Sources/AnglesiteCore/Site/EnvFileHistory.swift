import Foundation
import Synchronization
#if canImport(Darwin)
import Clibgit2
import SwiftGit2
#endif

/// Finds environment files (`.env`, `.env.*`) that a push would send in **history**, not in the
/// current files (#2350; owner decisions 2026-12-08). "Remove It" (#2306) and the source scan only
/// see the committed tip, so a file removed there can still be in earlier commits, and a backup or
/// "Publish to GitHub" pushes those commits too.
///
/// Only commits `origin` has are left out: everything reachable from `HEAD` and not from a commit
/// `origin` advertises right now, read with a ref listing (`ls-remote`; no download) — the remote
/// a backup and a publish push to (#2389, owner decision 2026-12-08: ask GitHub). This Mac's
/// remote-tracking refs are not trusted: after `git remote set-url`, or a repository deleted and
/// made again at the same address, they can name commits the remote no longer has. An
/// advertised commit this Mac doesn't have can't be walked, so the commits below it count as
/// not sent — the range only grows, which can block but never lets a file out. Other remotes (a
/// template's `upstream`, say) don't count as sent. A site with no `origin` reads its whole
/// history. When `origin` can't be reached, the check stops (owner decision: fail closed). In each such commit, a path counts when the commit adds or changes it
/// (against each parent; every path of a root commit). A path still in `HEAD` is left out: the
/// source scan already reports it, with its own repair.
///
/// The values in the files are never read, but for one file: a site commits its `.env.schema`,
/// which lists names only (#2374, ``EnvSchemaFile``). It counts when a version one of those commits
/// adds or changes holds a value and `HEAD`'s version doesn't, or there is none in `HEAD`.
public enum EnvFileHistory {
    /// The scan's dotenv rule (`isDotenvFile` in `pre-deploy-check.ts`), on the last path segment.
    public static func isEnvFile(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return name == ".env" || name.hasPrefix(".env.")
    }

    /// What the check found. The gate treats anything but ``found(_:)`` as "couldn't check",
    /// never as a pass.
    public enum Outcome: Sendable, Equatable {
        /// The env files the unpushed commits add or change and `HEAD` no longer has, sorted;
        /// `[]` when there are none or there is no commit yet.
        case found([String])
        /// The repository can't be read.
        case unreadable
        /// `origin` couldn't be listed (offline, sign-in); `reason` is for the log.
        case unreachable(reason: String)
    }

    public typealias Check = @Sendable (_ sourceDirectory: URL) async -> Outcome

    /// The branch tips `origin` advertises now, or why they can't be read. `.tips([])` when
    /// there is no `origin` (nothing sent yet) or it has no branches. Only `refs/heads/*` is
    /// listed: Anglesite pushes only branches, and a smaller list can only grow the range.
    enum Tips: Sendable, Equatable {
        case tips([String])
        /// The repository's `origin` setting can't be read (a malformed URL, say).
        case unreadable
        case unreachable(String)
    }

    /// How long listing `origin` may take before the check stops (#2389 review). On the Mac,
    /// libgit2's own server timeouts (`SwiftGit2Bootstrap.serverTimeouts`, #2406) end a stalled
    /// call; this deadline still lets a cancelled backup return at once, and bounds a slow
    /// connection that keeps trickling. Only tests bind another value.
    @TaskLocal static var listTimeout: Duration = .seconds(30)

    /// `work`'s value, or `fallback` when `timeout` passes or the calling task is cancelled
    /// first. The work itself isn't stopped (a libgit2 call or a child git can't be interrupted
    /// from here); its late value is dropped.
    static func withDeadline<T: Sendable>(
        _ timeout: Duration, fallback: T, _ work: @escaping @Sendable () async -> T
    ) async -> T {
        let first = FirstValue<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                first.wait(continuation)
                let timer = Task {
                    try? await Task.sleep(for: timeout)
                    first.offer(fallback)
                }
                Task {
                    first.offer(await work())
                    timer.cancel()
                }
            }
        } onCancel: {
            first.offer(fallback)
        }
    }

    static func listTips(_ list: @escaping @Sendable () async -> Tips) async -> Tips {
        await withDeadline(listTimeout, fallback: .unreachable("timed out or cancelled listing origin"), list)
    }

    /// Narrows each diff to candidate names (#2350 review). Both libgit2 and the git CLI match a
    /// pathspec `*` across `/`, so `*/.env` reaches any depth. ``isEnvFile`` stays the rule.
    static let pathspec = [".env", ".env.*", "*/.env", "*/.env.*"]

    #if canImport(Darwin)
    public static let live: Check = { root in
        let listed = await listTips {
            let artifacts = await InProcessGit.artifactsSecret(in: root, scope: .read)
            return await InProcessGit.offPool {
                libgit2RemoteTips(root, tokenProvider: InProcessGit.defaultTokenProvider, artifacts: artifacts)
            }
        }
        switch listed {
        case .unreachable(let reason): return .unreachable(reason: reason)
        case .unreadable: return .unreadable
        case .tips(let tips):
            return await InProcessGit.offPool {
                libgit2UnpushedEnvFiles(root, hiding: tips).map(Outcome.found) ?? .unreadable
            }
        }
    }

    /// Lists `origin`'s branch tips (`git ls-remote --heads origin`), authenticating like a push.
    static func libgit2RemoteTips(
        _ root: URL, tokenProvider: InProcessGit.TokenProvider, artifacts: ArtifactsGitSecret? = nil
    ) -> Tips {
        SwiftGit2Bootstrap.ensureInitialized
        // An unreadable repository is reported by the walk.
        guard case .success(let repo) = Repository.at(root) else { return .tips([]) }
        var remote: OpaquePointer?
        let lookup = git_remote_lookup(&remote, repo.pointer, "origin")
        if lookup == GIT_ENOTFOUND.rawValue { return .tips([]) }
        // Not a network problem (a malformed `remote.origin.url`, say): "couldn't check", not "couldn't reach".
        guard lookup == GIT_OK.rawValue, let remote else { return .unreadable }
        defer { git_remote_free(remote) }
        let url = git_remote_url(remote).map { String(cString: $0) } ?? ""

        let credentials: Credentials
        switch InProcessGit.credentials(forRemoteURL: url, tokenProvider: tokenProvider, artifacts: artifacts) {
        case .success(let found): credentials = found
        case .failure(let failure): return .unreachable(failure.text)
        }
        let payload = ListPayload(credentials: credentials)
        return withExtendedLifetime(payload) {
            var callbacks = git_remote_callbacks()
            guard git_remote_init_callbacks(&callbacks, UInt32(GIT_REMOTE_CALLBACKS_VERSION)) == GIT_OK.rawValue else {
                return .unreachable("git_remote_init_callbacks failed")
            }
            callbacks.credentials = listCredentials
            callbacks.payload = Unmanaged.passUnretained(payload).toOpaque()
            let connected = git_remote_connect(remote, GIT_DIRECTION_FETCH, &callbacks, nil, nil)
            guard connected == GIT_OK.rawValue else {
                let message = lastError("git_remote_connect")
                if payload.attempts > ListPayload.maxAttempts {
                    return .unreachable(ArtifactsRemote(remoteURL: url) == nil
                        ? "authentication failed: your GitHub token may have expired or lack access to this repository"
                        : "authentication failed: Cloudflare didn't accept Anglesite's access to this repository")
                }
                return .unreachable(connected == GIT_TIMEOUT.rawValue ? "timed out: \(message)" : message)
            }
            defer { git_remote_disconnect(remote) }
            var heads: UnsafeMutablePointer<UnsafePointer<git_remote_head>?>?
            var count = 0
            guard git_remote_ls(&heads, &count, remote) == GIT_OK.rawValue else {
                return .unreachable(lastError("git_remote_ls"))
            }
            var tips = Set<String>()
            for index in 0..<count {
                guard let head = heads?[index], let name = head.pointee.name,
                      String(cString: name).hasPrefix("refs/heads/") else { continue }
                tips.insert(OID(head.pointee.oid).description)
            }
            return .tips(tips.sorted())
        }
    }

    private static func lastError(_ call: String) -> String {
        guard let last = git_error_last(), let text = last.pointee.message else { return "\(call) failed" }
        return "\(call) failed: \(String(cString: text))"
    }

    static func libgit2UnpushedEnvFiles(_ root: URL, hiding tips: [String]) -> [String]? {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(root) else { return nil }
        guard case .success = repo.HEAD() else { return [] }  // no commit yet

        var walk: OpaquePointer?
        guard git_revwalk_new(&walk, repo.pointer) == GIT_OK.rawValue, let walk else { return nil }
        defer { git_revwalk_free(walk) }
        guard git_revwalk_push_head(walk) == GIT_OK.rawValue else { return nil }
        // Hide only advertised commits this Mac has (a tag object or an unknown commit is skipped;
        // see the type: the range only grows).
        for tip in tips {
            var oid = git_oid()
            var commit: OpaquePointer?
            guard git_oid_fromstr(&oid, tip) == GIT_OK.rawValue,
                  git_commit_lookup(&commit, repo.pointer, &oid) == GIT_OK.rawValue
            else { continue }
            git_commit_free(commit)
            guard git_revwalk_hide(walk, &oid) == GIT_OK.rawValue else { return nil }
        }

        var found = Set<String>()
        var schemaHeldValue = false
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
                if paths.contains(EnvSchemaFile.path) {
                    guard let holds = schemaHoldsValue(repo: repo, tree: tree) else { return nil }
                    schemaHeldValue = schemaHeldValue || holds
                }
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
                if paths.contains(EnvSchemaFile.path) {
                    guard let holds = schemaHoldsValue(repo: repo, tree: tree) else { return nil }
                    schemaHeldValue = schemaHeldValue || holds
                }
                found.formUnion(paths.filter(isEnvFile))
            }
        }
        found.remove(EnvSchemaFile.path)
        var result = found.filter { !repo.headHasEntry(atPath: $0) }
        if schemaHeldValue {
            var headTree: OpaquePointer?
            guard git_revparse_single(&headTree, repo.pointer, "HEAD^{tree}") == GIT_OK.rawValue, let headTree
            else { return nil }
            defer { git_object_free(headTree) }
            guard let holds = schemaHoldsValue(repo: repo, tree: headTree) else { return nil }
            // A value still in HEAD is the source scan's to report.
            if !holds { result.insert(EnvSchemaFile.path) }
        }
        return result.sorted()
    }

    /// Whether `tree`'s `.env.schema` holds a value; `false` when it has none, `nil` when it can't
    /// be read. An entry that isn't a file counts as holding one.
    private static func schemaHoldsValue(repo: Repository, tree: OpaquePointer) -> Bool? {
        // Borrowed from `tree`: not freed here.
        guard let entry = git_tree_entry_byname(tree, EnvSchemaFile.path) else { return false }
        guard git_tree_entry_type(entry) == GIT_OBJECT_BLOB else { return true }
        guard let id = git_tree_entry_id(entry) else { return nil }
        var oid = id.pointee
        var blob: OpaquePointer?
        guard git_blob_lookup(&blob, repo.pointer, &oid) == GIT_OK.rawValue, let blob else { return nil }
        defer { git_blob_free(blob) }
        let size = Int(git_blob_rawsize(blob))
        guard size > 0 else { return false }
        guard let raw = git_blob_rawcontent(blob) else { return nil }
        return EnvSchemaFile.firstValueLine(in: String(decoding: Data(bytes: raw, count: size), as: UTF8.self)) != nil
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
    public static let live: Check = { root in
        switch await listTips({ await subprocessRemoteTips(root) }) {
        case .unreachable(let reason): return .unreachable(reason: reason)
        case .unreadable: return .unreadable
        case .tips(let tips): return await subprocessUnpushedEnvFiles(root, hiding: tips).map(Outcome.found) ?? .unreadable
        }
    }

    // Off-Darwin there's no App Sandbox, so plain subprocess git, as `BackupCommand` does.
    private static func git(
        _ args: [String], in root: URL, logging: ProcessSupervisor.RunLogging = .streamed
    ) async -> ProcessSupervisor.RunResult? {
        try? await ProcessSupervisor.shared.run(
            source: "git:safety-check", executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["git"] + args, environment: noPromptEnvironment, currentDirectoryURL: root,
            logging: logging)
    }

    /// The app's environment, but git never asks for a password (#2389 review): no terminal
    /// prompt, and an empty `GIT_ASKPASS` also skips `core.askPass` and `SSH_ASKPASS`. A sign-in
    /// problem then fails fast as `.unreachable`. Credential helpers still run, as for a push.
    static var noPromptEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": ""]) { $1 }
    }

    static func subprocessRemoteTips(_ root: URL) async -> Tips {
        guard let url = await git(["remote", "get-url", "origin"], in: root) else { return .unreadable }
        switch url.exitCode {
        case 0: break
        // `git remote get-url` exits 2 for "No such remote": nothing has been sent. Outside a
        // repository it exits 128; the walk reports that.
        case 2, 128: return .tips([])
        default: return .unreadable
        }
        guard let list = await git(["ls-remote", "--heads", "origin"], in: root) else { return .unreachable("couldn't run git ls-remote") }
        guard list.exitCode == 0 else {
            return .unreachable("git ls-remote origin exited \(list.exitCode): \(list.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let tips = list.stdout.split(whereSeparator: \.isNewline).compactMap { $0.split(separator: "\t").first.map(String.init) }
        return .tips(Set(tips).sorted())
    }

    /// Runs `script` under `sh` with `args` as `"$@"` (never spliced into the script).
    private static func shell(_ script: String, _ args: [String], in root: URL) async -> ProcessSupervisor.RunResult? {
        try? await ProcessSupervisor.shared.run(
            source: "git:safety-check", executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["sh", "-c", script, "sh"] + args, environment: noPromptEnvironment, currentDirectoryURL: root)
    }

    static func subprocessUnpushedEnvFiles(_ root: URL, hiding tips: [String]) async -> [String]? {
        func git(
            _ args: [String], logging: ProcessSupervisor.RunLogging = .streamed
        ) async -> ProcessSupervisor.RunResult? {
            guard let result = await Self.git(args, in: root, logging: logging), result.exitCode == 0 else { return nil }
            return result
        }
        /// `commit`'s `.env.schema`. It may hold a real key, so it stays out of the debug pane.
        func schema(at commit: String) async -> String? {
            await git(["show", "\(commit):\(EnvSchemaFile.path)"], logging: .redacted(reason: "may hold a secret"))?.stdout
        }
        guard await git(["rev-parse", "--git-dir"]) != nil else { return nil }
        guard await git(["rev-parse", "--verify", "--quiet", "HEAD"]) != nil else { return [] }
        // Hide only advertised commits this Mac has (see the type: the range only grows), checked
        // in one `cat-file --batch-check` (#2389 review); a missing object prints "<sha> missing".
        var hidden: [String] = []
        if !tips.isEmpty {
            guard let check = await Self.shell(
                #"printf '%s\n' "$@" | git cat-file --batch-check='%(objectname) %(objecttype)'"#, tips, in: root),
                check.exitCode == 0 else { return nil }
            hidden = check.stdout.split(whereSeparator: \.isNewline).compactMap { row in
                let fields = row.split(separator: " ")
                return fields.count == 2 && fields[1] == "commit" ? String(fields[0]) : nil
            }
        }
        // `-z`: paths come NUL-separated and unquoted, so a non-ASCII path isn't `core.quotePath`-quoted.
        guard let log = await git([
            "log", "HEAD", "--format=", "--name-only", "-z", "--diff-filter=ACMRT", "-m", "--no-renames",
        ] + hidden.map { "^\($0)" } + ["--"] + pathspec) else { return nil }
        var found: [String] = []
        let paths = log.stdout.split(separator: "\0").map { $0.trimmingCharacters(in: .newlines) }
        for path in Set(paths) where isEnvFile(path) && path != EnvSchemaFile.path {
            if await git(["cat-file", "-e", "HEAD:\(path)"]) == nil { found.append(path) }
        }
        if paths.contains(EnvSchemaFile.path) {
            // `--full-history` follows every side of a merge; `-m` lists a merge once per parent.
            guard let commits = await git([
                "log", "HEAD", "--format=%H", "--full-history", "--diff-filter=ACMRT", "-m", "--no-renames",
            ] + hidden.map { "^\($0)" } + ["--", EnvSchemaFile.path]) else { return nil }
            var heldValue = false
            for commit in Set(commits.stdout.split(whereSeparator: \.isNewline)) where !heldValue {
                guard let text = await schema(at: String(commit)) else { return nil }
                heldValue = EnvSchemaFile.firstValueLine(in: text) != nil
            }
            if heldValue {
                // A value still in HEAD is the source scan's to report.
                let head = await schema(at: "HEAD")
                if head.flatMap(EnvSchemaFile.firstValueLine(in:)) == nil { found.append(EnvSchemaFile.path) }
            }
        }
        return found.sorted()
    }
    #endif
}

#if canImport(Darwin)
/// Payload for ``listCredentials``, read unretained; the same lifetime contract as the
/// SwiftGit2 fork's `RemoteCallbackPayload`, which isn't public.
private final class ListPayload {
    let credentials: Credentials
    var attempts = 0
    /// Fixed credentials don't improve with retries; give up after a few.
    static let maxAttempts = 3
    init(credentials: Credentials) { self.credentials = credentials }
}

/// The credential callback for ``EnvFileHistory/libgit2RemoteTips(_:tokenProvider:artifacts:)``.
private func listCredentials(
    cred: UnsafeMutablePointer<UnsafeMutablePointer<git_credential>?>?,
    url: UnsafePointer<CChar>?,
    username: UnsafePointer<CChar>?,
    allowed: UInt32,
    payload: UnsafeMutableRawPointer?
) -> Int32 {
    guard let payload else { return -1 }
    let holder = Unmanaged<ListPayload>.fromOpaque(payload).takeUnretainedValue()
    holder.attempts += 1
    guard holder.attempts <= ListPayload.maxAttempts else { return GIT_EUSER.rawValue }
    let result: Int32
    switch holder.credentials {
    case .plaintext(let username, let password):
        result = git_credential_userpass_plaintext_new(cred, username, password)
    default:
        result = git_credential_default_new(cred)
    }
    return result == GIT_OK.rawValue ? 0 : -1
}
#endif

/// The first value offered wins; it resumes the continuation exactly once, whether it arrives
/// before or after ``wait(_:)``. Backs ``EnvFileHistory/withDeadline(_:fallback:_:)``.
final class FirstValue<T: Sendable>: Sendable {
    /// What the lock guards.
    private struct Slot {
        var continuation: CheckedContinuation<T, Never>?
        var value: T?
        var done = false
    }

    private let slot = Mutex(Slot())

    func wait(_ continuation: CheckedContinuation<T, Never>) {
        let early: T? = slot.withLock { slot in
            if let value = slot.value, !slot.done {
                slot.done = true
                return value
            }
            slot.continuation = continuation
            return nil
        }
        if let early { continuation.resume(returning: early) }
    }

    func offer(_ offered: T) {
        let waiting: CheckedContinuation<T, Never>? = slot.withLock { slot in
            guard !slot.done, slot.value == nil else { return nil }
            guard let continuation = slot.continuation else { slot.value = offered; return nil }
            slot.done = true
            slot.continuation = nil
            return continuation
        }
        waiting?.resume(returning: offered)
    }
}
