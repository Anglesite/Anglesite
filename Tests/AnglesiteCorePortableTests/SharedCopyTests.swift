import AnglesiteTestSupport
import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

extension TeamGitTests {
/// What ``SharedCopy`` must do with every engine. On a Mac each test runs with libgit2 and with the
/// `git` program, so the two can't drift apart.
@Suite("SharedCopy", .timeLimit(.minutes(10)))
struct SharedCopyTests {
    enum Engine: String, CaseIterable, CustomTestStringConvertible {
        #if canImport(Darwin)
        case libgit2
        #endif
        case gitProgram

        var testDescription: String { rawValue }

        var live: any SharedCopyEngine {
            switch self {
            #if canImport(Darwin)
            case .libgit2: LibGit2SharedCopyEngine(tokenProvider: { nil })
            #endif
            case .gitProgram: GitProgramSharedCopyEngine(gitHubToken: { nil })
            }
        }
    }

    private static let ana = SharedCopyAuthor(name: "Ana Díaz", email: "ana@example.invalid")
    private static let git = PublishCheckoutTests.Fixture.git

    /// A shared copy with one version, and room for each person's own copy.
    private struct Team {
        let folder: URL
        let shared: URL
        let engine: any SharedCopyEngine
        /// Where each person gets the shared copy from.
        var address: String

        init(_ engine: Engine, files: [String: String]? = ["index.md": "# Hi\n", "menü/a b.md": "one\r\ntwo\r\n"]) throws {
            self.engine = engine.live
            folder = try makeTempDir(prefix: "shared-copy")
            shared = folder.appendingPathComponent("shared.git")
            address = shared.absoluteString
            _ = try git(["init", "-q", "--bare", "-b", "main", shared.path], folder)
            guard let files else { return }
            let first = folder.appendingPathComponent("first")
            for (path, text) in files { try PublishCheckoutTests.Fixture.write(text, first, path) }
            _ = try git(["init", "-q", "-b", "main"], first)
            _ = try git(["-c", "core.autocrlf=false", "add", "-A"], first)
            _ = try git(["commit", "-q", "-m", "first"], first)
            _ = try git(["push", "-q", shared.path, "main"], first)
        }

        func copy(for name: String) async throws -> SharedCopy {
            try await SharedCopy.make(from: address, at: folder.appendingPathComponent(name), engine: engine)
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    #if canImport(Darwin)
    /// Git's own small server, for the repositories in one folder.
    private struct GitServer {
        let address: String
        private let process = Process()

        init(folder: URL) throws {
            let port = try E2EServer.freePort()
            address = "git://127.0.0.1:\(port)"
            // The server itself: `git daemon` starts it as a second process, which would stay after the test.
            let programs = try SharedCopyTests.git(["--exec-path"], folder)
            process.executableURL = URL(fileURLWithPath: programs).appendingPathComponent("git-daemon")
            process.arguments = [
                "--listen=127.0.0.1", "--port=\(port)", "--reuseaddr", "--export-all", "--enable=receive-pack",
                "--base-path=\(folder.path)",
            ]
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func waitUntilReady(_ address: String) async throws {
            try await waitUntil("the test's server answers") {
                (try? SharedCopyTests.git(["ls-remote", address, "main"], FileManager.default.temporaryDirectory))?.isEmpty == false
            }
        }

        func stop() {
            // No `waitUntilExit()`: see `TestProgram`. Nothing in the tests needs the end of the server.
            kill(process.processIdentifier, SIGKILL)
        }
    }
    #endif

    /// Saves one edit on a person's computer.
    private static func edit(_ copy: SharedCopy, _ path: String, _ text: String?) async throws -> SharedCopyVersion {
        if let text {
            try PublishCheckoutTests.Fixture.write(text, copy.directory, path)
        } else {
            try FileManager.default.removeItem(at: copy.directory.appendingPathComponent(path))
        }
        _ = try git(["add", "-A"], copy.directory)
        _ = try git(["commit", "-q", "-m", "edit"], copy.directory)
        return try #require(try await copy.saved())
    }

    @Test("the first copy has the same bytes", arguments: Engine.allCases)
    func firstCopy(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let copy = try await team.copy(for: "ana")
        #expect(try Data(contentsOf: copy.directory.appendingPathComponent("menü/a b.md")) == Data("one\r\ntwo\r\n".utf8))
        let saved = try #require(try await copy.saved())
        #expect(try await copy.get() == saved)
        #expect(try await copy.changes(from: nil, to: saved).map(\.path) == ["index.md", "menü/a b.md"])
    }

    @Test("a first copy that fails leaves nothing, and a folder with files in it is never touched", arguments: Engine.allCases)
    func firstCopyFails(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let target = team.folder.appendingPathComponent("copy")
        await #expect(throws: SharedCopyFailure.self) {
            try await SharedCopy.make(from: team.folder.appendingPathComponent("none.git").absoluteString, at: target, engine: engine.live)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))

        try PublishCheckoutTests.Fixture.write("mine", target, "a.txt")
        await #expect(throws: SharedCopyFailure.self) { try await team.copy(for: "copy") }
        #expect(try String(contentsOf: target.appendingPathComponent("a.txt"), encoding: .utf8) == "mine")
    }

    @Test("a first copy that is cancelled ends with the cancel, and leaves nothing", arguments: Engine.allCases)
    func firstCopyCancelled(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let join = Task {
            // The cancel is there before the download starts.
            while !Task.isCancelled { await Task.yield() }
            return try await team.copy(for: "ana")
        }
        join.cancel()
        await #expect(throws: CancellationError.self) { try await join.value }
        #expect(!FileManager.default.fileExists(atPath: team.folder.appendingPathComponent("ana").path))
    }

    @Test("a send makes one version with the person's name, and another person gets it", arguments: Engine.allCases)
    func sendAndGet(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana"), ben = try await team.copy(for: "ben")
        let first = try await ana.get()
        _ = try await Self.edit(ana, "index.md", "# Hello\n")
        _ = try await Self.edit(ana, "new.bin", "a\0b")
        let saved = try await Self.edit(ana, "menü/a b.md", nil)

        let result = try await ana.send(saved, onto: first, message: "Ana's changes", author: Self.ana)
        guard case .sent(let version) = result else {
            Issue.record("\(result)")
            return
        }
        #expect(try await ana.saved() == saved, "the person's own history stays")
        #expect(try Self.git(["log", "--format=%an <%ae> %s", "-1", "main"], team.shared) == "Ana Díaz <ana@example.invalid> Ana's changes")
        #expect(try Self.git(["rev-list", "--count", "main"], team.shared) == "2")
        // A second send of the same files does nothing.
        #expect(try await ana.send(saved, onto: version, message: "Again", author: Self.ana) == .unchanged)

        #expect(try await ben.get() == version)
        #expect(try await ben.changes(from: first, to: version) == [
            .init(path: "index.md", kind: .changed), .init(path: "menü/a b.md", kind: .deleted), .init(path: "new.bin", kind: .added),
        ])
        #expect(try await ben.contents(of: "new.bin", at: version) == Data("a\0b".utf8))
        #expect(try await ben.contents(of: "menü/a b.md", at: #require(first)) == Data("one\r\ntwo\r\n".utf8))
        #expect(try await ben.contents(of: "menü/a b.md", at: version) == nil)
        #expect(try String(contentsOf: ben.directory.appendingPathComponent("index.md"), encoding: .utf8) == "# Hi\n", "the site's files stay")
    }

    @Test("who sends second is told, and replaces nothing", arguments: Engine.allCases)
    func overtaken(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana"), ben = try await team.copy(for: "ben")
        let first = try await ana.get()
        let fromAna = try await Self.edit(ana, "index.md", "Ana\n"), fromBen = try await Self.edit(ben, "index.md", "Ben\n")
        guard case .sent(let version) = try await ana.send(fromAna, onto: first, message: "Ana", author: Self.ana) else {
            Issue.record("the first one is sent")
            return
        }
        #expect(try await ben.send(fromBen, onto: first, message: "Ben", author: .init(name: "Ben", email: "")) == .overtaken(newest: version))
        #expect(try Self.git(["show", "main:index.md"], team.shared) == "Ana")
        // After the merge, the same files go on top of the newest version.
        guard case .sent = try await ben.send(fromBen, onto: version, message: "Ben", author: .init(name: "Ben", email: "")) else {
            Issue.record("the second one is sent after it got the first")
            return
        }
        #expect(try Self.git(["log", "--format=%an", "main"], team.shared) == "Ben\nAna Díaz\nT")
    }

    /// libgit2 gets a server, because in a folder on the same computer it doesn't compare versions when
    /// it writes. To a server it sends the version that it saw, and the server compares.
    @Test("when four people send at the same time, one version arrives", arguments: Engine.allCases)
    func sendTogether(engine: Engine) async throws {
        var team = try Team(engine)
        defer { team.remove() }
        #if canImport(Darwin)
        let server = try GitServer(folder: team.folder)
        defer { server.stop() }
        if engine == .libgit2 {
            team.address = server.address + "/shared.git"
            try await server.waitUntilReady(team.address)
        }
        #endif
        var copies: [(copy: SharedCopy, saved: SharedCopyVersion)] = []
        for name in ["ana", "ben", "cai", "dee"] {
            let copy = try await team.copy(for: name)
            copies.append((copy, try await Self.edit(copy, "index.md", "\(name)\n")))
        }
        let first = try await copies[0].copy.get()
        let sent = await withTaskGroup(of: SharedCopyVersion?.self) { group in
            for (copy, saved) in copies {
                group.addTask {
                    guard case .sent(let version) = try? await copy.send(saved, onto: first, message: "Together", author: Self.ana) else { return nil }
                    return version
                }
            }
            var sent: [SharedCopyVersion] = []
            for await case let version? in group { sent.append(version) }
            return sent
        }
        #expect(sent.count == 1)
        #expect(try Self.git(["rev-list", "--count", "main"], team.shared) == "2")
        #expect(try await copies[3].copy.get() == sent.first)
    }

    @Test("a shared copy with nothing in it takes the first version", arguments: Engine.allCases)
    func emptySharedCopy(engine: Engine) async throws {
        let team = try Team(engine, files: nil)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana"), ben = try await team.copy(for: "ben")
        #expect(try await ana.saved() == nil)
        #expect(try await ana.get() == nil)
        let fromAna = try await Self.edit(ana, "a.md", "A\n"), fromBen = try await Self.edit(ben, "b.md", "B\n")
        guard case .sent(let version) = try await ana.send(fromAna, onto: nil, message: "Ana", author: Self.ana) else {
            Issue.record("the first one is sent")
            return
        }
        #expect(try await ben.send(fromBen, onto: nil, message: "Ben", author: Self.ana) == .overtaken(newest: version))
    }

    @Test("without the shared copy, get and send fail and the person's work stays", arguments: Engine.allCases)
    func noConnection(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana")
        let first = try await ana.get()
        let saved = try await Self.edit(ana, "index.md", "Ana\n")
        try FileManager.default.removeItem(at: team.shared)
        await #expect(throws: SharedCopyFailure.self) { try await ana.get() }
        await #expect(throws: SharedCopyFailure.self) { try await ana.send(saved, onto: first, message: "Ana", author: Self.ana) }
        #expect(try await ana.saved() == saved)
        await #expect(throws: SharedCopyFailure.self) {
            try await SharedCopy(directory: team.folder.appendingPathComponent("none"), engine: engine.live).saved()
        }
    }

    @Test("a name and an address can't change the form of a version")
    func author() {
        let author = SharedCopyAuthor(name: " A <b>\nc ", email: "<a@example.invalid>")
        #expect(author.name == "A  b  c")
        #expect(author.email == "a@example.invalid")
        #expect(SharedCopyAuthor(name: "<>", email: "").name == "Anglesite")
        #expect(SharedCopyVersion("main") == nil)
        #expect(SharedCopyVersion(String(repeating: "a", count: 40))?.id.count == 40)
    }

    @Test("a file with the name of the new copy is never deleted", arguments: Engine.allCases)
    func firstCopyOverFile(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        try PublishCheckoutTests.Fixture.write("mine", team.folder, "copy")
        await #expect(throws: SharedCopyFailure.self) { try await team.copy(for: "copy") }
        #expect(try String(contentsOf: team.folder.appendingPathComponent("copy"), encoding: .utf8) == "mine")
    }

    @Test("a repository in a folder above the copy is never used", arguments: Engine.allCases)
    func parentRepository(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let inside = team.folder.appendingPathComponent("first/site")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        await #expect(throws: SharedCopyFailure.self) { try await SharedCopy(directory: inside, engine: engine.live).saved() }
    }

    @Test("when `main` is deleted on the server, nobody believes that it is still there", arguments: Engine.allCases)
    func deletedBranch(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana"), ben = try await team.copy(for: "ben")
        let first = try await ana.get()
        let saved = try await Self.edit(ben, "index.md", "Ben\n")
        _ = try Self.git(["update-ref", "-d", "refs/heads/main"], team.shared)
        #expect(try await ana.get() == nil)
        // It goes away during a send: there is no version to merge with.
        let deletes = Accident(engine: engine.live, afterPush: {
            _ = try Self.git(["update-ref", "-d", "refs/heads/main"], team.shared)
            throw SharedCopyFailure(reason: "the connection ended")
        })
        let interrupted = SharedCopy(directory: ben.directory, engine: deletes)
        #expect(try await interrupted.send(saved, onto: first, message: "Ben", author: Self.ana) == .overtaken(newest: nil))
        // A send after that puts the branch back with everything that was in it.
        guard case .sent = try await ben.send(saved, onto: first, message: "Ben", author: Self.ana) else {
            Issue.record("the branch is back")
            return
        }
        #expect(try Self.git(["log", "--format=%s", "main"], team.shared) == "Ben\nfirst")
    }

    @Test("a file that became a link is a change", arguments: Engine.allCases)
    func fileToLink(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let copy = try await team.copy(for: "ana")
        let first = try #require(try await copy.saved())
        // Straight into Git's list of files, because not every computer lets a test make a link.
        let blob = try Self.git(["rev-parse", "HEAD:index.md"], copy.directory)
        _ = try Self.git(["update-index", "--cacheinfo", "120000,\(blob),index.md"], copy.directory)
        _ = try Self.git(["commit", "-q", "-m", "link"], copy.directory)
        let second = try #require(try await copy.saved())
        #expect(try await copy.changes(from: first, to: second) == [.init(path: "index.md", kind: .changed, form: .other)])
        _ = try Self.git(["update-index", "--cacheinfo", "100755,\(blob),index.md"], copy.directory)
        _ = try Self.git(["commit", "-q", "-m", "program"], copy.directory)
        let third = try #require(try await copy.saved())
        #expect(try await copy.changes(from: nil, to: third).first == .init(path: "index.md", kind: .added, form: .executable))
    }

    @Test("a save takes only its own files, and the person's other changes stay as they were", arguments: Engine.allCases)
    func save(engine: Engine) async throws {
        let team = try Team(engine, files: ["a.md": "a\n", "b.md": "b\n", "c.md": "c\n", "d [1].md": "d\n"])
        defer { team.remove() }
        let copy = try await team.copy(for: "ana")
        let before = try #require(try await copy.saved())
        func write(_ text: String, _ path: String) throws { try PublishCheckoutTests.Fixture.write(text, copy.directory, path) }
        try write("a2\n", "a.md")
        try write("new\n", "new/é.md")
        try write("d2\n", "d [1].md")
        try FileManager.default.removeItem(at: copy.directory.appendingPathComponent("b.md"))
        try write("staged\n", "c.md")
        _ = try Self.git(["add", "c.md"], copy.directory)
        try write("other\n", "other.md")

        let written = ["a.md", "new/é.md", "d [1].md"], deleted = ["b.md", "never there.md"]
        let saved = try await copy.save(written: written, deleted: deleted, message: "From the team", author: Self.ana)
        #expect(try await copy.saved() == saved)
        #expect(try await Set(copy.changes(from: before, to: saved)) == [
            SharedCopyChange(path: "a.md", kind: .changed), SharedCopyChange(path: "b.md", kind: .deleted),
            SharedCopyChange(path: "new/é.md", kind: .added), SharedCopyChange(path: "d [1].md", kind: .changed),
        ])
        #expect(try Self.git(["-c", "core.quotePath=false", "status", "--porcelain"], copy.directory) == "M  c.md\n?? other.md")
        // A branch is still there, and no change makes no version.
        #expect(try Self.git(["symbolic-ref", "HEAD"], copy.directory) == "refs/heads/main")
        #expect(try await copy.save(written: written, deleted: deleted, message: "Again", author: Self.ana) == saved)
    }

    @Test("the history says who published, when and what, newest first", arguments: Engine.allCases)
    func publishes(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana"), ben = try await team.copy(for: "ben")
        let first = try #require(try await ana.get())
        for text in ["one", "two"] {
            _ = try await ana.send(Self.edit(ana, "index.md", text), onto: ana.get(), message: "Changed the page \(text)", author: Self.ana)
        }
        let newest = try #require(try await ben.get())
        let publishes = try await ben.publishes(after: first, upTo: newest)
        #expect(publishes.map(\.message) == ["Changed the page two", "Changed the page one"])
        #expect(publishes.allSatisfy { $0.author == "Ana Díaz" && abs($0.date.timeIntervalSinceNow) < 600 })
        #expect(publishes.first?.version == newest)
        #expect(try await ben.publishes(after: nil, upTo: newest).count == 3)
        #expect(try await ben.publishes(after: first, upTo: newest, limit: 1).count == 1)
        #expect(try await ben.publishes(after: newest, upTo: newest).isEmpty)
    }

    #if !os(Windows)
    @Test("a name that isn't UTF-8 is a failure, and not an empty list", arguments: Engine.allCases)
    func unreadableName(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let copy = try await team.copy(for: "ana")
        let first = try #require(try await copy.saved())
        let blob = try Self.git(["rev-parse", "HEAD:index.md"], copy.directory)
        let script = #"git commit-tree -m bad "$(printf '100644 blob \#(blob)\tcaf\351.md\n' | git mktree)""#
        let result = try await ProcessSupervisor.shared.run(
            source: "test", executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
            environment: ProcessInfo.processInfo.environment.merging([
                "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.invalid", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.invalid",
            ]) { $1 }, currentDirectoryURL: copy.directory)
        let bad = try #require(SharedCopyVersion(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
        await #expect(throws: SharedCopyFailure.self) { try await copy.changes(from: nil, to: bad) }
        await #expect(throws: SharedCopyFailure.self) { try await copy.changes(from: first, to: bad) }
    }
    #endif

    @Test("damaged history is a failure, and not \"no version\" or \"no file\"", arguments: Engine.allCases)
    func damaged(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let copy = try await team.copy(for: "ana")
        let saved = try await Self.edit(copy, "d/c.md", "C\n")
        func remove(_ id: String) throws {
            try FileManager.default.removeItem(at: copy.directory.appendingPathComponent(".git/objects/\(id.prefix(2))/\(id.dropFirst(2))"))
        }
        // An ASCII name, because `Process` on a Mac changes how the letters of an argument are composed.
        try remove(Self.git(["rev-parse", "HEAD:d"], copy.directory))
        await #expect(throws: SharedCopyFailure.self) { try await copy.contents(of: "d/c.md", at: saved) }
        try remove(saved.id)
        await #expect(throws: SharedCopyFailure.self) { try await copy.saved() }
    }

    @Test("a cancel ends the `git` program, and is no failure of the shared copy")
    func cancel() async throws {
        let team = try Team(.gitProgram)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana")
        // A connection that doesn't answer. Git starts this command for an SSH address.
        let started = team.folder.appendingPathComponent("started"), ends = team.folder.appendingPathComponent("ends")
        let command = "touch '\(started.path)'; until [ -e '\(ends.path)' ]; do sleep 0.1; done; :"
        _ = try Self.git(["config", "core.sshCommand", command], ana.directory)
        _ = try Self.git(["config", "ssh.variant", "ssh"], ana.directory)
        _ = try Self.git(["remote", "set-url", "origin", "ssh://example.invalid/shared.git"], ana.directory)
        let get = Task { try await ana.get() }
        try await waitUntil("the connection starts") { FileManager.default.fileExists(atPath: started.path) }
        get.cancel()
        try Data().write(to: ends)
        await #expect(throws: CancellationError.self) { try await get.value }
    }

    /// An engine with an accident in one step.
    struct Accident: SharedCopyEngine {
        let engine: any SharedCopyEngine
        /// In place of the first copy; gets the folder for it.
        var clone: (@Sendable (URL) async throws -> Void)?
        var afterPush: @Sendable () async throws -> Void = {}
        var canRecord = true
        var canWriteFiles = true
        /// Whether the system would ask the person for the sign-in, and whether it can't ask now.
        var asksForSignIn = false
        var isSilent = false

        var withoutUserInteraction: any SharedCopyEngine {
            var silent = self
            silent.isSilent = true
            return silent
        }

        func clone(from address: String, to directory: URL) async throws {
            if let clone { return try await clone(directory) }
            try await engine.clone(from: address, to: directory)
        }
        func writeFiles(in directory: URL) async throws {
            guard canWriteFiles else { throw SharedCopyFailure(reason: "no files now") }
            try await engine.writeFiles(in: directory)
        }
        func fetch(in directory: URL) async throws {
            if asksForSignIn && isSilent { throw SharedCopyFailure(reason: "no question now") }
            try await engine.fetch(in: directory)
        }
        func version(of reference: String, in directory: URL) async throws -> SharedCopyVersion? {
            try await engine.version(of: reference, in: directory)
        }
        func isVersion(_ version: SharedCopyVersion, in newer: SharedCopyVersion, in directory: URL) async throws -> Bool {
            try await engine.isVersion(version, in: newer, in: directory)
        }
        func tree(of version: SharedCopyVersion, in directory: URL) async throws -> String { try await engine.tree(of: version, in: directory) }
        func changes(from old: SharedCopyVersion?, to new: SharedCopyVersion, in directory: URL) async throws -> [SharedCopyChange] {
            try await engine.changes(from: old, to: new, in: directory)
        }
        func contents(of path: String, at version: SharedCopyVersion, in directory: URL) async throws -> Data? {
            try await engine.contents(of: path, at: version, in: directory)
        }
        func publishes(after old: SharedCopyVersion?, upTo new: SharedCopyVersion, limit: Int, in directory: URL) async throws -> [SharedCopyPublish] {
            try await engine.publishes(after: old, upTo: new, limit: limit, in: directory)
        }
        func save(written: [String], deleted: [String], message: String, author: SharedCopyAuthor, in directory: URL) async throws -> SharedCopyVersion {
            try await engine.save(written: written, deleted: deleted, message: message, author: author, in: directory)
        }
        func commit(
            filesOf saved: SharedCopyVersion, after parent: SharedCopyVersion?, message: String, author: SharedCopyAuthor, in directory: URL
        ) async throws -> SharedCopyVersion {
            try await engine.commit(filesOf: saved, after: parent, message: message, author: author, in: directory)
        }
        func push(_ version: SharedCopyVersion, in directory: URL) async throws {
            try await engine.push(version, in: directory)
            try await afterPush()
        }
        func record(_ version: SharedCopyVersion, in directory: URL) async throws {
            guard canRecord else { throw SharedCopyFailure(reason: "the disk is full") }
            try await engine.record(version, in: directory)
        }
    }

    @Test("a version that arrived is sent, also when the connection ended or the note of it failed", arguments: Engine.allCases)
    func arrived(engine: Engine) async throws {
        let team = try Team(engine)
        defer { team.remove() }
        let ana = try await team.copy(for: "ana"), ben = try await team.copy(for: "ben")
        let first = try await ana.get()
        let fromAna = try await Self.edit(ana, "index.md", "Ana\n"), fromBen = try await Self.edit(ben, "b.md", "Ben\n")

        // The connection ends after the version arrived, and then another person's version goes on top of it.
        let ends = Accident(engine: engine.live, afterPush: {
            _ = try await ben.send(fromBen, onto: ben.get(), message: "Ben", author: Self.ana)
            throw SharedCopyFailure(reason: "the connection ended")
        })
        let result = try await SharedCopy(directory: ana.directory, engine: ends).send(fromAna, onto: first, message: "Ana", author: Self.ana)
        guard case .sent(let version) = result else {
            Issue.record("\(result)")
            return
        }
        #expect(try Self.git(["log", "--format=%s", "main"], team.shared) == "Ben\nAna\nfirst")
        #expect(try Self.git(["rev-parse", "main~1"], team.shared) == version.id)

        let full = SharedCopy(directory: ana.directory, engine: Accident(engine: engine.live, canRecord: false))
        guard case .sent(let second) = try await full.send(fromAna, onto: ana.get(), message: "Ana again", author: Self.ana) else {
            Issue.record("the version is there, so it is sent")
            return
        }
        #expect(try await ana.get() == second)
    }

    /// The address of a shared copy can come from another person.
    private static let foreignAddresses = [
        "http://github.com/a/b.git", "https://github.com.example.invalid/a/b.git", "https://github.com:8443/a/b.git",
        "https://example.invalid/github.com/b.git", "https://x@github.com/a/b.git", "https://git.example.invalid/a/b.git",
    ]

    @Test("only an address of GitHub gets the app's GitHub access")
    func accessByAddress() async throws {
        let engine = GitProgramSharedCopyEngine(gitHubToken: { "token-for-github" })
        #expect(try await engine.access(to: "https://github.com/a/b.git", scope: .read)?.password == "token-for-github")
        for address in Self.foreignAddresses { #expect(try await engine.access(to: address, scope: .read) == nil, "\(address)") }
        #if canImport(Darwin)
        func isDefault(_ address: String) throws -> Bool {
            if case .default = try LibGit2SharedCopyEngine.credentials(for: address, tokenProvider: { "token-for-github" }, artifacts: nil) { true } else { false }
        }
        #expect(try !isDefault("https://github.com/a/b.git"))
        for address in Self.foreignAddresses { #expect(try isDefault(address), "\(address)") }
        #endif
    }

    @Test("a shared copy on Cloudflare gets a password for its own server, and never the GitHub access")
    func accessToCloudflare() async throws {
        let account = String(repeating: "a", count: 32)
        let address = try #require(ArtifactsRemote(accountID: account, namespace: "anglesite", repo: "site")).remoteURL
        let host = try #require(URL(string: address)?.host)
        func engine(signedIn: Bool) -> GitProgramSharedCopyEngine {
            let client = HTTPArtifactsClient(transport: { request in
                let json = #"{"success":true,"errors":[],"result":{"id":"t","plaintext":"one"}}"#
                return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!)
            })
            return GitProgramSharedCopyEngine(
                gitHubToken: { "token-for-github" },
                artifacts: ArtifactsGitAccess(client: client, cloudflareToken: { signedIn ? "cf" : nil }, accountID: { _ in account }))
        }
        await #expect(throws: SharedCopyFailure.self) { try await engine(signedIn: false).access(to: address, scope: .write) }
        let access = try #require(try await engine(signedIn: true).access(to: address, scope: .write))
        #expect(try await password(for: host, with: access) == "one")
        #expect(try await password(for: "b\(host)", with: access) == nil)
    }

    /// The `git` program asks its helpers for a password. Only the server that it is for may get it.
    @Test("a password goes to its own server and to no other, and isn't in the arguments")
    func access() async throws {
        let access = GitProgramSharedCopyEngine.Access(server: "https://github.com", user: "x-access-token", password: "token-for-github")
        #expect(try await password(for: "github.com", with: access) == "token-for-github")
        #expect(try await password(for: "github.com.example.invalid", with: access) == nil)
        #expect(!GitProgramSharedCopyEngine.settings(for: access).joined().contains("token-for-github"))
        #expect(GitProgramSharedCopyEngine.environment(for: nil)["GIT_ASKPASS"]?.isEmpty == true, "no window asks for a password")
    }

    private func password(for host: String, with access: GitProgramSharedCopyEngine.Access) async throws -> String? {
        let folder = try makeTempDir(prefix: "shared-copy-access")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = GitProgramSharedCopyEngine.settings(for: access).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = "printf 'protocol=https\\nhost=\(host)\\n\\n' | git \(settings.joined(separator: " ")) credential fill"
        var environment = GitProgramSharedCopyEngine.environment(for: access)
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        let output = try await ProcessSupervisor.shared.run(
            source: "test", executable: URL(fileURLWithPath: HostTool.path(of: "sh", posix: "/bin/sh")), arguments: ["-c", command],
            environment: environment, currentDirectoryURL: folder).stdout
        return output.split(whereSeparator: \.isNewline).first { $0.hasPrefix("password=") }.map { String($0.dropFirst("password=".count)) }
    }
}
}
