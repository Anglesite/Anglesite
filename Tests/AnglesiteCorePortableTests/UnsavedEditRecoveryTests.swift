import Testing
import Foundation
@testable import AnglesiteCore

/// One edit that isn't saved must not block the ones after it (#2589). The export script runs for
/// real, against a guest-like clone whose edits are built one on the other, as the sidecar leaves
/// them. The host side is a stand-in, except in the Mac-only tests, which use the real import.
@Suite("Recovering an unsaved edit")
struct UnsavedEditRecoveryTests {
    @Test("an edit that never reached the host is saved with the next one, in order")
    func savesEditsThatNeverArrived() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let host = HostStandIn(repo: site.host)
        let first = try site.edit("p.md", "one\n")
        await site.container.failNextExecs(1)
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(first, on: host) }
        let second = try site.edit("p.md", "two\n")
        await site.container.failNextExecs(1)
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(second, on: host) }
        #expect(await host.saved.isEmpty)

        let third = try site.edit("q.md", "three\n")
        try await site.save(third, on: host)
        #expect(await host.saved == [first, second, third])

        // Back to normal: the next one is exported on its own.
        let execs = await site.container.execCount
        let fourth = try site.edit("p.md", "four\n")
        try await site.save(fourth, on: host)
        #expect(await host.saved == [first, second, third, fourth])
        #expect(await site.container.execCount == execs + 1)
    }

    @Test("an edit the host received but couldn't save is saved with the next one")
    func savesEditsThatArrivedButFailed() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let host = HostStandIn(repo: site.host)
        let first = try site.edit("p.md", "one\n")
        await host.answer(first, with: .syncFailed("index.lock exists"))
        await #expect(throws: SiteRuntimePersistenceError.syncFailed("index.lock exists")) {
            try await site.save(first, on: host)
        }
        await host.answer(first, with: nil)

        let second = try site.edit("p.md", "two\n")
        try await site.save(second, on: host)
        #expect(await host.saved == [first, second])
    }

    @Test("while an earlier edit still can't be saved, the next one waits instead of being set aside")
    func stopsAtAnEarlierEditThatStillFails() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let host = HostStandIn(repo: site.host)
        let first = try site.edit("p.md", "one\n")
        await host.answer(first, with: .syncFailed("index.lock exists"))
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(first, on: host) }
        let second = try site.edit("p.md", "two\n")
        await #expect(throws: SiteRuntimePersistenceError.syncFailed("index.lock exists")) {
            try await site.save(second, on: host)
        }
        #expect(await host.saved.isEmpty)
        #expect(try site.previewed("p.md") == "two\n")

        await host.answer(first, with: nil)
        let third = try site.edit("p.md", "three\n")
        try await site.save(third, on: host)
        #expect(await host.saved == [first, second, third])
    }

    @Test("an earlier edit that clashes with another app's change is left out, and the next one is saved")
    func leavesOutAnEarlierEditThatClashes() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let host = HostStandIn(repo: site.host)
        let first = try site.edit("p.md", "one\n")
        await site.container.failNextExecs(1)
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(first, on: host) }

        await host.answer(first, with: .setAside(paths: ["p.md"], reason: .outsideEdits))
        let second = try site.edit("q.md", "two\n")
        try await site.save(second, on: host)
        #expect(await host.saved == [second])
        // Not put back in the preview: a later edit may be on top of it.
        #expect(try site.previewed("p.md") == "one\n")
        // Its text is kept with the site, as for any set-aside.
        #expect(try site.setAsideCopies("p.md") == ["one\n"])
    }

    @Test("an edit that can never be saved holds back later edits to its own files only")
    func savesOtherFilesPastAnEditThatNeverSaves() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let host = HostStandIn(repo: site.host)
        let denied = try site.edit("p.md", "one\n")
        await host.answer(denied, with: .syncFailed("permission denied"))
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(denied, on: host) }

        let other = try site.edit("q.md", "two\n")
        try await site.save(other, on: host)
        #expect(await host.saved == [other])

        // Its own file waits, even when the edit puts back what the site has.
        let same = try site.edit("p.md", "seed\n")
        await #expect(throws: SiteRuntimePersistenceError.syncFailed("permission denied")) {
            try await site.save(same, on: host)
        }
        // The next edit is built on one that was held and never sent.
        let another = try site.edit("q.md", "three\n")
        try await site.save(another, on: host)
        #expect(await host.saved == [other, another])

        await host.answer(denied, with: nil)
        let last = try site.edit("q.md", "four\n")
        try await site.save(last, on: host)
        #expect(await host.saved == [other, another, denied, same, last])
    }

    @Test("an unsaved edit from before the site was reopened doesn't get in the way")
    func forgetsEditsOfAnEarlierGuest() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let host = HostStandIn(repo: site.host)
        let lost = try site.edit("p.md", "one\n")
        await host.answer(lost, with: .syncFailed("permission denied"))
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(lost, on: host) }

        try site.reopen()
        let edit = try site.edit("p.md", "two\n")
        try await site.save(edit, on: host)
        #expect(await host.saved == [edit])
    }

    @Test("a base that's the host's own commit is a failure, not an edit to save")
    func refusesToWalkIntoTheSitesHistory() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        // The host's history was replaced: it has none of what the guest was cloned from.
        let empty = site.root.appendingPathComponent("empty", isDirectory: true)
        try EditedSite.git(["init", "-q", empty.path], in: site.root)
        let host = HostStandIn(repo: empty)
        let edit = try site.edit("p.md", "one\n")
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(edit, on: host) }
        #expect(await host.saved.isEmpty)
        #expect(await site.container.execCount == 2)
    }

    @Test("reads the commits a bundle is built on from its header only")
    func readsBundleHeader() throws {
        let base = String(repeating: "a", count: 40)
        let header = "# v2 git bundle\n-\(base) a subject\n\(String(repeating: "b", count: 40)) refs/heads/x\n\n"
        #expect(ContainerEditExport.requiredCommits(ofBundle: Data(header.utf8) + Data("PACK\n-not a commit\n".utf8)) == [base])
        #expect(ContainerEditExport.requiredCommits(ofBundle: Data("-\(base) x\n\n".utf8)).isEmpty)
        #expect(ContainerEditExport.requiredCommits(ofBundle: Data()).isEmpty)
    }

    #if canImport(Darwin)
    @Test("the real import saves both edits, each as its own commit")
    func realImportSavesBoth() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let first = try site.edit("p.md", "one\n")
        await site.container.failNextExecs(1)
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(first) }
        let second = try site.edit("p.md", "two\n")
        try await site.save(second)

        #expect(try String(contentsOf: site.host.appendingPathComponent("p.md"), encoding: .utf8) == "two\n")
        #expect(try EditedSite.git(["show", "HEAD^:p.md"], in: site.host) == "one")
        #expect(try EditedSite.git(["rev-list", "--count", "HEAD"], in: site.host) == "3")
        #expect(try EditedSite.git(["status", "--porcelain"], in: site.host) == "")
    }

    @Test("the real import saves an edit to another file past one it can't write")
    func realImportSavesPastAnUnwritableFile() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        let folder = site.host.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(try site.edit("locked/p.md", "one\n")) }
        // Held without being sent, so the next bundle has to carry it too.
        await #expect(throws: SiteRuntimePersistenceError.self) { try await site.save(try site.edit("locked/p.md", "two\n")) }
        try await site.save(try site.edit("q.md", "three\n"))
        #expect(try EditedSite.git(["show", "--name-only", "--format=", "HEAD"], in: site.host) == "q.md")
    }

    @Test("an edit made on top of another app's change is saved (#2591)")
    func savesAnEditOnTopOfAnOutsideChange() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        try await site.save(try site.edit("p.md", "one\n"))
        try site.commitOnHost("q.md", "outside\n")
        _ = try site.edit("q.md", "outside\n", subject: ContainerEditExport.OutsideChange.subject)
        try await site.save(try site.edit("q.md", "outside, then edited\n"))

        #expect(try String(contentsOf: site.host.appendingPathComponent("q.md"), encoding: .utf8) == "outside, then edited\n")
        // Seed, first edit, the other app's commit, second edit: none for the outside change.
        #expect(try EditedSite.git(["rev-list", "--count", "HEAD"], in: site.host) == "4")
        #expect(try EditedSite.git(["status", "--porcelain"], in: site.host) == "")
    }

    @Test("a change the other app has since taken back isn't restored, and the edit on it is set aside (#2591)")
    func neverRestoresAnOutsideChange() async throws {
        let site = try EditedSite()
        defer { site.cleanUp() }
        // Shown in the preview while it was there, then undone in the other app.
        _ = try site.edit("p.md", "outside\n", subject: ContainerEditExport.OutsideChange.subject)
        let edit = try site.edit("p.md", "outside, then edited\n")
        await #expect(throws: SiteRuntimePersistenceError.setAside(paths: ["p.md"], reason: .newerChanges)) {
            try await site.save(edit)
        }
        #expect(try String(contentsOf: site.host.appendingPathComponent("p.md"), encoding: .utf8) == "seed\n")
        #expect(try EditedSite.git(["rev-list", "--count", "HEAD"], in: site.host) == "1")
    }
    #endif
}

/// Takes bundles the way `InProcessEditPersistence` does, up to deciding what to write: it needs
/// the edit's base, and keeps the objects of an edit it then refuses.
private actor HostStandIn {
    private let repo: URL
    private var answers: [String: SiteRuntimePersistenceError] = [:]
    private(set) var saved: [String] = []

    init(repo: URL) { self.repo = repo }

    /// Makes importing `commit` fail with `error`, or work again with `nil`.
    func answer(_ commit: String, with error: SiteRuntimePersistenceError?) { answers[commit] = error }

    func run(bundle: URL, commit: String) throws {
        for base in ContainerEditExport.requiredCommits(ofBundle: try Data(contentsOf: bundle)) {
            guard (try? EditedSite.git(["cat-file", "-e", base], in: repo)) != nil else {
                throw ContainerEditExport.MissingBase(commit: base)
            }
        }
        try EditedSite.git(["bundle", "unbundle", bundle.path], in: repo)
        // git, unlike libgit2, wants a bundle's base to be reachable, not just present.
        try EditedSite.git(["update-ref", "refs/received/\(commit)", commit], in: repo)
        if let error = answers[commit] { throw error }
        saved.append(commit)
    }
}

/// Runs what `ContainerEditExport` execs in the guest against a local clone instead.
private actor LocalGuest: LocalContainerControl {
    private let clone: URL
    private var failures = 0
    private(set) var execCount = 0

    init(clone: URL) { self.clone = clone }

    func failNextExecs(_ count: Int) { failures = count }

    func exec(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ContainerExecResult {
        execCount += 1
        if failures > 0 {
            failures -= 1
            throw LocalContainerError.bootFailed("the container didn't answer")
        }
        return try EditedSite.run(argv.map { $0.replacingOccurrences(of: "/workspace/site", with: clone.path) }, in: clone)
    }

    func start(siteID: String, sourceRepo: URL, ref: String, onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void) async throws -> LocalContainerSession {
        throw LocalContainerError.bootFailed("not used here")
    }
    func stop(siteID: String) async throws {}
    func execInteractive(siteID: String, argv: [String], environment: [String: String], workingDirectory: String, onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void) async throws -> InteractiveExecHandle {
        InteractiveExecHandle(write: { _ in }, terminate: {})
    }
    func startWorkersDev(siteID: String, workers: [WorkerDescriptor], onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void) async throws -> URL {
        throw LocalContainerError.bootFailed("not used here")
    }
    func stopWorkersDev(siteID: String) async throws {}
}

/// A host repository with `p.md`, and a guest clone that records edits like the sidecar.
private struct EditedSite {
    let root: URL
    let host: URL
    let guest: URL
    let container: LocalGuest

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("unsaved-edit-\(UUID().uuidString)", isDirectory: true)
        host = root.appendingPathComponent("Source", isDirectory: true)
        guest = root.appendingPathComponent("guest", isDirectory: true)
        container = LocalGuest(clone: guest)
        for directory in [host, root.appendingPathComponent("Config", isDirectory: true)] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Self.git(["init", "-q", "-b", "main"], in: host)
        try Data("seed\n".utf8).write(to: host.appendingPathComponent("p.md"))
        try Self.git(["add", "-A"], in: host)
        try Self.git(["commit", "-q", "-m", "seed"], in: host)
        try Self.git(["clone", "-q", host.path, guest.path], in: root)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// Applies an edit in the guest and returns its commit, on `anglesite/edits`, whose parent is
    /// the edit before it. The guest's own branch doesn't move.
    func edit(_ path: String, _ contents: String, subject: String = "edit") throws -> String {
        let ref = "refs/heads/anglesite/edits"
        let parent = try (try? Self.git(["rev-parse", "-q", "--verify", ref], in: guest)) ?? Self.git(["rev-parse", "HEAD"], in: guest)
        let file = guest.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
        try Self.git(["read-tree", parent], in: guest)
        try Self.git(["add", "--", path], in: guest)
        let tree = try Self.git(["write-tree"], in: guest)
        try Self.git(["read-tree", "HEAD"], in: guest)
        let commit = try Self.git(["commit-tree", tree, "-p", parent, "-m", subject], in: guest)
        try Self.git(["update-ref", ref, commit], in: guest)
        return commit
    }

    func commitOnHost(_ path: String, _ contents: String) throws {
        try Data(contents.utf8).write(to: host.appendingPathComponent(path))
        try Self.git(["add", "--", path], in: host)
        try Self.git(["commit", "-q", "-m", "outside"], in: host)
    }

    /// Closing and opening a site makes a new guest from the host's repository.
    func reopen() throws {
        try FileManager.default.removeItem(at: guest)
        try Self.git(["clone", "-q", host.path, guest.path], in: root)
    }

    /// `path` as kept in each `Config/Set Aside/<time>/`.
    func setAsideCopies(_ path: String) throws -> [String] {
        let folder = root.appendingPathComponent("Config/Set Aside", isDirectory: true)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map { try String(contentsOf: $0.appendingPathComponent(path), encoding: .utf8) }
    }

    func previewed(_ path: String) throws -> String {
        try String(contentsOf: guest.appendingPathComponent(path), encoding: .utf8)
    }

    func save(_ commit: String, on standIn: HostStandIn) async throws {
        try await ContainerEditExport.exportAndImport(
            commit: commit, siteID: "s1", control: container, sourceDirectory: host, onLog: { _, _ in },
            importBundle: { bundle, commit, _ in try await standIn.run(bundle: bundle, commit: commit) })
    }

    #if canImport(Darwin)
    func save(_ commit: String) async throws {
        try await ContainerEditExport.exportAndImport(
            commit: commit, siteID: "s1", control: container, sourceDirectory: host, onLog: { _, _ in })
    }
    #endif

    struct GitFailed: Error { let detail: String }

    @discardableResult
    static func git(_ arguments: [String], in directory: URL) throws -> String {
        let result = try run(["git", "-c", "user.name=T", "-c", "user.email=t@example.com"] + arguments, in: directory)
        guard result.exitCode == 0 else { throw GitFailed(detail: result.stderr) }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func run(_ argv: [String], in directory: URL) throws -> ContainerExecResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = argv
        process.currentDirectoryURL = directory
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
}
