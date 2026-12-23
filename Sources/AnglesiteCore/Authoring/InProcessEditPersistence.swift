import Foundation
#if canImport(Darwin)
import Darwin
import SwiftGit2

/// Imports the one committed overlay edit exported by a container without executing host tools.
/// `/usr/bin/git` is unavailable to the sandboxed MAS app (#640), so this deliberately uses the
/// already-linked libgit2 wrapper. Only the files the edit touches are written and committed, so
/// unrelated uncommitted work in `Source/` is left alone; an edit that overlaps such work is
/// refused rather than allowed to overwrite it (#2251).
public enum InProcessEditPersistence {
    /// Imports the guest's exported edit (a thin git bundle carrying exactly one commit) into
    /// the canonical `Source/` repository: writes the files it adds, changes or removes, stages
    /// exactly those, and commits them under the host's identity (via `GitIdentity`, since the
    /// sandboxed app can't read `~/.gitconfig` — #969).
    ///
    /// Refused — leaving `HEAD`, the index and the worktree as they were — when `EditImportPlan`
    /// says so: an edited file also has uncommitted host changes, an edited file changed on the
    /// host since the commit the edit was made against, or something is staged. Those refusals
    /// throw ``SiteRuntimePersistenceError/setAside(paths:reason:)``; `ContainerEditExport` then
    /// keeps a copy of the change and puts the preview back. Unrelated host changes, committed or
    /// not, no longer refuse: the edit is replayed on top of them. A file the host already has
    /// exactly as the edit left it counts as saved.
    ///
    /// The whole libgit2 sequence runs on a detached task — unbundling and tree
    /// materialization are blocking file I/O that must not park a cooperative-pool thread.
    ///
    /// - Parameters:
    ///   - bundleURL: The bundle file exported by the container runtime.
    ///   - commit: The full OID the caller expects the bundle to carry; a mismatch is refused
    ///     so a stale or tampered export can't land as a different edit.
    ///   - sourceDirectory: The site's canonical `Source/` git repository.
    /// - Throws: ``ContainerEditExport/MissingBase`` when the repository lacks the commit the edit
    ///   is built on, or ``ContainerEditExport/OutsideChange`` for a commit that isn't an edit.
    ///   Otherwise ``SiteRuntimePersistenceError``: `setAside` for an overlap, or
    ///   ``SiteRuntimePersistenceError/syncFailed(_:)`` with a human-readable reason.
    public static func importBundle(_ bundleURL: URL, commit: String, into sourceDirectory: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            // A change the app has saved and not committed yet would look like another app's work, and
            // set this edit aside; so would a file staged while the import runs.
            await SettingsCommitter.settled(in: sourceDirectory)
            try await SiteHistoryQueue.run(in: sourceDirectory) {
                try await performImport(bundleURL, commit: commit, into: sourceDirectory)
            }
        }.value
    }

    private static func performImport(_ bundleURL: URL, commit: String, into sourceDirectory: URL) async throws {
        SwiftGit2Bootstrap.ensureInitialized
        let canonical = try result(Repository.at(sourceDirectory))
        let head = try result(canonical.HEAD())
        // Unpack the guest's pack straight into this repository's object database (a fork
        // addition: libgit2 has no bundle support — Anglesite/SwiftGit2#4, #988). The pack is thin
        // (exported `^parent`), so it resolves only against a repository that already has the
        // edit's base commit. When it doesn't, an earlier edit never got here (#2589), and
        // `ContainerEditExport` saves that one first. A refused import leaves the guest's objects
        // behind unreferenced — HEAD, the index and the worktree are untouched — and
        // `git gc --auto` reaps them later.
        for base in ContainerEditExport.requiredCommits(ofBundle: try Data(contentsOf: bundleURL)) {
            guard let oid = OID(string: base), case .success = canonical.commit(oid) else {
                throw ContainerEditExport.MissingBase(commit: base)
            }
        }
        let exported = try result(canonical.unbundle(at: bundleURL))
        guard exported.references.count == 1, let exportedCommit = exported.references.values.first else {
            throw SiteRuntimePersistenceError.syncFailed("exported bundle did not carry exactly one ref")
        }
        guard exportedCommit.description == commit else {
            throw SiteRuntimePersistenceError.syncFailed("exported commit did not match the requested edit")
        }
        let guestCommit = try result(canonical.commit(exportedCommit))
        guard guestCommit.parents.count == 1 else {
            throw SiteRuntimePersistenceError.syncFailed("exported edit is not a single change")
        }
        // The host's own content on its way back, so there's nothing to save. Writing it would undo
        // the other app's work if that app has changed the file again since; the edit built on it
        // is checked against it instead.
        if guestCommit.message.trimmingCharacters(in: .whitespacesAndNewlines) == ContainerEditExport.OutsideChange.subject {
            throw ContainerEditExport.OutsideChange()
        }
        let base = guestCommit.parents[0].oid

        let guestTree = try result(canonical.object(from: guestCommit.tree)).asTree()
        let headTree = try result(canonical.object(from: try result(canonical.commit(head.oid)).tree)).asTree()

        // What the edit changes, relative to the commit it was made against — less any file the
        // host already has exactly as the edit left it (the same change made both ways, or an
        // earlier import of this edit), which needs nothing written and can't conflict.
        var edited = Set<String>()
        for delta in try result(canonical.diff(for: guestCommit)).deltas {
            if let path = delta.oldFile?.path { edited.insert(path) }
            if let path = delta.newFile?.path { edited.insert(path) }
        }
        for path in edited where try entry(at: path, in: guestTree, repo: canonical) == entry(at: path, in: headTree, repo: canonical) {
            edited.remove(path)
        }

        // The host's uncommitted work.
        var dirty = Set<String>()
        var hasStaged = false
        for entry in try result(canonical.status()) {
            if entry.headToIndex != nil { hasStaged = true }
            for delta in [entry.headToIndex, entry.indexToWorkDir].compactMap({ $0 }) {
                if let path = delta.oldFile?.path { dirty.insert(path) }
                if let path = delta.newFile?.path { dirty.insert(path) }
            }
        }

        var changedSinceBase = Set<String>()
        if head.oid != base {
            // Another commit landed on the host after the container was hydrated. Replaying the
            // edit is safe only where the host still has the edit's base version of each file.
            let baseTree = try result(canonical.object(from: try result(canonical.commit(base)).tree)).asTree()
            for path in edited where try entry(at: path, in: baseTree, repo: canonical) != entry(at: path, in: headTree, repo: canonical) {
                changedSinceBase.insert(path)
            }
        }

        switch EditImportPlan.verdict(edited: edited, dirty: dirty, hasStaged: hasStaged, changedSinceBase: changedSinceBase) {
        case .apply: break
        case .blockedByOutsideEdits(let paths): throw SiteRuntimePersistenceError.setAside(paths: paths, reason: .outsideEdits)
        case .blockedByNewerChanges(let paths): throw SiteRuntimePersistenceError.setAside(paths: paths, reason: .newerChanges)
        case .blockedByStagedChanges: throw SiteRuntimePersistenceError.setAside(paths: edited.sorted(), reason: .stagedChanges)
        }
        // Already on the host in full: nothing to write or commit.
        guard !edited.isEmpty else { return }

        // Resolved before anything is written: a signature failure after the writes would leave the
        // edit uncommitted in the worktree (#969). `GitIdentity` falls back to the app's identity.
        let signature = await GitIdentity.signature(for: canonical)

        var touched: [String] = []
        do {
            for path in edited.sorted() {
                touched.append(path)
                let file = sourceDirectory.appendingPathComponent(path)
                if let entry = try entry(at: path, in: guestTree, repo: canonical) {
                    guard case .blob = entry.object else {
                        throw SiteRuntimePersistenceError.syncFailed("overlay edit contains an unsupported git object")
                    }
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try result(canonical.object(from: entry.object)).asBlob().data.write(to: file, options: .atomic)
                    _ = chmod(file.path, entry.attributes == 0o100755 ? 0o755 : 0o644)
                    // `add(path:)` matches a pathspec: escape it so `[slug].astro` means that file.
                    _ = try result(canonical.add(path: EditImportPlan.literalPathspec(path)))
                } else if canonical.headHasEntry(atPath: path) {
                    _ = try result(canonical.remove(path: path))
                } else {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            _ = try result(canonical.commit(message: guestCommit.message, signature: signature))
        } catch {
            // Put every touched path back as HEAD has it, so a failed import never leaves a
            // half-written edit behind (which would then block every later save as an overlap).
            for path in touched {
                if canonical.headHasEntry(atPath: path) {
                    _ = canonical.restorePathFromHEAD(EditImportPlan.literalPathspec(path))
                } else {
                    _ = canonical.remove(path: path)
                    try? FileManager.default.removeItem(at: sourceDirectory.appendingPathComponent(path))
                }
            }
            throw error
        }
    }

    /// The entry at `path` in `tree`, or `nil` if there's nothing there. Two entries for the same
    /// path compare equal exactly when they point at the same object with the same mode.
    private static func entry(at path: String, in tree: Tree, repo: Repository) throws -> Tree.Entry? {
        var current = tree
        let components = path.split(separator: "/").map(String.init)
        for (index, name) in components.enumerated() {
            guard let entry = current.entries[name] else { return nil }
            if index == components.count - 1 { return entry }
            guard case .tree = entry.object else { return nil }
            current = try result(repo.object(from: entry.object)).asTree()
        }
        return nil
    }

    private static func result<T>(_ value: Result<T, NSError>) throws -> T {
        switch value { case .success(let value): value; case .failure(let error): throw SiteRuntimePersistenceError.syncFailed(error.localizedDescription) }
    }
}

private extension ObjectType {
    func asTree() throws -> Tree { guard let tree = self as? Tree else { throw SiteRuntimePersistenceError.syncFailed("expected git tree") }; return tree }
    func asCommit() throws -> Commit { guard let commit = self as? Commit else { throw SiteRuntimePersistenceError.syncFailed("expected git commit") }; return commit }
    func asBlob() throws -> Blob { guard let blob = self as? Blob else { throw SiteRuntimePersistenceError.syncFailed("expected git blob") }; return blob }
}
#endif
