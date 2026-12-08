import Foundation
import Testing
@testable import AnglesiteCore

@Suite("IgnoreFileRepair (#2306)")
struct IgnoreFileRepairTests {
    @Test("only an environment file inside the site is accepted")
    func validatedPath() {
        #expect(IgnoreFileRepair.validatedPath(".env") == ".env")
        #expect(IgnoreFileRepair.validatedPath("./.env.production") == ".env.production")
        #expect(IgnoreFileRepair.validatedPath("apps/web/.env.local") == "apps/web/.env.local")
        #expect(IgnoreFileRepair.validatedPath("apps\\web\\.env") == "apps/web/.env")
        for bad in ["", "/etc/.env", "../.env", "a/../.env", "a//.env", "src/pages/index.md", ".envrc", "env", ".gitignore"] {
            #expect(IgnoreFileRepair.validatedPath(bad) == nil, "\(bad)")
        }
    }

    @Test(".gitignore gets an anchored line once, keeping what was there")
    func gitignoreLine() throws {
        let added = try #require(IgnoreFileRepair.gitignore(adding: ".env.production", to: "node_modules/\ndist"))
        #expect(added == "node_modules/\ndist\n# Added by Anglesite: environment files stay on this Mac.\n/.env.production\n")
        #expect(IgnoreFileRepair.gitignore(adding: ".env.production", to: added) == nil)
        #expect(IgnoreFileRepair.gitignore(adding: ".env", to: "  .env  \n") == nil)
        #expect(IgnoreFileRepair.gitignore(adding: ".env", to: nil)?.hasSuffix("/.env\n") == true)
    }

    @Test("a refused path changes nothing")
    func refused() async throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repair = IgnoreFileRepair(untrack: { _, _ in Issue.record("untrack"); return false },
                                      commitBatch: { _, _, _ in Issue.record("commit"); return nil })
        #expect(await repair.repair(sourceDirectory: dir, relPath: "../.env") == .refused)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".gitignore").path))
    }

    @Test("commits only .gitignore, so the environment file is never staged again")
    func commitsOnlyGitignore() async throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let committed = Recorder()
        let repair = IgnoreFileRepair(
            untrack: { _, path in path == ".env" },
            commitBatch: { _, paths, message in await committed.record(paths, message); return "abc" })
        #expect(await repair.repair(sourceDirectory: dir, relPath: ".env") == .repaired)
        #expect(await committed.calls == [[".gitignore"]])
        #expect(await committed.messages.first?.hasSuffix(": .env") == true)
    }

    @Test("already ignored and untracked: nothing to commit")
    func alreadyRepaired() async throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try "/.env\n".write(to: dir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        let repair = IgnoreFileRepair(untrack: { _, _ in false },
                                      commitBatch: { _, _, _ in Issue.record("commit"); return nil })
        #expect(await repair.repair(sourceDirectory: dir, relPath: ".env") == .alreadyRepaired)
    }

    @Test("a failed commit is reported")
    func commitFails() async throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repair = IgnoreFileRepair(untrack: { _, _ in true }, commitBatch: { _, _, _ in nil })
        guard case .failed = await repair.repair(sourceDirectory: dir, relPath: ".env") else {
            Issue.record("expected .failed")
            return
        }
    }

    @Test("in a real repository: the file stops being tracked, stays on disk, and is ignored",
          .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/git")))
    func realRepository() async throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.git(dir, "init", "--quiet")
        try Self.git(dir, "config", "user.name", "Test")
        try Self.git(dir, "config", "user.email", "test@example.invalid")
        try "API_KEY=value\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try "hello\n".write(to: dir.appendingPathComponent("index.md"), atomically: true, encoding: .utf8)
        try Self.git(dir, "add", "-A")
        try Self.git(dir, "commit", "--quiet", "-m", "init")

        #expect(await IgnoreFileRepair().repair(sourceDirectory: dir, relPath: ".env") == .repaired)

        #expect(try String(contentsOf: dir.appendingPathComponent(".env"), encoding: .utf8) == "API_KEY=value\n")
        #expect(try Self.git(dir, "ls-files").split(separator: "\n").sorted() == [".gitignore", "index.md"])
        #expect(try Self.git(dir, "status", "--porcelain").isEmpty)
        #expect(try Self.git(dir, "show", "--name-status", "--format=", "HEAD").contains("D\t.env"))
        #expect(await IgnoreFileRepair().repair(sourceDirectory: dir, relPath: ".env") == .alreadyRepaired)
    }

    private actor Recorder {
        var calls: [[String]] = []
        var messages: [String] = []
        func record(_ paths: [String], _ message: String) {
            calls.append(paths)
            messages.append(message)
        }
    }

    private static func tempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ignore-file-repair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private static func git(_ dir: URL, _ args: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = dir
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "git \(args.joined(separator: " ")) failed")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
