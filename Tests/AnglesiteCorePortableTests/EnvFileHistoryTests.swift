import Foundation
import Testing
@testable import AnglesiteCore

@Suite("EnvFileHistory (#2350)", .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/git")))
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
        #expect(await EnvFileHistory.live(repo.url) == [".env", "apps/web/.env.local"])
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
        #expect(await EnvFileHistory.live(repo.url) == [])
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
        #expect(await EnvFileHistory.live(repo.url) == [".env"])
    }

    @Test("a file still in the current version is left to the source scan")
    func stillInHead() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        #expect(await EnvFileHistory.live(repo.url) == [])
    }

    @Test("a non-ASCII path still in the current version is left to the source scan (#2350 review)")
    func nonASCIIPathInHead() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write("café/.env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        #expect(await EnvFileHistory.live(repo.url) == [])
        try repo.git("rm", "--cached", "--quiet", "café/.env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == ["café/.env"])
    }

    @Test("only origin counts as sent; another remote does not (#2350 review)")
    func onlyOriginCounts() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        let upstream = repo.root.appendingPathComponent("upstream.git")
        try Repo.run(repo.root, "/usr/bin/git", ["init", "--quiet", "--bare", upstream.path])
        try repo.git("remote", "add", "upstream", upstream.path)
        try repo.git("push", "--quiet", "upstream", "draft")
        try repo.git("fetch", "--quiet", "upstream")
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        #expect(await EnvFileHistory.live(repo.url) == [".env"])
    }

    @Test("no commit yet is nothing to find; no repository can't be checked")
    func edges() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        #expect(await EnvFileHistory.live(repo.url) == [])
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("env-history-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        #expect(await EnvFileHistory.live(plain) == nil)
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
            try Self.run(root, "/usr/bin/git", ["init", "--quiet", "--bare", bare.path])
            try git("remote", "add", "origin", bare.path)
        }
        try git("push", "--quiet", "origin", "draft")
    }

    @discardableResult
    func git(_ args: String...) throws -> String {
        try Self.run(url, "/usr/bin/git", args)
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
