import Foundation
#if canImport(Darwin)
import SwiftGit2
#endif

/// The files that differ between an earlier commit of a site and its current one (#2757).
///
/// Only committed work counts, because that is what a publish builds (#2255). Reads the repository
/// and changes nothing.
enum SourceDiff {
    /// One file whose contents differ.
    struct File: Equatable, Sendable {
        /// The path from the site's `Source/`.
        var path: String
        /// The text at the earlier commit, or `nil` when the file wasn't there. Empty for a file whose
        /// text wasn't asked for.
        var before: String?
        /// The same for the current commit.
        var after: String?
    }

    /// Compares the current commit with `commit`.
    ///
    /// - Parameters:
    ///   - siteDirectory: The site's `Source/`.
    ///   - commit: The earlier commit's ID.
    ///   - readsText: Whether the caller needs the text of the file at a path.
    /// - Returns: The files, sorted by path, or `nil` when the repository, the commit or a text can't
    ///   be read.
    static func files(
        in siteDirectory: URL, since commit: String, readsText: @escaping @Sendable (_ path: String) -> Bool
    ) async -> [File]? {
        #if canImport(Darwin)
        return await InProcessGit.offPool { libgit2Files(in: siteDirectory, since: commit, readsText: readsText) }
        #else
        return await subprocessFiles(in: siteDirectory, since: commit, readsText: readsText)
        #endif
    }

    #if canImport(Darwin)
    /// A blob that differs, by the file's path. `nil` on the side where the file isn't there.
    private struct ChangedBlob {
        let path: String
        let before: OID?
        let after: OID?
    }

    /// The blobs and the folders directly in one tree, by name.
    private struct Folder {
        var blobs: [String: OID] = [:]
        var folders: [String: OID] = [:]
    }

    private static func libgit2Files(
        in siteDirectory: URL, since commit: String, readsText: (String) -> Bool
    ) -> [File]? {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(siteDirectory),
              let oid = OID(string: commit),
              case .success(let earlier) = repo.commit(oid),
              case .success(let headReference) = repo.HEAD(),
              case .success(let head) = repo.commit(headReference.oid)
        else { return nil }
        do {
            return try changedBlobs(from: earlier.tree.oid, to: head.tree.oid, in: repo)
                .sorted { $0.path < $1.path }
                .map { blob in
                    let isRead = readsText(blob.path)
                    func text(_ id: OID) throws -> String {
                        guard isRead else { return "" }
                        return String(decoding: try repo.blob(id).get().data, as: UTF8.self)
                    }
                    return File(path: blob.path, before: try blob.before.map(text), after: try blob.after.map(text))
                }
        } catch {
            return nil
        }
    }

    /// The blobs that differ between two trees. A folder with the same ID in both isn't read, so the
    /// work follows the size of the change and not of the site.
    private static func changedBlobs(
        from earlier: OID?, to current: OID?, in repo: Repository, prefix: String = ""
    ) throws -> [ChangedBlob] {
        guard earlier != current else { return [] }
        let old = try earlier.map { try folder($0, in: repo) } ?? Folder()
        let new = try current.map { try folder($0, in: repo) } ?? Folder()
        var changed: [ChangedBlob] = []
        for name in Set(old.blobs.keys).union(new.blobs.keys) where old.blobs[name] != new.blobs[name] {
            changed.append(ChangedBlob(path: prefix + name, before: old.blobs[name], after: new.blobs[name]))
        }
        for name in Set(old.folders.keys).union(new.folders.keys) {
            changed += try changedBlobs(
                from: old.folders[name], to: new.folders[name], in: repo, prefix: prefix + name + "/")
        }
        return changed
    }

    /// Submodules are left out, as in ``SourceRestore``: their content isn't the site's.
    private static func folder(_ id: OID, in repo: Repository) throws -> Folder {
        var folder = Folder()
        for (name, entry) in try repo.tree(id).get().entries {
            switch entry.object {
            case .blob(let blob): folder.blobs[name] = blob
            case .tree(let subfolder): folder.folders[name] = subfolder
            case .commit, .tag: continue
            }
        }
        return folder
    }
    #else
    private struct GitFailed: Error {}

    // Off-Darwin there's no App Sandbox, so plain subprocess git, as `EnvFileHistory` does.
    private static func git(
        _ arguments: [String], in siteDirectory: URL, logging: ProcessSupervisor.RunLogging = .streamed
    ) async throws -> String {
        let result = try await ProcessSupervisor.shared.run(
            source: "git:changes", executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["git"] + arguments, currentDirectoryURL: siteDirectory, logging: logging)
        guard result.exitCode == 0 else { throw GitFailed() }
        return result.stdout
    }

    private static func subprocessFiles(
        in siteDirectory: URL, since commit: String, readsText: @Sendable (String) -> Bool
    ) async -> [File]? {
        do {
            // `-z`: each file is ":<mode> <mode> <blob> <blob> <status>", NUL, its unquoted path, NUL.
            let raw = try await git(
                ["diff-tree", "-r", "-z", "--raw", "--no-renames", "\(commit)^{tree}", "HEAD^{tree}"], in: siteDirectory)
            let parts = raw.split(separator: "\0").map(String.init)
            var files: [File] = []
            for index in stride(from: 0, to: parts.count - 1, by: 2) {
                let fields = parts[index].split(separator: " ").map(String.init)
                guard fields.count == 5 else { return nil }
                // A change of the file's mode alone, or a submodule.
                guard fields[2] != fields[3], !fields[0].hasSuffix("160000"), fields[1] != "160000" else { continue }
                let path = parts[index + 1]
                let isRead = readsText(path)
                files.append(File(
                    path: path,
                    before: try await text(ofBlob: fields[2], isRead: isRead, in: siteDirectory),
                    after: try await text(ofBlob: fields[3], isRead: isRead, in: siteDirectory)))
            }
            return files.sorted { $0.path < $1.path }
        } catch {
            return nil
        }
    }

    /// `nil` for the all-zero ID, which means that the file isn't there.
    private static func text(ofBlob id: String, isRead: Bool, in siteDirectory: URL) async throws -> String? {
        guard id.contains(where: { $0 != "0" }) else { return nil }
        guard isRead else { return "" }
        return try await git(
            ["cat-file", "blob", id], in: siteDirectory, logging: .redacted(reason: "the text of a page"))
    }
    #endif
}
