#if canImport(Darwin)
import Clibgit2
import Foundation
import SwiftGit2

/// ``SharedCopy``'s steps with libgit2, for the app on a Mac. Its sandbox can't start the `git`
/// program (#640).
///
/// - Important: The shared copy must be on a server. To a folder on the same computer, libgit2 writes
///   without a comparison, so two people who send in the same moment could both be told that it worked.
struct LibGit2SharedCopyEngine: SharedCopyEngine {
    var tokenProvider: InProcessGit.TokenProvider = InProcessGit.defaultTokenProvider

    func clone(from address: String, to directory: URL) async throws {
        guard let url = URL(string: address) else { throw SharedCopyFailure(reason: "\(address) isn't an address") }
        await log("getting a first copy of \(address)…")
        let secret = await artifactsSecret(for: address, scope: .read)
        try await work { [tokenProvider] in
            let credentials = try InProcessGit.credentials(forRemoteURL: address, tokenProvider: tokenProvider, artifacts: secret)
                .mapError { SharedCopyFailure(reason: $0.text) }.get()
            _ = try Repository.clone(from: url, to: directory, credentials: credentials)
                .mapError { SharedCopyFailure(reason: InProcessGit.pushFailureDetail($0, remoteURL: address)) }.get()
        }
    }

    func fetch(in directory: URL) async throws {
        await log("getting what is new in the shared copy…")
        let secret = await InProcessGit.artifactsSecret(in: directory, scope: .read)
        try await work { [tokenProvider] in
            let (repository, remote, credentials) = try Self.origin(of: directory, tokenProvider: tokenProvider, artifacts: secret)
            try repository.fetch(remote, credentials: credentials)
                .mapError { SharedCopyFailure(reason: InProcessGit.pushFailureDetail($0, remoteURL: remote.URL)) }.get()
        }
    }

    func version(of reference: String, in directory: URL) async throws -> SharedCopyVersion? {
        try await work {
            let repository = try Self.open(directory)
            var oid = git_oid()
            let result = git_reference_name_to_id(&oid, repository.pointer, reference)
            // HEAD of a new repository names a branch that doesn't exist yet.
            if result == GIT_ENOTFOUND.rawValue { return nil }
            try Self.check(result, "git_reference_name_to_id")
            return SharedCopyVersion(OID(oid).description)
        }
    }

    func tree(of version: SharedCopyVersion, in directory: URL) async throws -> String {
        try await work {
            try Self.withTree(of: version, in: Self.open(directory)) { OID(git_tree_id($0).pointee).description }
        }
    }

    func changes(from old: SharedCopyVersion?, to new: SharedCopyVersion, in directory: URL) async throws -> [SharedCopyChange] {
        try await work {
            let repository = try Self.open(directory)
            return try Self.withTree(of: new, in: repository) { newTree in
                guard let old else { return try Self.changes(from: nil, to: newTree, in: repository) }
                return try Self.withTree(of: old, in: repository) { try Self.changes(from: $0, to: newTree, in: repository) }
            }
        }
    }

    func contents(of path: String, at version: SharedCopyVersion, in directory: URL) async throws -> Data? {
        try await work {
            let repository = try Self.open(directory)
            return try Self.withTree(of: version, in: repository) { tree in
                var entry: OpaquePointer?
                let found = git_tree_entry_bypath(&entry, tree, path)
                if found == GIT_ENOTFOUND.rawValue { return nil }
                try Self.check(found, "git_tree_entry_bypath")
                defer { git_tree_entry_free(entry) }
                var blob: OpaquePointer?
                try Self.check(git_blob_lookup(&blob, repository.pointer, git_tree_entry_id(entry)), "git_blob_lookup")
                defer { git_blob_free(blob) }
                let size = Int(git_blob_rawsize(blob))
                guard size > 0, let bytes = git_blob_rawcontent(blob) else { return Data() }
                return Data(bytes: bytes, count: size)
            }
        }
    }

    func commit(
        filesOf saved: SharedCopyVersion, after parent: SharedCopyVersion?, message: String, author: SharedCopyAuthor, in directory: URL
    ) async throws -> SharedCopyVersion {
        try await work {
            let repository = try Self.open(directory)
            return try Self.withTree(of: saved, in: repository) { tree in
                var signature: UnsafeMutablePointer<git_signature>?
                try Self.check(git_signature_now(&signature, author.name, author.email), "git_signature_now")
                defer { git_signature_free(signature) }
                let parentCommit = try parent.map { try Self.commit($0, in: repository) }
                defer { if let parentCommit { git_commit_free(parentCommit) } }
                let parents: ContiguousArray<OpaquePointer?> = parentCommit.map { [$0] } ?? []
                var oid = git_oid()
                let result = parents.withUnsafeBufferPointer { parents in
                    // No name of a branch: the version is saved, and no branch moves to it.
                    git_commit_create(
                        &oid, repository.pointer, nil, signature, signature, "UTF-8", message + "\n", tree,
                        parents.count, UnsafeMutablePointer(mutating: parents.baseAddress))
                }
                try Self.check(result, "git_commit_create")
                guard let version = SharedCopyVersion(OID(oid).description) else { throw SharedCopyFailure(reason: "git_commit_create gave no version") }
                return version
            }
        }
    }

    func push(_ version: SharedCopyVersion, in directory: URL) async throws {
        await log("sending version \(version.id.prefix(7))…")
        let secret = await InProcessGit.artifactsSecret(in: directory, scope: .write)
        try await work { [tokenProvider] in
            let (repository, remote, credentials) = try Self.origin(of: directory, tokenProvider: tokenProvider, artifacts: secret)
            try repository.push(remoteName: "origin", refspec: "\(version):refs/heads/\(SharedCopy.branch)", credentials: credentials)
                .mapError { SharedCopyFailure(reason: InProcessGit.pushFailureDetail($0, remoteURL: remote.URL)) }.get()
        }
    }

    func record(_ version: SharedCopyVersion, in directory: URL) async throws {
        try await work {
            let repository = try Self.open(directory)
            var oid = try Self.oid(version)
            var reference: OpaquePointer?
            try Self.check(
                git_reference_create(&reference, repository.pointer, SharedCopy.trackingRef, &oid, 1, "shared copy"), "git_reference_create")
            git_reference_free(reference)
        }
    }

    // MARK: libgit2

    /// Runs blocking libgit2 work off the cooperative pool, and writes what failed to the log.
    private func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        let result = await InProcessGit.offPool { Result { try body() } }
        if case .failure(let error) = result {
            await LogCenter.shared.append(
                source: SharedCopyEngines.logSource, stream: .stderr, text: (error as? SharedCopyFailure)?.reason ?? "\(error)")
        }
        return try result.get()
    }

    private func log(_ text: String) async {
        await LogCenter.shared.append(source: SharedCopyEngines.logSource, stream: .stdout, text: text)
    }

    /// The password for a first copy from Cloudflare. ``InProcessGit`` has the same for a repository
    /// that exists.
    private func artifactsSecret(for address: String, scope: HTTPArtifactsClient.TokenScope) async -> ArtifactsGitSecret? {
        guard let remote = ArtifactsRemote(remoteURL: address) else { return nil }
        return await ArtifactsGitAccess.live.secret(for: remote, scope: scope)
    }

    private static func open(_ directory: URL) throws -> Repository {
        SwiftGit2Bootstrap.ensureInitialized
        return try Repository.at(directory).mapError { SharedCopyFailure(reason: InProcessGit.errorText($0)) }.get()
    }

    private static func origin(
        of directory: URL, tokenProvider: InProcessGit.TokenProvider, artifacts: ArtifactsGitSecret?
    ) throws -> (Repository, Remote, Credentials) {
        let repository = try open(directory)
        let remote = try repository.remote(named: "origin").mapError { SharedCopyFailure(reason: InProcessGit.errorText($0)) }.get()
        let credentials = try InProcessGit.credentials(forRemoteURL: remote.URL, tokenProvider: tokenProvider, artifacts: artifacts)
            .mapError { SharedCopyFailure(reason: $0.text) }.get()
        return (repository, remote, credentials)
    }

    private static func check(_ result: Int32, _ call: String) throws {
        guard result != GIT_OK.rawValue else { return }
        let detail = git_error_last().flatMap { $0.pointee.message }.map { String(cString: $0) }
        throw SharedCopyFailure(reason: "\(call) failed (\(result))" + (detail.map { ": \($0)" } ?? ""))
    }

    private static func oid(_ version: SharedCopyVersion) throws -> git_oid {
        var oid = git_oid()
        try check(git_oid_fromstr(&oid, version.id), "git_oid_fromstr")
        return oid
    }

    /// The caller frees it.
    private static func commit(_ version: SharedCopyVersion, in repository: Repository) throws -> OpaquePointer {
        var oid = try oid(version)
        var commit: OpaquePointer?
        try check(git_commit_lookup(&commit, repository.pointer, &oid), "git_commit_lookup")
        guard let commit else { throw SharedCopyFailure(reason: "git_commit_lookup gave no version") }
        return commit
    }

    private static func withTree<T>(
        of version: SharedCopyVersion, in repository: Repository, _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        let commit = try commit(version, in: repository)
        defer { git_commit_free(commit) }
        var tree: OpaquePointer?
        try check(git_commit_tree(&tree, commit), "git_commit_tree")
        guard let tree else { throw SharedCopyFailure(reason: "git_commit_tree gave no files") }
        defer { git_tree_free(tree) }
        return try body(tree)
    }

    private static func changes(from old: OpaquePointer?, to new: OpaquePointer, in repository: Repository) throws -> [SharedCopyChange] {
        var options = git_diff_options()
        try check(git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION)), "git_diff_options_init")
        var diff: OpaquePointer?
        try check(git_diff_tree_to_tree(&diff, repository.pointer, old, new, &options), "git_diff_tree_to_tree")
        defer { git_diff_free(diff) }
        return (0..<git_diff_num_deltas(diff)).compactMap { index in
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { return nil }
            let kind: SharedCopyChange.Kind = switch delta.status {
            case GIT_DELTA_ADDED: .added
            case GIT_DELTA_DELETED: .deleted
            default: .changed
            }
            let path = kind == .deleted ? delta.old_file.path : delta.new_file.path
            return path.map { SharedCopyChange(path: String(cString: $0), kind: kind) }
        }
    }
}
#endif
