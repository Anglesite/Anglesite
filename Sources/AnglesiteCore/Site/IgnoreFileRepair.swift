import Foundation
#if canImport(Darwin)
import Clibgit2
import SwiftGit2
#endif

/// The "Remove It" repair for an environment file the safety check found in the site's source
/// (`fix: "ignore-file"`, #2306; owner decision 2026-12-08). It keeps the file out of every copy
/// of the site that leaves the Mac: it adds the file to `.gitignore`, removes it from what git
/// tracks **without deleting it from disk** (the file holds the owner's own settings), and
/// commits both. The values in the file are never read.
///
/// Success is judged by the committed tip, because that is what the source scan reads
/// (`SourcePublishGate` checks out the committed tip): the file must be gone from HEAD and HEAD's
/// `.gitignore` must name it. A change only in the working tree or the index is not "fixed".
///
/// The commit holds whatever is staged, like every in-app commit (`processGitCommitBatch`): a
/// change the owner staged outside the app (`git add` in Terminal) goes into it too.
///
/// The owner then publishes or backs up again when ready; the safety check runs then, as always.
public struct IgnoreFileRepair: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The change is committed: the file is out of HEAD, and HEAD's `.gitignore` names it.
        case repaired
        /// HEAD already had both: nothing to change.
        case alreadyRepaired
        /// The path isn't an environment file inside the site, so the app won't touch it.
        case refused
        /// Writing `.gitignore`, untracking, reading HEAD or committing failed, or the commit
        /// didn't change HEAD as expected. The message is for the Debug pane.
        case failed(String)
    }

    /// What untracking did (index only — the file stays on disk).
    public enum UntrackResult: Equatable, Sendable {
        case untracked
        case notTracked
        case failed(String)
    }

    /// The committed tip, as far as the repair cares: whether the path is in HEAD's tree, and
    /// HEAD's `.gitignore` text (`nil` when HEAD has none, or there is no commit yet).
    public struct HeadState: Equatable, Sendable {
        public let hasPath: Bool
        public let gitignore: String?

        public init(hasPath: Bool, gitignore: String?) {
            self.hasPath = hasPath
            self.gitignore = gitignore
        }
    }

    /// Stops git tracking `relPath`. Injectable for tests.
    public typealias Untrack = @Sendable (_ root: URL, _ relPath: String) async -> UntrackResult
    /// Reads ``HeadState`` for `relPath`; `nil` when the repository can't be read. Injectable.
    public typealias ReadHead = @Sendable (_ root: URL, _ relPath: String) async -> HeadState?
    /// Commits what is staged plus `relPaths`, returning the commit id. Injectable for tests.
    public typealias CommitBatch = @Sendable (_ root: URL, _ relPaths: [String], _ message: String) async -> String?

    private let untrack: Untrack
    private let readHead: ReadHead
    private let commitBatch: CommitBatch

    public init(untrack: Untrack? = nil, readHead: ReadHead? = nil, commitBatch: CommitBatch? = nil) {
        #if canImport(Darwin)
        self.untrack = untrack ?? Self.libgit2Untrack
        self.readHead = readHead ?? Self.readHead
        self.commitBatch = commitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        #else
        self.untrack = untrack ?? Self.subprocessUntrack
        self.readHead = readHead ?? Self.readHead
        self.commitBatch = commitBatch ?? Self.subprocessCommit
        #endif
    }

    public static let commitMessagePrefix = "chore: keep environment file out of published copies"

    /// Applies the repair to `relPath` (the scan's `Source/`-relative `file`) in `sourceDirectory`.
    public func repair(sourceDirectory: URL, relPath: String) async -> Outcome {
        guard let path = Self.validatedPath(relPath) else { return .refused }
        let gitignoreURL = sourceDirectory.appendingPathComponent(".gitignore")
        let existing = try? String(contentsOf: gitignoreURL, encoding: .utf8)
        if let updated = Self.gitignore(adding: path, to: existing) {
            do {
                try updated.write(to: gitignoreURL, atomically: true, encoding: .utf8)
            } catch {
                return .failed("Couldn't update .gitignore: \(error.localizedDescription)")
            }
        }
        if case .failed(let reason) = await untrack(sourceDirectory, path) {
            return .failed("Couldn't stop tracking \(path): \(reason)")
        }
        guard let before = await readHead(sourceDirectory, path) else {
            return .failed("Couldn't read the last saved version of the site.")
        }
        if Self.isRepaired(before, path: path) { return .alreadyRepaired }
        // Only `.gitignore` is added: the environment file must not be staged again. Its removal
        // from the index is already staged (now or by an earlier try), and the batch commit
        // includes it.
        guard await commitBatch(sourceDirectory, [".gitignore"], "\(Self.commitMessagePrefix): \(path)") != nil else {
            return .failed("Couldn't commit the .gitignore change for \(path).")
        }
        guard let after = await readHead(sourceDirectory, path), Self.isRepaired(after, path: path) else {
            return .failed("The commit for \(path) didn't remove it from the last saved version.")
        }
        return .repaired
    }

    /// Whether HEAD already keeps `path` out: not in its tree, and named by its `.gitignore`.
    static func isRepaired(_ head: HeadState, path: String) -> Bool {
        !head.hasPath && gitignore(adding: path, to: head.gitignore) == nil
    }

    /// `relPath` normalised, or `nil` unless it names an environment file (`.env`, `.env.<anything>`,
    /// the scan's `isDotenvFile` rule) inside the site: relative, no `..`, no empty segments.
    public static func validatedPath(_ relPath: String) -> String? {
        var path = relPath.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasPrefix("/") else { return nil }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        guard let name = segments.last, name == ".env" || name.hasPrefix(".env.") else { return nil }
        return path
    }

    /// The new `.gitignore` text with an anchored `/relPath` line appended, or `nil` when a line
    /// already names exactly that path (anchored or not).
    public static func gitignore(adding relPath: String, to existing: String?) -> String? {
        let lines = (existing ?? "").split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if lines.contains(relPath) || lines.contains("/" + relPath) { return nil }
        var text = existing ?? ""
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += "# Added by Anglesite: environment files stay on this Mac.\n/\(relPath)\n"
        return text
    }

    /// Reads what the site's last commit has. `nil` when it has no repository.
    static let readHead: ReadHead = {
        #if canImport(Darwin)
        await libgit2ReadHead($0, $1)
        #else
        await subprocessReadHead($0, $1)
        #endif
    }

    #if canImport(Darwin)
    /// `git rm --cached -- relPath`: removes the index entry and leaves the working-tree file.
    /// SwiftGit2's `remove(path:)` also deletes the file from disk, which here would delete the
    /// owner's settings, so this calls libgit2 directly (as `SyncConflictResolver` does).
    @Sendable static func libgit2Untrack(_ root: URL, _ relPath: String) async -> UntrackResult {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(root) else { return .failed("couldn't open the repository") }
        var index: OpaquePointer?
        guard git_repository_index(&index, repo.pointer) == GIT_OK.rawValue, let index else {
            return .failed("git_repository_index: \(lastErrorMessage())")
        }
        defer { git_index_free(index) }
        guard git_index_get_bypath(index, relPath, 0) != nil else { return .notTracked }
        guard git_index_remove_bypath(index, relPath) == GIT_OK.rawValue else {
            return .failed("git_index_remove_bypath: \(lastErrorMessage())")
        }
        guard git_index_write(index) == GIT_OK.rawValue else {
            return .failed("git_index_write: \(lastErrorMessage())")
        }
        return .untracked
    }

    @Sendable static func libgit2ReadHead(_ root: URL, _ relPath: String) async -> HeadState? {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(root) else { return nil }
        // No commit yet (unborn HEAD): nothing is in HEAD, and there is no committed .gitignore.
        guard case .success(let head) = repo.HEAD() else { return HeadState(hasPath: false, gitignore: nil) }
        return HeadState(
            hasPath: repo.headHasEntry(atPath: relPath),
            gitignore: SyncConflictResolver.blobText(repo: repo, commitOID: head.oid, path: ".gitignore"))
    }

    private static func lastErrorMessage() -> String {
        git_error_last().map { String(cString: $0.pointee.message) } ?? "unknown libgit2 error"
    }
    #else
    // Off-Darwin there's no App Sandbox, so plain subprocess git (as `InboxSubmissionCommitter`
    // does there). The commit is not path-scoped: it must carry the staged index removal too.
    private static func git(_ root: URL, _ args: [String]) async -> ProcessSupervisor.RunResult? {
        let result = try? await ProcessSupervisor.shared.run(
            source: "git:safety-check", executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: args, currentDirectoryURL: root)
        guard let result, result.exitCode == 0 else { return nil }
        return result
    }

    @Sendable static func subprocessUntrack(_ root: URL, _ relPath: String) async -> UntrackResult {
        guard await git(root, ["rev-parse", "--git-dir"]) != nil else { return .failed("not a repository") }
        guard await git(root, ["ls-files", "--error-unmatch", "--", relPath]) != nil else { return .notTracked }
        return await git(root, ["rm", "--cached", "--quiet", "--", relPath]) != nil ? .untracked : .failed("git rm --cached failed")
    }

    @Sendable static func subprocessReadHead(_ root: URL, _ relPath: String) async -> HeadState? {
        guard await git(root, ["rev-parse", "--git-dir"]) != nil else { return nil }
        guard await git(root, ["rev-parse", "--verify", "--quiet", "HEAD"]) != nil else {
            return HeadState(hasPath: false, gitignore: nil)
        }
        let hasPath = await git(root, ["cat-file", "-e", "HEAD:\(relPath)"]) != nil
        let gitignore = await git(root, ["show", "HEAD:.gitignore"])?.stdout
        return HeadState(hasPath: hasPath, gitignore: gitignore)
    }

    @Sendable static func subprocessCommit(_ root: URL, _ relPaths: [String], _ message: String) async -> String? {
        guard await git(root, ["add", "--"] + relPaths) != nil,
              await git(root, ["commit", "--quiet", "-m", message]) != nil,
              let head = await git(root, ["rev-parse", "HEAD"])
        else { return nil }
        return head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif
}
