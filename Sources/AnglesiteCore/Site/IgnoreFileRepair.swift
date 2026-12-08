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
/// The owner then publishes or backs up again when ready; the safety check runs then, as always.
public struct IgnoreFileRepair: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// `.gitignore` changed and/or the file stopped being tracked, and the change is committed.
        case repaired
        /// The file was already ignored and untracked: nothing to change.
        case alreadyRepaired
        /// The path isn't an environment file inside the site, so the app won't touch it.
        case refused
        /// Writing `.gitignore`, untracking, or committing failed. The message is for the Debug pane.
        case failed(String)
    }

    /// Stops git tracking `relPath` (index only — the file stays on disk). Injectable for tests.
    public typealias Untrack = @Sendable (_ root: URL, _ relPath: String) async -> Bool
    /// Commits what is staged plus `relPaths`, returning the commit id. Injectable for tests.
    public typealias CommitBatch = @Sendable (_ root: URL, _ relPaths: [String], _ message: String) async -> String?

    private let untrack: Untrack
    private let commitBatch: CommitBatch

    public init(untrack: Untrack? = nil, commitBatch: CommitBatch? = nil) {
        #if canImport(Darwin)
        self.untrack = untrack ?? Self.libgit2Untrack
        self.commitBatch = commitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        #else
        self.untrack = untrack ?? Self.subprocessUntrack
        self.commitBatch = commitBatch ?? Self.subprocessCommit
        #endif
    }

    public static let commitMessagePrefix = "chore: keep environment file out of published copies"

    /// Applies the repair to `relPath` (the scan's `Source/`-relative `file`) in `sourceDirectory`.
    public func repair(sourceDirectory: URL, relPath: String) async -> Outcome {
        guard let path = Self.validatedPath(relPath) else { return .refused }
        let gitignoreURL = sourceDirectory.appendingPathComponent(".gitignore")
        let existing = try? String(contentsOf: gitignoreURL, encoding: .utf8)
        let updated = Self.gitignore(adding: path, to: existing)
        if let updated {
            do {
                try updated.write(to: gitignoreURL, atomically: true, encoding: .utf8)
            } catch {
                return .failed("Couldn't update .gitignore: \(error.localizedDescription)")
            }
        }
        let wasTracked = await untrack(sourceDirectory, path)
        guard updated != nil || wasTracked else { return .alreadyRepaired }
        // Only `.gitignore` is added: the environment file must not be staged again. Its removal
        // from the index is already staged, and the batch commit includes it.
        guard await commitBatch(sourceDirectory, [".gitignore"], "\(Self.commitMessagePrefix): \(path)") != nil else {
            return .failed("Couldn't commit the .gitignore change for \(path).")
        }
        return .repaired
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

    #if canImport(Darwin)
    /// `git rm --cached -- relPath`: removes the index entry and leaves the working-tree file.
    /// SwiftGit2's `remove(path:)` also deletes the file from disk, which here would delete the
    /// owner's settings, so this calls libgit2 directly (as `SyncConflictResolver` does).
    /// Returns whether the path was tracked and is now removed from the index.
    @Sendable static func libgit2Untrack(_ root: URL, _ relPath: String) async -> Bool {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(root) else { return false }
        var index: OpaquePointer?
        guard git_repository_index(&index, repo.pointer) == GIT_OK.rawValue, let index else { return false }
        defer { git_index_free(index) }
        guard git_index_get_bypath(index, relPath, 0) != nil else { return false }
        guard git_index_remove_bypath(index, relPath) == GIT_OK.rawValue else { return false }
        return git_index_write(index) == GIT_OK.rawValue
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

    @Sendable static func subprocessUntrack(_ root: URL, _ relPath: String) async -> Bool {
        guard await git(root, ["ls-files", "--error-unmatch", "--", relPath]) != nil else { return false }
        return await git(root, ["rm", "--cached", "--quiet", "--", relPath]) != nil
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
