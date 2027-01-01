import Foundation

/// ``SharedCopy``'s steps with the `git` program, for Windows and Linux.
struct GitProgramSharedCopyEngine: SharedCopyEngine {
    /// Reads the GitHub access of the app. It is used only for `github.com`.
    var gitHubToken: @Sendable () throws -> String? = { try PlatformSecretStore.make().readGitHubToken() }

    func clone(from address: String, to directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Both settings stay in the new copy, for every other Git program that works in it.
        try await run(
            ["clone", "--quiet", "--config", "core.autocrlf=false", "--config", "core.longpaths=true", "--", address, directory.path],
            in: directory.deletingLastPathComponent())
    }

    func fetch(in directory: URL) async throws {
        try await run(["fetch", "--quiet", "--no-tags", "origin"], in: directory)
    }

    func version(of reference: String, in directory: URL) async throws -> SharedCopyVersion? {
        // Without the repository itself, "no version" would hide that it is gone.
        try await run(["rev-parse", "--git-dir"], in: directory)
        return try await run(["rev-parse", "--verify", "--quiet", "--end-of-options", reference + "^{commit}"], in: directory, allowed: 1)
            .flatMap(SharedCopyVersion.init)
    }

    func tree(of version: SharedCopyVersion, in directory: URL) async throws -> String {
        try await run(["rev-parse", "--verify", "\(version)^{tree}"], in: directory) ?? ""
    }

    func changes(from old: SharedCopyVersion?, to new: SharedCopyVersion, in directory: URL) async throws -> [SharedCopyChange] {
        // `-z`: the names as they are, each with a NUL after it.
        guard let old else {
            let names = try await output(["ls-tree", "-r", "-z", "--name-only", "--full-tree", new.id], in: directory)
            return names.split(separator: "\0").map { SharedCopyChange(path: String($0), kind: .added) }
        }
        let list = try await output(["diff-tree", "-r", "-z", "--no-renames", "--name-status", old.id, new.id], in: directory)
        let parts = list.split(separator: "\0").map(String.init)
        // A name that isn't UTF-8 makes the whole list unreadable, and an empty list would say that
        // nothing changed.
        let oldTree = try await tree(of: old, in: directory), newTree = try await tree(of: new, in: directory)
        guard parts.isEmpty == (oldTree == newTree), parts.count.isMultiple(of: 2) else {
            throw SharedCopyFailure(reason: "the list of changed files can't be read")
        }
        return stride(from: 0, to: parts.count, by: 2).map { index in
            SharedCopyChange(path: parts[index + 1], kind: parts[index] == "A" ? .added : parts[index] == "D" ? .deleted : .changed)
        }
    }

    func contents(of path: String, at version: SharedCopyVersion, in directory: URL) async throws -> Data? {
        guard let blob = try await run(["rev-parse", "--verify", "--quiet", "\(version):\(path)"], in: directory, allowed: 1) else { return nil }
        // The program's output is read as text, so the bytes go through a file. `unpack-file` writes
        // them without the changes that a checkout makes.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("anglesite-shared-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let name = try await run(
            ["--git-dir=" + directory.appendingPathComponent(".git").path, "--work-tree=.", "unpack-file", blob], in: scratch)
        else { throw SharedCopyFailure(reason: "git unpack-file gave no file") }
        do {
            return try Data(contentsOf: scratch.appendingPathComponent(name))
        } catch {
            throw SharedCopyFailure(reason: "\(path) can't be read: \(error.localizedDescription)")
        }
    }

    func commit(
        filesOf saved: SharedCopyVersion, after parent: SharedCopyVersion?, message: String, author: SharedCopyAuthor, in directory: URL
    ) async throws -> SharedCopyVersion {
        let result = try await run(
            ["commit-tree", "\(saved)^{tree}", "-m", message] + (parent.map { ["-p", $0.id] } ?? []), in: directory,
            environment: [
                "GIT_AUTHOR_NAME": author.name, "GIT_AUTHOR_EMAIL": author.email,
                "GIT_COMMITTER_NAME": author.name, "GIT_COMMITTER_EMAIL": author.email,
            ])
        guard let version = result.flatMap(SharedCopyVersion.init) else { throw SharedCopyFailure(reason: "git commit-tree gave no version") }
        return version
    }

    func push(_ version: SharedCopyVersion, in directory: URL) async throws {
        try await run(["push", "--quiet", "origin", "\(version):refs/heads/\(SharedCopy.branch)"], in: directory)
    }

    func record(_ version: SharedCopyVersion, in directory: URL) async throws {
        try await run(["update-ref", SharedCopy.trackingRef, version.id], in: directory)
    }

    // MARK: The program

    /// Runs `git` and streams its output to the log.
    ///
    /// - Parameter allowed: An exit code that means "there is none".
    /// - Returns: The output without the spaces around it; `nil` for `allowed`.
    @discardableResult
    private func run(
        _ arguments: [String], in directory: URL, environment: [String: String] = [:], allowed: Int32? = nil
    ) async throws -> String? {
        let result = try await start(arguments, in: directory, environment: environment, logging: .streamed)
        if result.exitCode == allowed { return nil }
        return try checked(result, arguments).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs a `git` command that lists files. The log gets only how long the list is.
    private func output(_ arguments: [String], in directory: URL) async throws -> String {
        let result = try await start(arguments, in: directory, environment: [:], logging: .relayed(via: "SharedCopy"))
        let text = try checked(result, arguments)
        await LogCenter.shared.append(
            source: SharedCopyEngines.logSource, stream: .stdout, text: "git \(arguments[0]): \(text.utf8.count { $0 == 0 }) names")
        return text
    }

    private func checked(_ result: ProcessSupervisor.RunResult, _ arguments: [String]) throws -> String {
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let command = arguments.first { !$0.hasPrefix("-") } ?? ""
            throw SharedCopyFailure(reason: "git \(command) failed (\(result.exitCode))" + (detail.isEmpty ? "" : ": \(detail)"))
        }
        return result.stdout
    }

    private func start(
        _ arguments: [String], in directory: URL, environment: [String: String], logging: ProcessSupervisor.RunLogging
    ) async throws -> ProcessSupervisor.RunResult {
        let token = (try? gitHubToken()).flatMap { $0.isEmpty ? nil : $0 }
        do {
            return try await ProcessSupervisor.shared.run(
                source: SharedCopyEngines.logSource, executable: URL(fileURLWithPath: HostTool.git),
                arguments: Self.settings(withToken: token != nil) + arguments,
                environment: Self.environment(token: token).merging(environment) { $1 }, currentDirectoryURL: directory, logging: logging)
        } catch {
            throw SharedCopyFailure(reason: "git can't be started: \(error)")
        }
    }

    /// The settings for one command. The token itself is in the environment, because other programs
    /// can read a program's arguments.
    static func settings(withToken: Bool) -> [String] {
        let all = ["-c", "core.autocrlf=false", "-c", "core.longpaths=true"]
        guard withToken else { return all }
        // Git asks this only for github.com. An empty helper first takes away those of the computer.
        let helper = #"!f() { test "$1" = get && echo username=x-access-token && echo "password=$ANGLESITE_GITHUB_TOKEN"; }; f"#
        return all + ["-c", "credential.https://github.com.helper=", "-c", "credential.https://github.com.helper=" + helper]
    }

    static func environment(token: String?) -> [String: String] {
        // A Git program that started the app, such as a hook, can have set its own repository.
        var environment = ProcessInfo.processInfo.environment.filter { !["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"].contains($0.key) }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["ANGLESITE_GITHUB_TOKEN"] = token
        return environment
    }
}
