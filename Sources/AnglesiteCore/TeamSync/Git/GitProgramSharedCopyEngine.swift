import Foundation

/// ``SharedCopy``'s steps with the `git` program, for Windows and Linux.
///
/// - Note: These systems have no store for the app's secrets yet (``UnavailableSecretStore``, #569).
///   Until they do, a private shared site works there only when the computer's own Git is signed in.
struct GitProgramSharedCopyEngine: SharedCopyEngine {
    /// Reads the GitHub access of the app. It is used only for `github.com`.
    var gitHubToken: @Sendable () throws -> String? = { try PlatformSecretStore.make().readGitHubToken() }
    /// Makes the access to a shared copy on Cloudflare.
    var artifacts = ArtifactsGitAccess.live

    func clone(from address: String, to directory: URL) async throws {
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        // Both settings stay in the new copy, for every other Git program that works in it.
        try await run(
            ["clone", "--quiet", "--no-checkout", "--config", "core.autocrlf=false", "--config", "core.longpaths=true", "--", address, directory.path],
            in: parent, isCopy: false, access: try await access(to: address, scope: .read))
    }

    func writeFiles(in directory: URL) async throws {
        try await run(["reset", "--quiet", "--hard", "HEAD"], in: directory)
    }

    func fetch(in directory: URL) async throws {
        let access = try await access(to: address(in: directory), scope: .read)
        try await run(["fetch", "--quiet", "--no-tags", "--prune", "origin"], in: directory, access: access)
    }

    func version(of reference: String, in directory: URL) async throws -> SharedCopyVersion? {
        // Without the repository itself, "no version" would hide that it is gone.
        try await run(["rev-parse", "--git-dir"], in: directory)
        guard let id = try await run(["rev-parse", "--verify", "--quiet", "--end-of-options", reference], in: directory, allowed: 1) else { return nil }
        // The name is there. Now a version that can't be read is a failure, and not "no version".
        guard let version = SharedCopyVersion(id) else { throw SharedCopyFailure(reason: "\(reference) isn't a version") }
        try await run(["cat-file", "-e", "\(version)^{commit}"], in: directory)
        return version
    }

    func isVersion(_ version: SharedCopyVersion, in newer: SharedCopyVersion, in directory: URL) async throws -> Bool {
        try await run(["merge-base", "--is-ancestor", version.id, newer.id], in: directory, allowed: 1) != nil
    }

    func tree(of version: SharedCopyVersion, in directory: URL) async throws -> String {
        try await run(["rev-parse", "--verify", "\(version)^{tree}"], in: directory) ?? ""
    }

    func changes(from old: SharedCopyVersion?, to new: SharedCopyVersion, in directory: URL) async throws -> [SharedCopyChange] {
        // `-z`: the names as they are, each with a NUL after it. A name that isn't UTF-8 makes the whole
        // list unreadable, and an empty list would say that there are no files or no changes.
        let newTree = try await tree(of: new, in: directory)
        guard let old else {
            // Each is `<mode> <type> <id><tab><path>`.
            let entries = try await output(["ls-tree", "-r", "-z", "--full-tree", new.id], in: directory).split(separator: "\0")
            guard entries.isEmpty == Self.emptyTrees.contains(newTree) else { throw SharedCopyFailure(reason: SharedCopyEngines.unreadableNames) }
            return entries.map { entry in
                SharedCopyChange(path: String(entry[(entry.firstIndex(of: "\t").map(entry.index(after:)) ?? entry.startIndex)...]), kind: .added, mode: Self.mode(entry.prefix(6)))
            }
        }
        // Each change is `:<old mode> <mode> <old id> <id> <status>`, and then the path.
        let parts = try await output(["diff-tree", "-r", "-z", "--no-renames", old.id, new.id], in: directory)
            .split(separator: "\0").map(String.init)
        let oldTree = try await tree(of: old, in: directory)
        guard parts.isEmpty == (oldTree == newTree), parts.count.isMultiple(of: 2) else {
            throw SharedCopyFailure(reason: SharedCopyEngines.unreadableNames)
        }
        return stride(from: 0, to: parts.count, by: 2).map { index in
            let words = parts[index].dropFirst().split(separator: " ")
            let kind: SharedCopyChange.Kind = words.last == "A" ? .added : words.last == "D" ? .deleted : .changed
            return SharedCopyChange(path: parts[index + 1], kind: kind, mode: Self.mode(words[kind == .deleted ? 0 : 1]))
        }
    }

    private static func mode(_ text: Substring) -> UInt32 { UInt32(text, radix: 8) ?? 0 }

    func publishes(after old: SharedCopyVersion?, upTo new: SharedCopyVersion, limit: Int, in directory: URL) async throws -> [SharedCopyPublish] {
        let range = old.map { ["^\($0)"] } ?? []
        let text = try await output(
            ["log", "-z", "--format=%H%x1f%an%x1f%at%x1f%s", "--max-count=\(limit)", new.id] + range + ["--"], in: directory)
        return text.split(separator: "\0").compactMap { entry in
            let fields = entry.split(separator: "\u{1F}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4, let version = SharedCopyVersion(fields[0]), let time = TimeInterval(fields[2]) else { return nil }
            return SharedCopyPublish(version: version, author: fields[1], date: Date(timeIntervalSince1970: time), message: fields[3])
        }
    }

    func save(written: [String], deleted: [String], message: String, author: SharedCopyAuthor, in directory: URL) async throws -> SharedCopyVersion {
        guard let saved = try await version(of: "HEAD", in: directory) else { throw SharedCopyFailure(reason: "there is no version to save on") }
        // A list of its own has only these files on top of `HEAD`, so nothing else that is staged goes in.
        let index = FileManager.default.temporaryDirectory.appendingPathComponent("anglesite-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        let own = ["GIT_INDEX_FILE": index.path]
        try await run(["read-tree", saved.id], in: directory, environment: own)
        for environment in [own, [:]] {
            // Some at a time, because the length of a command has a limit. With `ignoreCase`, Git would
            // keep the old spelling of a file that only got other capital letters.
            for paths in deleted.inGroups(of: 100) {
                try await run(["update-index", "--force-remove", "--"] + paths, in: directory, environment: environment)
            }
            for paths in written.inGroups(of: 100) {
                try await run(
                    ["-c", "core.ignoreCase=false", "--literal-pathspecs", "add", "--force", "--"] + paths, in: directory, environment: environment)
            }
        }
        guard let tree = try await run(["write-tree"], in: directory, environment: own) else { throw SharedCopyFailure(reason: "git write-tree gave no files") }
        if try await tree == self.tree(of: saved, in: directory) { return saved }
        let version = try await commit(tree: tree, after: saved, message: message, author: author, in: directory)
        try await run(["update-ref", "-m", "anglesite", "HEAD", version.id, saved.id], in: directory)
        return version
    }

    /// The ids of a version with no files, in both of Git's forms.
    private static let emptyTrees: Set<String> = [
        "4b825dc642cb6eb9a060e54bf8d69288fbee4904", "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321",
    ]

    func contents(of path: String, at version: SharedCopyVersion, in directory: URL) async throws -> Data? {
        // `<mode> blob <id><tab><path>`. Unlike `rev-parse`, this fails when a folder can't be read.
        let entry = try await output(["--literal-pathspecs", "ls-tree", "-z", "--full-tree", version.id, "--", path], in: directory)
        if entry.isEmpty { return nil }
        let words = entry.prefix { $0 != "\t" }.split(separator: " ")
        guard words.count == 3, words[1] == "blob" else { throw SharedCopyFailure(reason: "\(path) isn't a file") }
        // The program's output is read as text, so the bytes go through a file. `unpack-file` writes
        // them without the changes that a checkout makes.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("anglesite-shared-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let name = try await run(["unpack-file", String(words[2])], in: directory, from: scratch) else {
            throw SharedCopyFailure(reason: "git unpack-file gave no file")
        }
        do {
            return try Data(contentsOf: scratch.appendingPathComponent(name))
        } catch {
            throw SharedCopyFailure(reason: "\(path) can't be read: \(error.localizedDescription)")
        }
    }

    func commit(
        filesOf saved: SharedCopyVersion, after parent: SharedCopyVersion?, message: String, author: SharedCopyAuthor, in directory: URL
    ) async throws -> SharedCopyVersion {
        try await commit(tree: "\(saved)^{tree}", after: parent, message: message, author: author, in: directory)
    }

    private func commit(
        tree: String, after parent: SharedCopyVersion?, message: String, author: SharedCopyAuthor, in directory: URL
    ) async throws -> SharedCopyVersion {
        let result = try await run(
            ["commit-tree", tree, "-m", message] + (parent.map { ["-p", $0.id] } ?? []), in: directory,
            environment: [
                "GIT_AUTHOR_NAME": author.name, "GIT_AUTHOR_EMAIL": author.email,
                "GIT_COMMITTER_NAME": author.name, "GIT_COMMITTER_EMAIL": author.email,
            ])
        guard let version = result.flatMap(SharedCopyVersion.init) else { throw SharedCopyFailure(reason: "git commit-tree gave no version") }
        return version
    }

    func push(_ version: SharedCopyVersion, in directory: URL) async throws {
        let access = try await access(to: address(in: directory), scope: .write)
        try await run(["push", "--quiet", "origin", "\(version):refs/heads/\(SharedCopy.branch)"], in: directory, access: access)
    }

    func record(_ version: SharedCopyVersion, in directory: URL) async throws {
        try await run(["update-ref", SharedCopy.trackingRef, version.id], in: directory)
    }

    // MARK: Access

    /// A password for one server.
    struct Access: Sendable {
        /// The server, as `https://` and its name.
        let server: String
        let user: String
        let password: String
    }

    private func address(in directory: URL) async throws -> String {
        try await run(["remote", "get-url", "origin"], in: directory) ?? ""
    }

    /// The app's access to the server of `address`; `nil` when it has none, so that the computer's own
    /// Git settings count. The address can come from another person, so each password goes only to
    /// the server that it is for.
    func access(to address: String, scope: HTTPArtifactsClient.TokenScope) async throws -> Access? {
        if let remote = ArtifactsRemote(remoteURL: address) {
            let password = try await artifacts.secret(for: remote, scope: scope).result.mapError { SharedCopyFailure(reason: $0.text) }.get()
            // Cloudflare ignores the user name; Git needs one.
            return Access(server: "https://\(remote.accountID)\(ArtifactsRemote.hostSuffix)", user: "x", password: password)
        }
        guard SharedCopyEngines.isGitHub(address), let token = try? gitHubToken(), !token.isEmpty else { return nil }
        return Access(server: "https://github.com", user: "x-access-token", password: token)
    }

    // MARK: The program

    /// Runs `git` and streams its output to the log.
    ///
    /// - Parameters:
    ///   - isCopy: Whether `directory` is the person's copy. `git` then uses only the repository in it,
    ///     and never one in a folder above it.
    ///   - folder: Where `git` runs, when it isn't `directory`.
    ///   - allowed: An exit code that means "there is none".
    /// - Returns: The output without the spaces around it; `nil` for `allowed`.
    @discardableResult
    private func run(
        _ arguments: [String], in directory: URL, isCopy: Bool = true, from folder: URL? = nil, environment: [String: String] = [:],
        access: Access? = nil, allowed: Int32? = nil
    ) async throws -> String? {
        let result = try await start(
            (isCopy ? Self.repository(directory) : []) + arguments, in: folder ?? directory, environment: environment, access: access, logging: nil)
        if result.exitCode == allowed { return nil }
        return try checked(result, arguments).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs a `git` command that lists files. The log gets only how long the list is.
    private func output(_ arguments: [String], in directory: URL) async throws -> String {
        let result = try await start(
            Self.repository(directory) + arguments, in: directory, environment: [:], access: nil, logging: .relayed(via: "SharedCopy"))
        let text = try checked(result, arguments)
        let command = arguments.first { !$0.hasPrefix("-") } ?? ""
        await LogCenter.shared.append(
            source: SharedCopyEngines.logSource, stream: .stdout, text: "git \(command): \(text.utf8.count { $0 == 0 }) names")
        return text
    }

    private static func repository(_ directory: URL) -> [String] {
        ["--git-dir=" + directory.appendingPathComponent(".git").path, "--work-tree=."]
    }

    private func checked(_ result: ProcessSupervisor.RunResult, _ arguments: [String]) throws -> String {
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let command = arguments.first { !$0.hasPrefix("-") } ?? ""
            throw SharedCopyFailure(reason: "git \(command) failed (\(result.exitCode))" + (detail.isEmpty ? "" : ": \(detail)"))
        }
        return result.stdout
    }

    /// - Parameter logging: `nil` streams the output. A cancel then also ends the program, so that an
    ///   owner can stop a slow connection. Git's own helper for HTTPS can stay until the time limit in
    ///   ``settings(for:)``, and this returns only after it.
    private func start(
        _ arguments: [String], in directory: URL, environment: [String: String], access: Access?, logging: ProcessSupervisor.RunLogging?
    ) async throws -> ProcessSupervisor.RunResult {
        let git = URL(fileURLWithPath: HostTool.git), arguments = Self.settings(for: access) + arguments
        let environment = Self.environment(for: access).merging(environment) { $1 }
        let result: ProcessSupervisor.RunResult
        do {
            if let logging {
                return try await ProcessSupervisor.shared.run(
                    source: SharedCopyEngines.logSource, executable: git, arguments: arguments, environment: environment,
                    currentDirectoryURL: directory, logging: logging)
            }
            result = try await ProcessSupervisor.shared.runUntilCancelled(
                source: SharedCopyEngines.logSource, executable: git, arguments: arguments, environment: environment,
                currentDirectoryURL: directory)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SharedCopyFailure(reason: "git can't be started: \(error)")
        }
        // A command that a cancel ended didn't fail. One that was ready before the cancel counts.
        if result.exitCode != 0 { try Task.checkCancellation() }
        return result
    }

    /// The settings for one command. A password is in the environment, because other programs can read
    /// a program's arguments.
    static func settings(for access: Access?) -> [String] {
        // A connection that gives less than one byte in a second for half a minute has stopped.
        let all = ["core.autocrlf=false", "core.longpaths=true", "http.lowSpeedLimit=1", "http.lowSpeedTime=30"]
        guard let access else { return all.flatMap { ["-c", $0] } }
        // Git asks this only for that server. An empty helper first takes away those of the computer.
        let helper = #"!f() { test "$1" = get && echo "username=$ANGLESITE_GIT_USER" && echo "password=$ANGLESITE_GIT_PASSWORD"; }; f"#
        return (all + ["credential.\(access.server).helper=", "credential.\(access.server).helper=" + helper]).flatMap { ["-c", $0] }
    }

    static func environment(for access: Access?) -> [String: String] {
        // A Git program that started the app, such as a hook, can have set its own repository.
        var environment = ProcessInfo.processInfo.environment.filter { !["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"].contains($0.key) }
        // Git never asks for a password: not in a terminal, and with an empty `GIT_ASKPASS` not in a
        // window of `core.askPass` or `SSH_ASKPASS`.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_ASKPASS"] = ""
        environment["ANGLESITE_GIT_USER"] = access?.user
        environment["ANGLESITE_GIT_PASSWORD"] = access?.password
        return environment
    }
}

private extension [String] {
    func inGroups(of size: Int) -> [[String]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
