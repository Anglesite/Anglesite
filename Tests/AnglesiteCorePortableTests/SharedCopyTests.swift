import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// What ``SharedCopy`` must do with every engine. On a Mac each test runs with libgit2 and with the
/// `git` program, so the two can't drift apart.
@Suite("SharedCopy", .serialized)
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
            for _ in 0..<100 {
                if (try? SharedCopyTests.git(["ls-remote", address, "main"], FileManager.default.temporaryDirectory))?.isEmpty == false { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw SharedCopyFailure(reason: "the test's server doesn't answer")
        }

        func stop() {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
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

    /// The `git` program asks its helpers for a password. Only GitHub may get the app's.
    @Test("the app's GitHub access goes to github.com and to no other server")
    func access() async throws {
        let folder = try makeTempDir(prefix: "shared-copy-access")
        defer { try? FileManager.default.removeItem(at: folder) }
        func password(for host: String) async throws -> String {
            let settings = GitProgramSharedCopyEngine.settings(withToken: true).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let command = "printf 'protocol=https\\nhost=\(host)\\n\\n' | git \(settings.joined(separator: " ")) credential fill"
            var environment = GitProgramSharedCopyEngine.environment(token: "token-for-github")
            environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
            environment["GIT_ASKPASS"] = nil
            environment["SSH_ASKPASS"] = nil
            return try await ProcessSupervisor.shared.run(
                source: "test", executable: URL(fileURLWithPath: HostTool.path(of: "sh", posix: "/bin/sh")), arguments: ["-c", command],
                environment: environment, currentDirectoryURL: folder).stdout
        }
        #expect(try await password(for: "github.com").contains("password=token-for-github"))
        #expect(try await !password(for: "github.com.example.invalid").contains("token-for-github"))
        #expect(!GitProgramSharedCopyEngine.settings(withToken: true).joined().contains("token-for-github"))
    }
}
