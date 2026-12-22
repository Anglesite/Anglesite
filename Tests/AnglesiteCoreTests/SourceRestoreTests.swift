import Testing
import Foundation
@testable import AnglesiteCore

/// `SourceRestore` (#2213 §4, "Keep … and edit from there") against a real repository: it puts
/// the files back as a new commit on top, keeping the newer work and any uncommitted change in
/// the history. Uses subprocess git to set up and inspect (tests aren't sandboxed).
@Suite("SourceRestore (#2213)", .serialized)
struct SourceRestoreTests {
    @discardableResult
    private func git(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ text: String, _ path: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String, in directory: URL) -> String? {
        (try? Data(contentsOf: directory.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A repo with an earlier commit (returned) and a newer one on top.
    private func makeRepo() throws -> (URL, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SourceRestore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: dir)
        try write("home v1", "src/pages/index.astro", in: dir)
        try write("post", "src/pages/[slug].astro", in: dir)
        try git(["add", "-A"], in: dir)
        try git(["commit", "-q", "-m", "v1"], in: dir)
        let earlier = try git(["rev-parse", "HEAD"], in: dir)
        try write("home v2", "src/pages/index.astro", in: dir)
        try write("new page", "src/pages/new.astro", in: dir)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("src/pages/[slug].astro"))
        try git(["add", "-A"], in: dir)
        try git(["commit", "-q", "-m", "v2"], in: dir)
        return (dir, earlier)
    }

    @Test("puts the files back as a new commit, keeping the newer work in the history")
    func restores() async throws {
        let (dir, earlier) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let newer = try git(["rev-parse", "HEAD"], in: dir)
        #expect(await SourceRestore.hasNewerWork(siteDirectory: dir, than: earlier) == true)

        let result = await SourceRestore.restore(siteDirectory: dir, toCommit: earlier, message: "restore", savingMessage: "save")
        let created = try #require(try result.get())

        #expect(read("src/pages/index.astro", in: dir) == "home v1")
        #expect(read("src/pages/[slug].astro", in: dir) == "post")
        #expect(read("src/pages/new.astro", in: dir) == nil)
        #expect(try git(["rev-parse", "HEAD"], in: dir) == created)
        #expect(try git(["rev-parse", "HEAD^"], in: dir) == newer, "on top of the newer work, not replacing it")
        #expect(try git(["rev-parse", "HEAD^{tree}"], in: dir) == git(["rev-parse", "\(earlier)^{tree}"], in: dir))
        #expect(try git(["status", "--porcelain"], in: dir).isEmpty)
        #expect(await SourceRestore.hasNewerWork(siteDirectory: dir, than: earlier) == false)
    }

    @Test("a publish from outside the window warns only when the files hold newer work (#2604)")
    func earlierVersionOnShow() async throws {
        let (dir, earlier) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let newest = try git(["rev-parse", "HEAD"], in: dir)
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("SourceRestore-Config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: config) }
        let queue = InvisiblePublishQueue(configDirectory: config, publisher: { .deferred(reason: "not in this test") })
        await queue.start(isOnline: false)
        await queue.pause()
        let history = PublishHistoryStore(configDirectory: config)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func wentBack(to commit: String, as version: String) -> PublishHistoryEntry {
            PublishHistoryEntry(versionID: version, deploymentID: "d-\(version)", publishedAt: date + 120,
                                sourceCommit: commit, origin: .wentBack, restoredFrom: "v1")
        }
        try await history.append(PublishHistoryEntry(versionID: "v1", deploymentID: "d-v1", publishedAt: date, origin: .edit))

        try await history.append(wentBack(to: earlier, as: "v2"))
        #expect(await EarlierVersionOnShow.read(sourceDirectory: dir, configDirectory: config)
            == EarlierVersionOnShow(publishedAt: date, newerWorkConfirmed: true))

        try await history.append(wentBack(to: newest, as: "v3"))
        #expect(await EarlierVersionOnShow.read(sourceDirectory: dir, configDirectory: config) == nil)
    }

    @Test("uncommitted changes are committed first, on their own")
    func savesUncommittedWork() async throws {
        let (dir, earlier) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        try write("edited in another app", "src/pages/new.astro", in: dir)
        try write("untracked", "notes.md", in: dir)

        _ = try await SourceRestore.restore(siteDirectory: dir, toCommit: earlier, message: "restore", savingMessage: "save").get()

        #expect(try git(["log", "-2", "--format=%s"], in: dir) == "restore\nsave")
        #expect(try git(["show", "HEAD^:src/pages/new.astro"], in: dir) == "edited in another app")
        #expect(read("notes.md", in: dir) == nil, "it wasn't in the earlier version")
        #expect(try git(["show", "HEAD^:notes.md"], in: dir) == "untracked")
    }

    @Test("files that already match need no commit")
    func alreadyMatches() async throws {
        let (dir, _) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }
        let head = try git(["rev-parse", "HEAD"], in: dir)
        #expect(try await SourceRestore.restore(siteDirectory: dir, toCommit: head, message: "r", savingMessage: "s").get() == nil)
        #expect(try git(["rev-parse", "HEAD"], in: dir) == head)
        #expect(await SourceRestore.restore(siteDirectory: dir, toCommit: "0000000000000000000000000000000000000000", message: "r", savingMessage: "s")
                .map { _ in true } != .success(true))
    }

    @Test("a failure part-way puts every file back as it was")
    func rollsBackOnFailure() async throws {
        let (dir, earlier) = try makeRepo()
        let locked = dir.appendingPathComponent("zz")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: dir)
        }
        // A file written last (sorted after `src/`), in a folder that can't be changed.
        try git(["checkout", "-q", earlier], in: dir)
        try write("locked v1", "zz/locked.txt", in: dir)
        try git(["add", "-A"], in: dir)
        try git(["commit", "-q", "-m", "v1 locked"], in: dir)
        let target = try git(["rev-parse", "HEAD"], in: dir)
        try git(["checkout", "-q", "main"], in: dir)
        try write("locked v2", "zz/locked.txt", in: dir)
        try git(["add", "-A"], in: dir)
        try git(["commit", "-q", "-m", "v2 locked"], in: dir)
        let head = try git(["rev-parse", "HEAD"], in: dir)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)

        let result = await SourceRestore.restore(siteDirectory: dir, toCommit: target, message: "restore", savingMessage: "save")

        guard case .failure = result else {
            Issue.record("expected the restore to fail on the locked folder")
            return
        }
        #expect(try git(["rev-parse", "HEAD"], in: dir) == head)
        #expect(read("src/pages/index.astro", in: dir) == "home v2")
        #expect(read("src/pages/new.astro", in: dir) == "new page")
        #expect(read("src/pages/[slug].astro", in: dir) == nil)
        #expect(try git(["status", "--porcelain"], in: dir).isEmpty)
    }
}
