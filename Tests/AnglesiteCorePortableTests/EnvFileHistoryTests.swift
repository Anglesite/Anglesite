import Foundation
import Testing
@testable import AnglesiteCore

/// Gives git more time to list `origin` than the app does. The other suites run at the same time, and
/// on a busy Windows runner a local `git ls-remote` can wait longer than the app's 30 seconds.
private struct MoreTimeToListOrigin: SuiteTrait, TestScoping {
    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await EnvFileHistory.$listTimeout.withValue(.seconds(300)) { try await function() }
    }
}

@Suite(
    "EnvFileHistory (#2350)", MoreTimeToListOrigin(),
    .enabled(if: FileManager.default.isExecutableFile(atPath: HostTool.git)))
struct EnvFileHistoryTests {
    @Test("env file names follow the scan's dotenv rule")
    func names() {
        #expect(EnvFileHistory.isEnvFile(".env"))
        #expect(EnvFileHistory.isEnvFile("apps/web/.env.production"))
        #expect(!EnvFileHistory.isEnvFile(".envrc"))
        #expect(!EnvFileHistory.isEnvFile("src/env.ts"))
    }

    @Test("a file removed from the current version is still found in unpushed history")
    func removedButInHistory() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=value\n")
        try repo.write("apps/web/.env.local", "TOKEN=x\n")
        try repo.commitAll("add settings")
        try repo.git("rm", "--cached", "--quiet", ".env", "apps/web/.env.local")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env", "apps/web/.env.local"]))
    }

    @Test("history the remote already has is left out")
    func alreadyPushed() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        try repo.pushToBareRemote()
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
    }

    @Test("a change after the last push is found, even if an older version was pushed")
    func changedAfterPush() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=old\n")
        try repo.commitAll("add settings")
        try repo.pushToBareRemote()
        try repo.write(".env", "API_KEY=new\n")
        try repo.commitAll("new key")
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env"]))
    }

    @Test("a file still in the current version is left to the source scan")
    func stillInHead() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
    }

    @Test("a non-ASCII path still in the current version is left to the source scan (#2350 review)")
    func nonASCIIPathInHead() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write("café/.env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
        try repo.git("rm", "--cached", "--quiet", "café/.env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == .found(["café/.env"]))
    }

    @Test("a names-only .env.schema isn't found, in the current version or removed from it (#2374)")
    func namesOnlySchema() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env.schema", "# Names only.\nAPI_KEY=\n")
        try repo.commitAll("add schema")
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
        try repo.git("rm", "--quiet", ".env.schema")
        try repo.git("commit", "--quiet", "-m", "remove schema")
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
    }

    @Test("an earlier .env.schema that held a value is found, though the current one is clean (#2374)")
    func schemaHeldValue() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env.schema", "API_KEY=\n")
        try repo.commitAll("add schema")
        try repo.pushToBareRemote()
        try repo.write(".env.schema", "API_KEY=value\n")
        try repo.commitAll("fill it in")
        #expect(await EnvFileHistory.live(repo.url) == .found([]), "the source scan reports the current version")
        try repo.write(".env.schema", "API_KEY=\n")
        try repo.commitAll("take it out")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env.schema"]))
        try repo.git("rm", "--quiet", ".env.schema")
        try repo.git("commit", "--quiet", "-m", "remove schema")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env.schema"]))
    }

    @Test("a value in an earlier .env.schema never reaches the debug pane (#2374)")
    func schemaValueIsNotLogged() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        let value = "value-\(UUID().uuidString)"
        try repo.write(".env.schema", "API_KEY=\(value)\n")
        try repo.commitAll("add schema")
        try repo.write(".env.schema", "API_KEY=\n")
        try repo.commitAll("take it out")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env.schema"]))
        #expect(await !LogCenter.shared.snapshot().contains { $0.text.contains(value) })
    }

    @Test("a value on a merged branch is found, though the merge kept the clean schema (#2374)")
    func schemaHeldValueOnMergedBranch() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env.schema", "API_KEY=\n")
        try repo.commitAll("add schema")
        try repo.git("checkout", "--quiet", "-b", "side")
        try repo.write(".env.schema", "API_KEY=value\n")
        try repo.commitAll("fill it in")
        try repo.write(".env.schema", "API_KEY=\n")
        try repo.commitAll("take it out")
        try repo.git("checkout", "--quiet", "draft")
        try repo.write("index.md", "changed\n")
        try repo.commitAll("edit")
        try repo.git("merge", "--quiet", "--no-edit", "side")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env.schema"]))
    }

    @Test("only origin counts as sent; another remote does not (#2350 review)")
    func onlyOriginCounts() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        let upstream = repo.root.appendingPathComponent("upstream.git")
        try Repo.run(repo.root, HostTool.git, ["init", "--quiet", "--bare", upstream.path])
        try repo.git("remote", "add", "upstream", upstream.path)
        try repo.git("push", "--quiet", "upstream", "draft")
        try repo.git("fetch", "--quiet", "upstream")
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env"]))
    }

    /// A site whose `.env` was pushed to `origin`, then removed from the current version.
    private func pushedThenRemoved() throws -> Repo {
        let repo = try Repo()
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        try repo.pushToBareRemote()
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        return repo
    }

    @Test("origin pointed at a new, empty repository is asked, not the old view (#2389)")
    func originMovedToAnEmptyRepository() async throws {
        let repo = try pushedThenRemoved()
        defer { repo.remove() }
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
        let fresh = repo.root.appendingPathComponent("fresh.git")
        try Repo.run(repo.root, HostTool.git, ["init", "--quiet", "--bare", fresh.path])
        try repo.git("remote", "set-url", "origin", fresh.path)
        // refs/remotes/origin/draft still names the old push; the new repository has nothing.
        #expect(await EnvFileHistory.live(repo.url) == .found([".env"]))
    }

    @Test("a remote that was deleted and made again is asked, not the old view (#2389)")
    func originRecreated() async throws {
        let repo = try pushedThenRemoved()
        defer { repo.remove() }
        try FileManager.default.removeItem(at: repo.bare)
        try Repo.run(repo.root, HostTool.git, ["init", "--quiet", "--bare", repo.bare.path])
        #expect(await EnvFileHistory.live(repo.url) == .found([".env"]))
    }

    @Test("a tip only the remote has does not hide anything (#2389)")
    func unknownRemoteTip() async throws {
        let repo = try pushedThenRemoved()
        defer { repo.remove() }
        // Another clone pushes a commit this Mac never fetched, to a second branch.
        let other = repo.root.appendingPathComponent("other")
        try Repo.run(repo.root, HostTool.git, ["clone", "--quiet", repo.bare.path, other.path])
        try "x\n".write(to: other.appendingPathComponent("x.md"), atomically: true, encoding: .utf8)
        for args in [["checkout", "--quiet", "-b", "elsewhere"], ["add", "-A"],
                     ["-c", "user.name=O", "-c", "user.email=o@example.invalid", "commit", "--quiet", "-m", "x"],
                     ["push", "--quiet", "origin", "elsewhere"]] {
            try Repo.run(other, HostTool.git, args)
        }
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
    }

    @Test("when origin advertises only commits this Mac lacks, nothing is hidden (#2389 review)")
    func onlyUnknownTips() async throws {
        let repo = try pushedThenRemoved()
        defer { repo.remove() }
        let other = repo.root.appendingPathComponent("other")
        try Repo.run(repo.root, HostTool.git, ["clone", "--quiet", repo.bare.path, other.path])
        try "x\n".write(to: other.appendingPathComponent("x.md"), atomically: true, encoding: .utf8)
        for args in [["checkout", "--quiet", "-b", "elsewhere"], ["add", "-A"],
                     ["-c", "user.name=O", "-c", "user.email=o@example.invalid", "commit", "--quiet", "-m", "x"],
                     ["push", "--quiet", "origin", "elsewhere"], ["push", "--quiet", "origin", "--delete", "draft"]] {
            try Repo.run(other, HostTool.git, args)
        }
        // `elsewhere` sits on the pushed `.env` commit, but this Mac never fetched it.
        #expect(await EnvFileHistory.live(repo.url) == .found([".env"]))
    }

    @Test("an origin that can't be reached stops the check (#2389)")
    func unreachableOrigin() async throws {
        let repo = try pushedThenRemoved()
        defer { repo.remove() }
        try repo.git("remote", "set-url", "origin", repo.root.appendingPathComponent("missing.git").path)
        guard case .unreachable = await EnvFileHistory.live(repo.url) else {
            Issue.record("expected .unreachable"); return
        }
    }

    @Test("a site with no origin has sent nothing (#2389)")
    func noOrigin() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == .found([".env"]))
    }

    @Test("listing origin that takes too long stops the check (#2389 review)")
    func deadline() async {
        let late = await EnvFileHistory.withDeadline(.milliseconds(50), fallback: "late") {
            try? await Task.sleep(for: .seconds(5)); return "listed"  // sleep-is-subject: slow work the deadline must cut off
        }
        #expect(late == "late")
        let quick = await EnvFileHistory.withDeadline(.seconds(5), fallback: "late") { "listed" }
        #expect(quick == "listed")
    }

    @Test("cancelling a backup stops waiting for origin (#2389 review)")
    func deadlineCancelled() async {
        let task = Task {
            await EnvFileHistory.withDeadline(.seconds(30), fallback: "cancelled") {
                try? await Task.sleep(for: .seconds(5)); return "listed"  // sleep-is-subject: slow work the deadline must cut off
            }
        }
        task.cancel()
        #expect(await task.value == "cancelled")
    }

    #if !canImport(Darwin)
    @Test("git never asks for a password while listing origin (#2389 review)")
    func noPrompt() {
        let environment = EnvFileHistory.noPromptEnvironment
        #expect(environment["GIT_TERMINAL_PROMPT"] == "0")
        #expect(environment["GIT_ASKPASS"] == "")
        #expect(environment["PATH"] == ProcessInfo.processInfo.environment["PATH"])
    }
    #endif

    @Test("no commit yet is nothing to find; no repository can't be checked")
    func edges() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        #expect(await EnvFileHistory.live(repo.url) == .found([]))
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("env-history-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        #expect(await EnvFileHistory.live(plain) == .unreadable)
    }
}

/// A throwaway git repository for these tests.
struct Repo {
    let url: URL
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("env-history-\(UUID().uuidString)")
        url = root.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git("init", "--quiet", "-b", "draft")
        try git("config", "user.name", "Test")
        try git("config", "user.email", "test@example.invalid")
        try write("index.md", "hello\n")
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ text: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func commitAll(_ message: String) throws {
        try git("add", "-A")
        try git("commit", "--quiet", "-m", message)
    }

    /// Adds a bare `origin` beside the site and pushes the current branch to it.
    func pushToBareRemote() throws {
        let bare = root.appendingPathComponent("origin.git")
        if !FileManager.default.fileExists(atPath: bare.path) {
            try Self.run(root, HostTool.git, ["init", "--quiet", "--bare", bare.path])
            try git("remote", "add", "origin", bare.path)
        }
        try git("push", "--quiet", "origin", "draft")
    }

    @discardableResult
    func git(_ args: String...) throws -> String {
        try Self.run(url, HostTool.git, args)
    }

    @discardableResult
    static func run(_ dir: URL, _ executable: String, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = dir
        // The fixture must not depend on this machine's git setup: a global excludes file that
        // lists `.env` (common) would make `add` skip it.
        process.environment = ProcessInfo.processInfo.environment
            .merging(["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]) { $1 }
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(executable) \(args.joined(separator: " ")) failed")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
