import Foundation
#if canImport(Darwin)
import SwiftGit2
#endif

/// Puts a site's files back to how they were at an earlier commit, as a **new** commit on top of
/// the current one (#2213, design doc §4: "Keep … and edit from there"). History is never
/// rewritten, so the newer work stays recoverable (#72).
///
/// Uncommitted changes (saved in another app, #2244) are committed first, on their own, so
/// they're kept in the site's history too rather than overwritten.
public enum SourceRestore {
    /// One file in a commit's tree: its blob and git file mode.
    public struct TreeFile: Equatable, Sendable {
        public var blob: String
        public var mode: Int32

        public init(blob: String, mode: Int32) {
            self.blob = blob
            self.mode = mode
        }
    }

    /// What making the current tree match the target takes: files to write from the target
    /// (added or changed, content or mode), and files to delete. Sorted, so the work and the log
    /// are deterministic.
    public struct Plan: Equatable, Sendable {
        public var write: [String]
        public var delete: [String]

        public var isEmpty: Bool { write.isEmpty && delete.isEmpty }
    }

    /// The plan from `current` (path → file) to `target`.
    public static func plan(from current: [String: TreeFile], to target: [String: TreeFile]) -> Plan {
        Plan(
            write: target.filter { current[$0.key] != $0.value }.keys.sorted(),
            delete: current.keys.filter { target[$0] == nil }.sorted())
    }

    /// Why a restore didn't happen. Details go to the log.
    public enum Failure: Error, Equatable, Sendable {
        /// The site's files couldn't be read or written, or the commit isn't in the repository.
        case failed(String)
    }

    /// Git's mode for an executable file.
    static let executableMode: Int32 = 0o100755
    /// Git's mode for a symbolic link.
    static let symlinkMode: Int32 = 0o120000
}

#if canImport(Darwin)
extension SourceRestore {
    /// Whether the files in `siteDirectory` differ from `commit`: uncommitted changes, or a
    /// current commit whose files differ. `nil` when the repository or `commit` can't be read.
    public static func hasNewerWork(siteDirectory: URL, than commit: String) async -> Bool? {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(siteDirectory),
              let oid = OID(string: commit),
              case .success(let target) = repo.commit(oid),
              case .success(let headReference) = repo.HEAD(),
              case .success(let head) = repo.commit(headReference.oid),
              case .success(let status) = repo.status()
        else { return nil }
        return !status.isEmpty || head.tree.oid != target.tree.oid
    }

    /// Makes a new commit whose files match `commit`'s, after committing any uncommitted changes
    /// with `savingMessage`. Returns the new commit, or `nil` when the files already matched.
    public static func restore(
        siteDirectory: URL, toCommit commit: String, message: String, savingMessage: String
    ) async -> Result<String?, Failure> {
        await SiteHistoryQueue.run(in: siteDirectory) {
            await restoreInTurn(
                siteDirectory: siteDirectory, toCommit: commit, message: message, savingMessage: savingMessage)
        }
    }

    /// ``restore(siteDirectory:toCommit:message:savingMessage:)``, once no other operation is staging
    /// or committing in this site.
    private static func restoreInTurn(
        siteDirectory: URL, toCommit commit: String, message: String, savingMessage: String
    ) async -> Result<String?, Failure> {
        SwiftGit2Bootstrap.ensureInitialized
        func fail(_ what: String, _ error: NSError? = nil) -> Result<String?, Failure> {
            .failure(.failed(what + (error.map { ": \($0.localizedDescription)" } ?? "")))
        }
        let repo: Repository
        switch Repository.at(siteDirectory) {
        case .success(let opened): repo = opened
        case .failure(let error): return fail("couldn't open the site's repository", error)
        }
        guard let oid = OID(string: commit) else { return fail("\(commit) isn't a commit ID") }
        let target: Commit
        switch repo.commit(oid) {
        case .success(let found): target = found
        case .failure(let error): return fail("commit \(commit) isn't in the site's repository", error)
        }
        let signature = await GitIdentity.signature(for: repo)

        // 1. Keep uncommitted work in the history, on its own commit.
        switch repo.status() {
        case .success(let entries) where !entries.isEmpty:
            if case .failure(let error) = repo.addAll() { return fail("couldn't stage uncommitted changes", error) }
            if case .failure(let error) = repo.commit(message: savingMessage, signature: signature) {
                return fail("couldn't save uncommitted changes", error)
            }
        case .success:
            break
        case .failure(let error):
            return fail("couldn't read the site's changes", error)
        }

        // 2. Write the target's files over the current ones.
        let head: Commit
        switch repo.HEAD().flatMap({ repo.commit($0.oid) }) {
        case .success(let found): head = found
        case .failure(let error): return fail("couldn't read the current commit", error)
        }
        if head.tree.oid == target.tree.oid { return .success(nil) }
        let current: [String: TreeFile]
        let wanted: [String: TreeFile]
        switch (files(in: head.tree.oid, repo), files(in: target.tree.oid, repo)) {
        case (.success(let a), .success(let b)):
            current = a
            wanted = b
        case (.failure(let error), _), (_, .failure(let error)): return fail("couldn't read the site's files", error)
        }
        let plan = plan(from: current, to: wanted)
        // Read every file first, so a missing blob fails before anything on disk changes.
        var contents: [String: Data] = [:]
        for path in plan.write {
            guard let file = wanted[path], let blobID = OID(string: file.blob) else { return fail("couldn't read \(path)") }
            switch repo.blob(blobID) {
            case .success(let blob): contents[path] = blob.data
            case .failure(let error): return fail("couldn't read \(path)", error)
            }
        }
        // A failure part-way puts every file back as the current commit has it, so the site's
        // files are never left a mix of the two versions.
        func rollBack(_ what: String, _ error: NSError? = nil) -> Result<String?, Failure> {
            let forced = repo.checkout(strategy: .force)
            for path in plan.write where current[path] == nil {
                try? FileManager.default.removeItem(at: siteDirectory.appendingPathComponent(path))
            }
            if case .failure(let checkoutError) = forced {
                return fail(what + (error.map { ": \($0.localizedDescription)" } ?? "")
                            + "; and putting the files back failed", checkoutError)
            }
            return fail(what, error)
        }
        let fileManager = FileManager.default
        for path in plan.delete {
            // `remove(path:)` takes a literal path (`git_index_remove_bypath`) and deletes the file.
            if case .failure(let error) = repo.remove(path: path) {
                return rollBack("couldn't remove \(path)", error)
            }
        }
        for path in plan.write {
            guard let file = wanted[path], let data = contents[path] else { return rollBack("couldn't read \(path)") }
            let url = siteDirectory.appendingPathComponent(path)
            do {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil || fileManager.fileExists(atPath: url.path) {
                    try fileManager.removeItem(at: url)
                }
                if file.mode == symlinkMode {
                    try fileManager.createSymbolicLink(atPath: url.path, withDestinationPath: String(decoding: data, as: UTF8.self))
                } else {
                    try data.write(to: url)
                    try fileManager.setAttributes(
                        [.posixPermissions: file.mode == executableMode ? 0o755 : 0o644], ofItemAtPath: url.path)
                }
            } catch {
                return rollBack("couldn't write \(path): \(error.localizedDescription)")
            }
            // `add(path:)` takes a pathspec, so `[slug].astro` is escaped to match only itself.
            if case .failure(let error) = repo.add(path: EditImportPlan.literalPathspec(path)) {
                return rollBack("couldn't stage \(path)", error)
            }
        }

        // 3. Commit.
        switch repo.commit(message: message, signature: signature) {
        case .success(let created): return .success(created.oid.description)
        case .failure(let error): return rollBack("couldn't commit the restored files", error)
        }
    }

    /// Every file in a tree, by path. Submodules are left out: their content isn't the site's.
    private static func files(in treeID: OID, _ repo: Repository, prefix: String = "") -> Result<[String: TreeFile], NSError> {
        repo.tree(treeID).flatMap { tree in
            var result: [String: TreeFile] = [:]
            for (name, entry) in tree.entries {
                let path = prefix + name
                switch entry.object {
                case .tree(let subtree):
                    switch files(in: subtree, repo, prefix: path + "/") {
                    case .success(let nested): result.merge(nested) { $1 }
                    case .failure(let error): return .failure(error)
                    }
                case .blob(let blob):
                    result[path] = TreeFile(blob: blob.description, mode: entry.attributes)
                case .commit, .tag:
                    continue
                }
            }
            return .success(result)
        }
    }
}
#endif
