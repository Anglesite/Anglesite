import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

/// `ContainerEditExport.setAsideArgv` (#2251) run for real against a guest-like clone: the
/// editor's commit sits on a side branch with its change in the working tree, as the sidecar
/// leaves it.
@Suite("Set-aside script")
struct SetAsideScriptTests {
    private static func write(_ text: String, _ root: URL, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func run(_ argv: [String], in dir: URL) throws -> ContainerExecResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = argv
        process.currentDirectoryURL = dir
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ContainerExecResult(exitCode: process.terminationStatus,
                                   stdout: String(decoding: stdout, as: UTF8.self),
                                   stderr: String(decoding: stderr, as: UTF8.self))
    }

    @discardableResult
    private static func git(_ args: [String], in dir: URL) throws -> String {
        try run(["git", "-c", "user.name=T", "-c", "user.email=t@example.com"] + args, in: dir).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("prints the editor's files and puts the working copy back to HEAD, literal paths and all", .enabled(if: HostPlatform.isPOSIX, "runs the container's script"))
    func keepsAndRestores() throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("set-aside-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: repo) }
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Self.write("saved\n", repo, "src/pages/[slug].astro")
        try Self.write("other\n", repo, "src/pages/s.astro")
        try Self.write("gone soon\n", repo, "old.md")
        try Self.git(["init", "-q", "-b", "main"], in: repo)
        try Self.git(["add", "-A"], in: repo)
        try Self.git(["commit", "-q", "-m", "init"], in: repo)

        // The editor's change: committed on a side ref, and live in the working tree.
        try Self.write("editor\n", repo, "src/pages/[slug].astro")
        try Self.write("brand new\n", repo, "new.md")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("old.md"))
        try Self.write("owner's own\n", repo, "src/pages/s.astro")  // not part of the edit
        try Self.git(["--literal-pathspecs", "add", "--", "src/pages/[slug].astro", "new.md", "old.md"], in: repo)
        let tree = try Self.git(["write-tree"], in: repo)
        let commit = try Self.git(["commit-tree", tree, "-p", "HEAD", "-m", "edit"], in: repo)
        try Self.git(["update-ref", "refs/heads/anglesite/edits", commit], in: repo)

        let result = try Self.run(ContainerEditExport.setAsideArgv(commit: commit), in: repo)
        #expect(result.exitCode == 0, "\(result.stderr)")

        let files = ContainerEditExport.parseSetAside(result.stdout)
        #expect(files.map(\.path).sorted() == ["new.md", "old.md", "src/pages/[slug].astro"])
        #expect(files.first { $0.path == "src/pages/[slug].astro" }?.contents == Data("editor\n".utf8))
        #expect(files.first { $0.path == "old.md" }.map { $0.contents == nil } == true)

        func read(_ path: String) -> String? { try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8) }
        #expect(read("src/pages/[slug].astro") == "saved\n")
        #expect(read("old.md") == "gone soon\n")
        #expect(read("new.md") == nil)
        #expect(read("src/pages/s.astro") == "owner's own\n")
    }
}
