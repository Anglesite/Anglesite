import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// The guest's scripts for a copy that stays between two opens (#569), with real repositories.
@Suite("Kept site copy", .enabled(if: HostPlatform.isPOSIX))
final class KeptSiteCopyTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("kept-copy-\(UUID().uuidString)", isDirectory: true)
    private var host: URL { root.appendingPathComponent("Source") }
    private var copy: URL { root.appendingPathComponent("guest/site") }

    init() throws {
        try write("one\n", "index.md", in: host)
        try write("node_modules/\n.astro/\ndist/\n", ".gitignore", in: host)
        try CommittedFiles.start(in: host)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, _ path: String, in folder: URL) throws {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func text(_ path: String) -> String? {
        try? String(contentsOf: copy.appendingPathComponent(path), encoding: .utf8)
    }

    @discardableResult
    private func run(_ argv: [String], in folder: URL? = nil) async throws -> ProcessSupervisor.RunResult {
        // The guest's home, so that the script's `git config --global` stays in the test.
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = root.path
        environment["XDG_CONFIG_HOME"] = nil
        environment["GIT_CONFIG_GLOBAL"] = nil
        return try await ProcessSupervisor().run(
            source: "kept-copy", executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: argv,
            environment: environment, currentDirectoryURL: folder ?? root, logCenter: LogCenter())
    }

    private func commit() async throws {
        try await run(["git", "add", "-A"], in: host)
        try await run(["git", "commit", "-q", "-m", "change"], in: host)
    }

    private func prepare(ref: String = "HEAD") async throws -> String {
        // `/workspace/publish` isn't on the computer that runs the test, so nothing is removed there.
        let result = try await run(KeptSiteCopy.prepareArgv(share: host.path, siteDirectory: copy.path, ref: ref))
        #expect(result.exitCode == 0, "\(result.stderr)")
        return result.stdout
    }

    @Test("the first open copies the site")
    func first() async throws {
        #expect(try await prepare().contains("copied the site"))
        #expect(text("index.md") == "one\n")
        #expect(try await run(["git", "status", "--porcelain", "--branch"], in: copy).stdout == "## main...origin/main\n")
        // The history stays where it is.
        #expect(try await run(["git", "count-objects"], in: copy).stdout.hasPrefix("0 objects"))
    }

    @Test("a later open brings the copy to the site's last commit, and keeps packages and Astro's cache")
    func later() async throws {
        _ = try await prepare()
        try write("package", "node_modules/p/index.js", in: copy)
        try write("cache", ".astro/data-store.json", in: copy)
        try write("old", "dist/index.html", in: copy)
        // Work in the guest that never reached the site, and what a stopped git leaves.
        try write("guest\n", "index.md", in: copy)
        try write("guest\n", "draft.md", in: copy)
        try write("", ".git/index.lock", in: copy)

        try write("two\n", "index.md", in: host)
        try write("new\n", "posts/new.md", in: host)
        try await commit()

        #expect(try await prepare().contains("up to date"))
        #expect(text("index.md") == "two\n")
        #expect(text("posts/new.md") == "new\n")
        #expect(text("draft.md") == nil)
        #expect(text("dist/index.html") == nil)
        #expect(text("node_modules/p/index.js") == "package")
        #expect(text(".astro/data-store.json") == "cache")
        // `HostSourceSync` and Publish need a branch that follows the host's.
        #expect(try await run(["git", "status", "--porcelain", "--branch"], in: copy).stdout == "## main...origin/main\n")
    }

    @Test("the copy follows the host to another branch, and to another history")
    func otherBranch() async throws {
        _ = try await prepare()
        try await run(["git", "checkout", "-q", "-b", "redesign"], in: host)
        try write("redesign\n", "index.md", in: host)
        try await commit()
        #expect(try await prepare().contains("up to date"))
        #expect(text("index.md") == "redesign\n")
        #expect(try await run(["git", "branch", "--show-current"], in: copy).stdout == "redesign\n")

        try await run(["git", "commit", "-q", "--amend", "-m", "another history"], in: host)
        #expect(try await prepare().contains("up to date"))
        #expect(try await run(["git", "log", "-1", "--format=%s"], in: copy).stdout == "another history\n")
    }

    @Test("a copy that can't be used is made again", arguments: ["", "not a repository"])
    func broken(_ head: String) async throws {
        _ = try await prepare()
        try write(head, ".git/HEAD", in: copy)
        #expect(try await prepare().contains("copied the site"))
        #expect(text("index.md") == "one\n")
    }

    @Test("a copy whose history is gone from the site is made again")
    func lostHistory() async throws {
        _ = try await prepare()
        try await run(["git", "commit", "-q", "--amend", "-m", "another history"], in: host)
        try await run(["git", "reflog", "expire", "--expire=now", "--all"], in: host)
        try await run(["git", "gc", "-q", "--prune=now"], in: host)
        _ = try await prepare()
        #expect(text("index.md") == "one\n")
        #expect(try await run(["git", "log", "--format=%s"], in: copy).stdout == "another history\n")
        #expect(try await run(["git", "fsck"], in: copy).exitCode == 0)
    }

    @Test("a commit can be asked for by name")
    func reference() async throws {
        let first = try await run(["git", "rev-parse", "HEAD"], in: host).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        try write("two\n", "index.md", in: host)
        try await commit()
        _ = try await prepare(ref: first)
        #expect(text("index.md") == "one\n")
    }

    @Test("packages are installed for a new lockfile only")
    func install() async throws {
        let hydrate = root.appendingPathComponent("hydrate")
        try write("#!/bin/sh\necho installed\ncd \"$1\" && mkdir node_modules && echo fresh > node_modules/p\n", "hydrate", in: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hydrate.path)
        try write("lock 1", "package-lock.json", in: copy)
        let argv = ["sh", "-c", KeptSiteCopy.installScript(siteDirectory: copy.path, hydrate: hydrate.path)]

        #expect(try await run(argv).stdout == "installed\n")
        #expect(try await run(argv).stdout == "")
        try write("lock 2", "package-lock.json", in: copy)
        #expect(try await run(argv).stdout == "installed\n")
        // An install that stopped halfway left packages, and no note of the lockfile.
        try FileManager.default.removeItem(at: copy.appendingPathComponent("node_modules/.anglesite-lock"))
        #expect(try await run(argv).stdout == "installed\n")
    }

    @Test("the preview of a kept copy uses its packages, and doesn't look at Astro's lock file")
    func launch() {
        let script = PreviewDevServer.launchArgv(
            siteDirectory: "/workspace/site", port: 4321, host: "0.0.0.0", cloudflareConfig: nil, keepsCopy: true)[2]
        #expect(script.hasPrefix(KeptSiteCopy.installScript(siteDirectory: "/workspace/site")))
        #expect(script.hasSuffix("npx astro dev --ignore-lock --port 4321 --host 0.0.0.0"))
    }
}
