#if canImport(Darwin)
import Clibgit2
import Foundation
import SwiftGit2
import Synchronization

/// ``SharedCopy``'s steps with libgit2, for the app on a Mac. Its sandbox can't start the `git`
/// program (#640).
///
/// - Important: The shared copy must be on a server. To a folder on the same computer, libgit2 writes
///   without a comparison, so two people who send in the same moment could both be told that it worked.
struct LibGit2SharedCopyEngine: SharedCopyEngine {
    var tokenProvider: InProcessGit.TokenProvider = InProcessGit.defaultTokenProvider

    var withoutUserInteraction: any SharedCopyEngine {
        LibGit2SharedCopyEngine(tokenProvider: { try PlatformSecretStore.make().withoutUserInteraction.readGitHubToken() })
    }

    func clone(from address: String, to directory: URL) async throws {
        guard let url = URL(string: address) else { throw SharedCopyFailure(reason: "\(address) isn't an address") }
        await log("getting a first copy of \(address)…")
        let secret = await artifactsSecret(for: address, scope: .read)
        let stop = Stop()
        try await withTaskCancellationHandler {
            try await work { [tokenProvider] in
                // First, because it sets the limits for a connection that stops answering (#2406).
                SwiftGit2Bootstrap.ensureInitialized
                let credentials = try Self.credentials(for: address, tokenProvider: tokenProvider, artifacts: secret)
                try Self.clone(from: url, to: directory, download: Download(credentials: credentials, stop: stop))
            }
        } onCancel: {
            stop.isOn.withLock { $0 = true }
        }
    }

    /// Ends a download from another thread.
    private final class Stop: Sendable {
        let isOn = Mutex(false)
    }

    /// What the callbacks of one first copy need.
    private final class Download {
        let credentials: Credentials
        let stop: Stop
        var attempts = 0

        init(credentials: Credentials, stop: Stop) {
            self.credentials = credentials
            self.stop = stop
        }

        var isStopped: Bool { stop.isOn.withLock { $0 } }
    }

    /// `Repository.clone`, with a stop: a first copy can be some gigabytes, and a person who cancels
    /// must not wait for the rest of it.
    private static func clone(from url: URL, to directory: URL, download: Download) throws {
        var options = git_clone_options()
        try check(git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION)), "git_clone_options_init")
        options.checkout_opts.checkout_strategy = GIT_CHECKOUT_NONE.rawValue
        options.fetch_opts.callbacks.payload = Unmanaged.passUnretained(download).toOpaque()
        options.fetch_opts.callbacks.transfer_progress = { _, payload in
            guard let payload else { return 0 }
            return Unmanaged<Download>.fromOpaque(payload).takeUnretainedValue().isStopped ? GIT_EUSER.rawValue : 0
        }
        options.fetch_opts.callbacks.credentials = { credential, _, _, _, payload in
            guard let payload else { return GIT_EUSER.rawValue }
            let download = Unmanaged<Download>.fromOpaque(payload).takeUnretainedValue()
            // The same answer again doesn't help: the server refused it.
            download.attempts += 1
            guard download.attempts == 1 else { return GIT_EAUTH.rawValue }
            guard case .plaintext(let user, let password) = download.credentials else { return git_cred_default_new(credential) }
            return git_cred_userpass_plaintext_new(credential, user, password)
        }
        var repository: OpaquePointer?
        let result = withExtendedLifetime(download) { git_clone(&repository, url.absoluteString, directory.path, &options) }
        defer { git_repository_free(repository) }
        if result != GIT_OK.rawValue, download.isStopped { throw CancellationError() }
        if result == GIT_EAUTH.rawValue { throw SharedCopyFailure(reason: "the server didn't accept the sign-in") }
        try check(result, "git_clone")
        // What the `git` program sets for each copy that it makes on a Mac. A Mac can give "é" as two
        // characters, and the versions have it as one. Without this, `git` takes that for another file.
        try set("core.precomposeunicode", in: directory)
    }

    func writeFiles(in directory: URL) async throws {
        try await work {
            var options = git_checkout_options()
            try Self.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)), "git_checkout_options_init")
            options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
            let repository = try Self.open(directory)
            // The repository closes when nothing holds it, also while libgit2 still works with it.
            try withExtendedLifetime(repository) {
                try Self.check(git_checkout_head(repository.pointer, &options), "git_checkout_head")
            }
        }
    }

    func fetch(in directory: URL) async throws {
        await log("getting what is new in the shared copy…")
        let secret = await InProcessGit.artifactsSecret(in: directory, scope: .read)
        try await work { [tokenProvider] in
            try Self.forgetsDeletedBranches(in: directory)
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
            guard let version = SharedCopyVersion(OID(oid).description) else { return nil }
            git_commit_free(try Self.commit(version, in: repository))
            return version
        }
    }

    func isVersion(_ version: SharedCopyVersion, in newer: SharedCopyVersion, in directory: URL) async throws -> Bool {
        if version == newer { return true }
        return try await work {
            let repository = try Self.open(directory)
            var ancestor = try Self.oid(version), descendant = try Self.oid(newer)
            let result = git_graph_descendant_of(repository.pointer, &descendant, &ancestor)
            if result < 0 { try Self.check(result, "git_graph_descendant_of") }
            return result == 1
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
                // No name of a branch: the version is saved, and no branch moves to it.
                try Self.commit(tree: tree, after: parent, message: message, author: author, movesHead: false, in: repository)
            }
        }
    }

    private static func commit(
        tree: OpaquePointer, after parent: SharedCopyVersion?, message: String, author: SharedCopyAuthor, movesHead: Bool,
        in repository: Repository
    ) throws -> SharedCopyVersion {
        var signature: UnsafeMutablePointer<git_signature>?
        try check(git_signature_now(&signature, author.name, author.email), "git_signature_now")
        defer { git_signature_free(signature) }
        let parentCommit = try parent.map { try commit($0, in: repository) }
        defer { if let parentCommit { git_commit_free(parentCommit) } }
        let parents: ContiguousArray<OpaquePointer?> = parentCommit.map { [$0] } ?? []
        var oid = git_oid()
        let result = parents.withUnsafeBufferPointer { parents in
            git_commit_create(
                &oid, repository.pointer, movesHead ? "HEAD" : nil, signature, signature, "UTF-8", message + "\n", tree,
                parents.count, UnsafeMutablePointer(mutating: parents.baseAddress))
        }
        try check(result, "git_commit_create")
        guard let version = SharedCopyVersion(OID(oid).description) else { throw SharedCopyFailure(reason: "git_commit_create gave no version") }
        return version
    }

    func publishes(after old: SharedCopyVersion?, upTo new: SharedCopyVersion, limit: Int, in directory: URL) async throws -> [SharedCopyPublish] {
        try await work {
            let repository = try Self.open(directory)
            var walk: OpaquePointer?
            try Self.check(git_revwalk_new(&walk, repository.pointer), "git_revwalk_new")
            defer { git_revwalk_free(walk) }
            var first = try Self.oid(new)
            try Self.check(git_revwalk_push(walk, &first), "git_revwalk_push")
            if let old {
                var last = try Self.oid(old)
                try Self.check(git_revwalk_hide(walk, &last), "git_revwalk_hide")
            }
            var publishes: [SharedCopyPublish] = [], oid = git_oid()
            while publishes.count < limit {
                let result = git_revwalk_next(&oid, walk)
                if result == GIT_ITEROVER.rawValue { break }
                try Self.check(result, "git_revwalk_next")
                guard let version = SharedCopyVersion(OID(oid).description) else { continue }
                let commit = try Self.commit(version, in: repository)
                defer { git_commit_free(commit) }
                guard let author = git_commit_author(commit)?.pointee else { continue }
                publishes.append(SharedCopyPublish(
                    version: version, author: author.name.map { String(cString: $0) } ?? "",
                    date: Date(timeIntervalSince1970: TimeInterval(author.when.time)),
                    message: git_commit_summary(commit).map { String(cString: $0) } ?? ""))
            }
            return publishes
        }
    }

    func save(written: [String], deleted: [String], message: String, author: SharedCopyAuthor, in directory: URL) async throws -> SharedCopyVersion {
        guard let saved = try await version(of: "HEAD", in: directory) else { throw SharedCopyFailure(reason: "there is no version to save on") }
        return try await work {
            let repository = try Self.open(directory)
            // An index of its own has only these files on top of `HEAD`, so nothing else that is staged goes in.
            var index: OpaquePointer?
            try Self.check(git_index_new(&index), "git_index_new")
            defer { git_index_free(index) }
            try Self.withTree(of: saved, in: repository) { try Self.check(git_index_read_tree(index, $0), "git_index_read_tree") }
            var staged: OpaquePointer?
            try Self.check(git_repository_index(&staged, repository.pointer), "git_repository_index")
            defer { git_index_free(staged) }
            for path in deleted {
                for list in [index, staged] {
                    let result = git_index_remove_bypath(list, path)
                    if result != GIT_ENOTFOUND.rawValue { try Self.check(result, "git_index_remove_bypath") }
                }
            }
            for path in written {
                try Self.check(git_index_add_bypath(staged, path), "git_index_add_bypath")
                guard let entry = git_index_get_bypath(staged, path, 0) else { throw SharedCopyFailure(reason: "\(path) can't be saved") }
                try Self.check(git_index_add(index, entry), "git_index_add")
            }
            try Self.check(git_index_write(staged), "git_index_write")
            var treeID = git_oid()
            try Self.check(git_index_write_tree_to(&treeID, index, repository.pointer), "git_index_write_tree_to")
            var tree: OpaquePointer?
            try Self.check(git_tree_lookup(&tree, repository.pointer, &treeID), "git_tree_lookup")
            guard let tree else { throw SharedCopyFailure(reason: "git_tree_lookup gave no files") }
            defer { git_tree_free(tree) }
            let isSame = try Self.withTree(of: saved, in: repository) { OID(git_tree_id($0).pointee) == OID(treeID) }
            return isSame ? saved : try Self.commit(tree: tree, after: saved, message: message, author: author, movesHead: true, in: repository)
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
        if case .failure(let error) = result, !(error is CancellationError) {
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
        return (repository, remote, try credentials(for: remote.URL, tokenProvider: tokenProvider, artifacts: artifacts))
    }

    /// The access for one server. The address of a shared copy can come from another person, so the
    /// app's GitHub token goes only to GitHub, and only over HTTPS.
    static func credentials(
        for address: String, tokenProvider: InProcessGit.TokenProvider, artifacts: ArtifactsGitSecret?
    ) throws -> Credentials {
        guard SharedCopyEngines.isGitHub(address) || ArtifactsRemote.isArtifactsHost(ofRemoteURL: address) else { return .default }
        return try InProcessGit.credentials(forRemoteURL: address, tokenProvider: tokenProvider, artifacts: artifacts)
            .mapError { SharedCopyFailure(reason: $0.text) }.get()
    }

    /// Sets what `git fetch --prune` does for `origin`. libgit2 reads it when it opens the remote.
    private static func forgetsDeletedBranches(in directory: URL) throws {
        try set("remote.origin.prune", in: directory)
    }

    /// Turns a setting of the copy on.
    private static func set(_ name: String, in directory: URL) throws {
        let repository = try open(directory)
        var config: OpaquePointer?
        try check(git_repository_config(&config, repository.pointer), "git_repository_config")
        defer { git_config_free(config) }
        try check(git_config_set_bool(config, name, 1), "git_config_set_bool")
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
        // A file that became a link is one change, and not a file that went and one that came.
        options.flags |= GIT_DIFF_INCLUDE_TYPECHANGE.rawValue
        var diff: OpaquePointer?
        try check(git_diff_tree_to_tree(&diff, repository.pointer, old, new, &options), "git_diff_tree_to_tree")
        defer { git_diff_free(diff) }
        return try (0..<git_diff_num_deltas(diff)).compactMap { index in
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { return nil }
            let kind: SharedCopyChange.Kind = switch delta.status {
            case GIT_DELTA_ADDED: .added
            case GIT_DELTA_DELETED: .deleted
            default: .changed
            }
            // A name that isn't UTF-8 can't be asked for again, so it must not look like another name.
            guard let bytes = kind == .deleted ? delta.old_file.path : delta.new_file.path, let path = String(validatingCString: bytes) else {
                throw SharedCopyFailure(reason: SharedCopyEngines.unreadableNames)
            }
            return SharedCopyChange(path: path, kind: kind, mode: UInt32(kind == .deleted ? delta.old_file.mode : delta.new_file.mode))
        }
    }
}
#endif
