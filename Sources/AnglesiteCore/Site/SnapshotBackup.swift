import Foundation
#if canImport(Darwin)
import Clibgit2
import SwiftGit2
#endif

/// Backs up the **current files only** (#2350; owner decision 2026-12-08, "Snapshot backups").
///
/// When unpushed history holds an environment file (`EnvFileHistory`), a normal backup is
/// blocked: pushing the branch would send those commits. The owner's fix is a snapshot backup.
/// Local history is never rewritten and iCloud sync (`SyncEngine`) is never touched; instead each
/// backup of the branch makes one new commit off to the side:
///
/// - its tree is `HEAD`'s tree (the files the source scan just checked);
/// - its one parent is the remote branch's tip after a fetch (none if the remote has no branch);
/// - its message ends with the trailer `Anglesite-Snapshot: <local HEAD>`.
///
/// A snapshot replaces the remote's files with this Mac's, so it is only made when the remote
/// tip's content is already in `HEAD`'s history: the tip is an ancestor of `HEAD`, or its trailer
/// names one. Otherwise ``Operations/prepare`` refuses (`divergedReason`) rather than undo work
/// pushed from somewhere else (#72; #2350 review).
///
/// It is pushed as `<snapshot>:refs/heads/<branch>` (a fast-forward on the remote), and
/// `refs/remotes/origin/<branch>` is moved to it. `HEAD` and the local branch stay where they are.
///
/// Snapshot mode persists: the remote tip's trailer is the marker. A later backup that sees it on
/// `refs/remotes/origin/<branch>` (``Operations/detect`` without a fetch) stays in snapshot mode; a Mac whose
/// normal push is rejected fetches and checks again (``Operations/detect`` with a fetch).
public enum SnapshotBackup {
    /// The trailer key that marks a snapshot commit.
    public static let trailer = "Anglesite-Snapshot:"

    /// The result of ``Operations/prepare``.
    public enum Prepared: Sendable, Equatable {
        /// The remote branch (now fetched) lacks these files; a snapshot can be sent.
        case ready
        /// The remote branch already holds exactly these files; there is nothing to send.
        case unchanged
        /// `reason` is for the log and the Details disclosure.
        case failed(reason: String)
    }

    /// The result of ``Operations/push``.
    public enum Pushed: Sendable, Equatable {
        /// The snapshot commit landed on the remote branch.
        case pushed(sha: String)
        /// Nothing usable landed. `reason` is for the log and the Details disclosure.
        case failed(reason: String)
    }

    /// The three steps, injectable so `BackupCommand`'s tests never touch git or the network.
    /// `BackupCommand` runs the source gate between ``prepare`` and ``push``.
    public struct Operations: Sendable {
        /// Whether the remote branch's tip carries the snapshot trailer. `fetch: false` reads only
        /// what this Mac last saw (no network); `fetch: true` refreshes from `origin` first. Any
        /// problem reads as `false`: the caller then keeps its normal path and its own result.
        public var detect: @Sendable (_ sourceDirectory: URL, _ branch: String, _ fetch: Bool) async -> Bool
        /// Fetches `origin`, then compares `HEAD`'s files with the remote branch's tip.
        public var prepare: @Sendable (_ sourceDirectory: URL, _ branch: String, _ source: String) async -> Prepared
        /// Makes the snapshot commit on the fetched tip and pushes it (see the type).
        public var push: @Sendable (_ sourceDirectory: URL, _ branch: String, _ subject: String, _ source: String) async -> Pushed
        /// The checked-out branch's name, or `nil` (no commit, detached). Used by the first
        /// publish, which has no `BackupCommand` pre-flight to read it.
        public var currentBranch: @Sendable (_ sourceDirectory: URL) async -> String?

        public init(
            detect: @escaping @Sendable (URL, String, Bool) async -> Bool,
            prepare: @escaping @Sendable (URL, String, String) async -> Prepared,
            push: @escaping @Sendable (URL, String, String, String) async -> Pushed,
            currentBranch: @escaping @Sendable (URL) async -> String? = { _ in nil }
        ) {
            self.detect = detect
            self.prepare = prepare
            self.push = push
            self.currentBranch = currentBranch
        }
    }

    /// The snapshot message: the backup subject, a blank line, then the trailer.
    static func message(subject: String, localSHA: String) -> String {
        "\(subject)\n\n\(trailer) \(localSHA)\n"
    }

    /// True when a line of `message` is the snapshot trailer.
    static func isSnapshotMessage(_ message: String) -> Bool {
        message.split(whereSeparator: \.isNewline).contains { $0.hasPrefix(trailer) }
    }

    /// The local commit a snapshot was made from (its trailer value), or `nil` when `message`
    /// has no well-formed trailer.
    static func snapshotSource(_ message: String) -> String? {
        for line in message.split(whereSeparator: \.isNewline) where line.hasPrefix(trailer) {
            let value = line.dropFirst(trailer.count).trimmingCharacters(in: .whitespaces)
            let isHex = value.allSatisfy { $0.isHexDigit }
            if isHex, value.count == 40 || value.count == 64 { return value }
        }
        return nil
    }

    /// Why a snapshot is refused when the backup copy has work this Mac doesn't have (#2350
    /// review): a snapshot holds this Mac's files only, so stacking it would undo that work.
    static let divergedReason =
        "the backup copy has changes made somewhere else that aren't on this Mac yet, so Anglesite won't replace them. Let iCloud finish syncing this site, or bring those changes to this Mac, then back up again."

    #if canImport(Darwin)
    public static let live = Operations(
        detect: { root, branch, fetch in
            let artifacts = fetch ? await InProcessGit.artifactsSecret(in: root, scope: .read) : nil
            return await InProcessGit.offPool {
                libgit2Detect(root, branch: branch, fetch: fetch, tokenProvider: InProcessGit.defaultTokenProvider, artifacts: artifacts)
            }
        },
        prepare: { root, branch, source in
            await LogCenter.shared.append(source: source, stream: .stdout, text: "checking the backup copy…")
            let artifacts = await InProcessGit.artifactsSecret(in: root, scope: .read)
            let result = await InProcessGit.offPool {
                libgit2Prepare(root, branch: branch, tokenProvider: InProcessGit.defaultTokenProvider, artifacts: artifacts)
            }
            await log(result, source: source)
            return result
        },
        push: { root, branch, subject, source in
            await LogCenter.shared.append(source: source, stream: .stdout, text: "backing up the current files only (snapshot)…")
            let artifacts = await InProcessGit.artifactsSecret(in: root, scope: .write)
            let result = await InProcessGit.offPool {
                libgit2Push(
                    root, branch: branch, subject: subject, tokenProvider: InProcessGit.defaultTokenProvider, artifacts: artifacts)
            }
            await log(result, branch: branch, source: source)
            return result
        },
        currentBranch: { root in await branchName(root) })

    /// Opens the repository and `origin` with its credentials.
    private static func openOrigin(
        _ root: URL, tokenProvider: InProcessGit.TokenProvider, artifacts: ArtifactsGitSecret?
    ) -> Result<(Repository, Remote, Credentials), InProcessGit.CredentialFailure> {
        SwiftGit2Bootstrap.ensureInitialized
        let repo: Repository
        switch Repository.at(root) {
        case .success(let opened): repo = opened
        case .failure(let error): return .failure(.init(text: InProcessGit.errorText(error)))
        }
        let remote: Remote
        switch repo.remote(named: "origin") {
        case .success(let found): remote = found
        case .failure(let error): return .failure(.init(text: InProcessGit.errorText(error)))
        }
        return InProcessGit.credentials(forRemoteURL: remote.URL, tokenProvider: tokenProvider, artifacts: artifacts)
            .map { (repo, remote, $0) }
    }

    static func libgit2Detect(
        _ root: URL, branch: String, fetch: Bool, tokenProvider: InProcessGit.TokenProvider, artifacts: ArtifactsGitSecret? = nil
    ) -> Bool {
        SwiftGit2Bootstrap.ensureInitialized
        let repo: Repository
        if fetch {
            guard case .success(let (opened, remote, credentials)) = openOrigin(root, tokenProvider: tokenProvider, artifacts: artifacts),
                  case .success = opened.fetch(remote, credentials: credentials)
            else { return false }
            repo = opened
        } else {
            guard case .success(let opened) = Repository.at(root) else { return false }
            repo = opened
        }
        guard let tip = commit(named: "refs/remotes/origin/\(branch)", in: repo) else { return false }
        defer { git_commit_free(tip) }
        guard let message = git_commit_message(tip) else { return false }
        return isSnapshotMessage(String(cString: message))
    }

    static func libgit2Prepare(
        _ root: URL, branch: String, tokenProvider: InProcessGit.TokenProvider, artifacts: ArtifactsGitSecret? = nil
    ) -> Prepared {
        let repo: Repository
        switch openOrigin(root, tokenProvider: tokenProvider, artifacts: artifacts) {
        case .success(let (opened, remote, credentials)):
            if case .failure(let error) = opened.fetch(remote, credentials: credentials) {
                return .failed(reason: "couldn't read the backup copy: " + InProcessGit.pushFailureDetail(error, remoteURL: remote.URL))
            }
            repo = opened
        case .failure(let failure):
            return .failed(reason: failure.text)
        }
        guard let head = commit(named: "HEAD", in: repo) else { return .failed(reason: "this site has no saved version yet") }
        defer { git_commit_free(head) }
        guard let tip = commit(named: "refs/remotes/origin/\(branch)", in: repo) else { return .ready }
        defer { git_commit_free(tip) }
        if git_oid_equal(git_commit_tree_id(tip), git_commit_tree_id(head)) != 0 { return .unchanged }
        // The snapshot replaces the remote's files with HEAD's, so the remote tip's content must
        // already be in HEAD's history: either the tip itself, or the commit it is a snapshot of.
        if isAncestor(git_commit_id(tip), of: git_commit_id(head), in: repo) { return .ready }
        guard let message = git_commit_message(tip),
              let source = snapshotSource(String(cString: message))
        else { return .failed(reason: divergedReason) }
        var sourceOID = git_oid()
        guard git_oid_fromstr(&sourceOID, source) == GIT_OK.rawValue,
              isAncestor(&sourceOID, of: git_commit_id(head), in: repo)
        else { return .failed(reason: divergedReason) }
        return .ready
    }

    /// `ancestor` is `descendant` or one of its ancestors. An unknown commit is not.
    private static func isAncestor(
        _ ancestor: UnsafePointer<git_oid>, of descendant: UnsafePointer<git_oid>, in repo: Repository
    ) -> Bool {
        git_oid_equal(ancestor, descendant) != 0 || git_graph_descendant_of(repo.pointer, descendant, ancestor) == 1
    }

    static func libgit2Push(
        _ root: URL, branch: String, subject: String, tokenProvider: InProcessGit.TokenProvider, artifacts: ArtifactsGitSecret? = nil
    ) -> Pushed {
        let opened: (Repository, Remote, Credentials)
        switch openOrigin(root, tokenProvider: tokenProvider, artifacts: artifacts) {
        case .success(let found): opened = found
        case .failure(let failure): return .failed(reason: failure.text)
        }
        let (repo, remote, credentials) = opened
        guard let head = commit(named: "HEAD", in: repo) else { return .failed(reason: "this site has no saved version yet") }
        defer { git_commit_free(head) }
        // The parent is the tip `prepare` just fetched; none when the remote has no branch yet.
        let parent = commit(named: "refs/remotes/origin/\(branch)", in: repo)
        defer { if let parent { git_commit_free(parent) } }

        var tree: OpaquePointer?
        guard git_commit_tree(&tree, head) == GIT_OK.rawValue, let tree else {
            return .failed(reason: libgit2Error("git_commit_tree"))
        }
        defer { git_tree_free(tree) }
        var signature: UnsafeMutablePointer<git_signature>?
        guard git_signature_default(&signature, repo.pointer) == GIT_OK.rawValue, let signature else {
            return .failed(reason: libgit2Error("git_signature_default"))
        }
        defer { git_signature_free(signature) }

        let localSHA = OID(git_commit_id(head).pointee).description
        let text = message(subject: subject, localSHA: localSHA)
        var snapshotOID = git_oid()
        // `update_ref` nil: the commit is written but no ref moves, so HEAD and the local branch
        // keep their history (never rewritten, owner decision).
        let parents: ContiguousArray<OpaquePointer?> = parent.map { [Optional($0)] } ?? []
        let created = parents.withUnsafeBufferPointer { parents in
            git_commit_create(
                &snapshotOID, repo.pointer, nil, signature, signature, "UTF-8", text, tree,
                parents.count, UnsafeMutablePointer(mutating: parents.baseAddress))
        }
        guard created == GIT_OK.rawValue else { return .failed(reason: libgit2Error("git_commit_create")) }
        let snapshotSHA = OID(snapshotOID).description

        if case .failure(let error) = repo.push(
            remoteName: "origin", refspec: "\(snapshotSHA):refs/heads/\(branch)", credentials: credentials) {
            return .failed(reason: InProcessGit.pushFailureDetail(error, remoteURL: remote.URL))
        }
        var tracking: OpaquePointer?
        if git_reference_create(
            &tracking, repo.pointer, "refs/remotes/origin/\(branch)", &snapshotOID, 1, "snapshot backup") == GIT_OK.rawValue {
            git_reference_free(tracking)
        }
        return .pushed(sha: snapshotSHA)
    }

    /// The commit `name` points at, or `nil`. The caller frees it.
    private static func commit(named name: String, in repo: Repository) -> OpaquePointer? {
        var oid = git_oid()
        guard git_reference_name_to_id(&oid, repo.pointer, name) == GIT_OK.rawValue else { return nil }
        var commit: OpaquePointer?
        guard git_commit_lookup(&commit, repo.pointer, &oid) == GIT_OK.rawValue else { return nil }
        return commit
    }

    private static func libgit2Error(_ call: String) -> String {
        guard let last = git_error_last(), let text = last.pointee.message else { return "\(call) failed" }
        return "\(call) failed: \(String(cString: text))"
    }
    #else
    // Off-Darwin there's no App Sandbox, so plain subprocess git, as `BackupCommand` does.
    public static let live = Operations(
        detect: { root, branch, fetch in
            if fetch {
                guard await git(["fetch", "--quiet", "origin"], in: root, source: "git:backup") != nil else { return false }
            }
            guard let log = await git(["log", "-1", "--format=%B", "refs/remotes/origin/\(branch)"], in: root, source: "git:backup")
            else { return false }
            return isSnapshotMessage(log)
        },
        prepare: { root, branch, source in
            await LogCenter.shared.append(source: source, stream: .stdout, text: "checking the backup copy…")
            let result = await subprocessPrepare(root, branch: branch, source: source)
            await log(result, source: source)
            return result
        },
        push: { root, branch, subject, source in
            await LogCenter.shared.append(source: source, stream: .stdout, text: "backing up the current files only (snapshot)…")
            let result = await subprocessPush(root, branch: branch, subject: subject, source: source)
            await log(result, branch: branch, source: source)
            return result
        },
        currentBranch: { root in await branchName(root) })

    static func subprocessPrepare(_ root: URL, branch: String, source: String) async -> Prepared {
        guard await git(["fetch", "--quiet", "origin"], in: root, source: source) != nil else {
            return .failed(reason: "couldn't read the backup copy (`git fetch origin` failed)")
        }
        guard let headTree = await git(["rev-parse", "--verify", "--quiet", "HEAD^{tree}"], in: root, source: source) else {
            return .failed(reason: "this site has no saved version yet")
        }
        guard let tip = await git(
            ["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(branch)^{commit}"], in: root, source: source)
        else { return .ready }
        if await git(["rev-parse", "\(tip)^{tree}"], in: root, source: source) == headTree { return .unchanged }
        // See `libgit2Prepare`: the remote's content must already be in HEAD's history.
        if await git(["merge-base", "--is-ancestor", tip, "HEAD"], in: root, source: source) != nil { return .ready }
        guard let message = await git(["log", "-1", "--format=%B", tip], in: root, source: source),
              let snapshotOf = snapshotSource(message),
              await git(["merge-base", "--is-ancestor", snapshotOf, "HEAD"], in: root, source: source) != nil
        else { return .failed(reason: divergedReason) }
        return .ready
    }

    static func subprocessPush(_ root: URL, branch: String, subject: String, source: String) async -> Pushed {
        guard let headSHA = await git(["rev-parse", "--verify", "--quiet", "HEAD"], in: root, source: source),
              let headTree = await git(["rev-parse", "HEAD^{tree}"], in: root, source: source)
        else { return .failed(reason: "this site has no saved version yet") }
        let tip = await git(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(branch)^{commit}"], in: root, source: source)
        var commitTree = ["commit-tree", headTree, "-m", subject, "-m", "\(trailer) \(headSHA)"]
        if let tip { commitTree += ["-p", tip] }
        guard let snapshot = await git(commitTree, in: root, source: source) else {
            return .failed(reason: "`git commit-tree` failed")
        }
        guard await git(["push", "--quiet", "origin", "\(snapshot):refs/heads/\(branch)"], in: root, source: source) != nil else {
            return .failed(reason: "`git push` of the snapshot failed")
        }
        _ = await git(["update-ref", "refs/remotes/origin/\(branch)", snapshot], in: root, source: source)
        return .pushed(sha: snapshot)
    }

    /// Runs `git`; the trimmed stdout on exit 0, else `nil`. Output streams to `LogCenter`.
    private static func git(_ args: [String], in root: URL, source: String) async -> String? {
        let result = try? await ProcessSupervisor.shared.run(
            source: source, executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["git"] + args, currentDirectoryURL: root)
        guard let result, result.exitCode == 0 else { return nil }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif

    /// `rev-parse --abbrev-ref HEAD` through `BackupCommand`'s runner (libgit2 on Darwin).
    private static func branchName(_ root: URL) async -> String? {
        guard let result = try? await BackupCommand.defaultRunner(root, ["rev-parse", "--abbrev-ref", "HEAD"]),
              result.exitCode == 0
        else { return nil }
        let name = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "HEAD" ? nil : name
    }

    private static func log(_ result: Prepared, source: String) async {
        guard case .failed(let reason) = result else { return }
        await LogCenter.shared.append(source: source, stream: .stderr, text: "snapshot backup failed: \(reason)")
    }

    private static func log(_ result: Pushed, branch: String, source: String) async {
        switch result {
        case .pushed(let sha):
            await LogCenter.shared.append(
                source: source, stream: .stdout, text: "snapshot \(sha.prefix(7)) pushed to \(branch) (current files only)")
        case .failed(let reason):
            await LogCenter.shared.append(source: source, stream: .stderr, text: "snapshot backup failed: \(reason)")
        }
    }
}

extension SnapshotBackup.Operations {
    /// The production steps: libgit2 on Darwin, subprocess `git` elsewhere.
    public static var live: Self { SnapshotBackup.live }
}
