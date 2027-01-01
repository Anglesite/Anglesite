#if os(Windows)
import Foundation
import Testing
@testable import AnglesiteCore

/// What `ProcessSupervisor` promises, with programs that every Windows computer has (#568). With
/// `Foundation.Process` the empty argument and the two grandchild cases fail.
@Suite("ProcessSupervisor on Windows", .serialized)
struct ProcessSupervisorWindowsTests {
    private let cmd = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"] ?? "C:\\Windows\\System32\\cmd.exe")
    private let powershell = URL(
        fileURLWithPath: "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")

    private func isAlive(_ pid: String) async throws -> Bool {
        let result = try await ProcessSupervisor().run(
            source: "alive", executable: powershell,
            arguments: ["-NoProfile", "-Command", "if (Get-Process -Id \(pid) -ErrorAction SilentlyContinue) { 'yes' } else { 'no' }"],
            logCenter: LogCenter())
        return result.stdout.contains("yes")
    }

    @Test("run: both pipes, exit code, line endings")
    func runBothPipes() async throws {
        let center = LogCenter()
        let result = try await ProcessSupervisor().run(
            source: "w-run", executable: cmd, arguments: ["/d", "/c", "echo one& echo two& echo err 1>&2& exit 3"],
            logCenter: center)
        #expect(result.exitCode == 3)
        #expect(result.stdout == "one\r\ntwo\r\n")
        let lines = await center.snapshot().filter { $0.source == "w-run" && $0.stream == .stdout }.map(\.text)
        #expect(lines == ["one", "two"], "log lines: \(lines.map(\.debugDescription))")
    }

    @Test(
        "arguments reach the program unchanged",
        arguments: ["plain", "two words", "say \"hi\"", "back\\slash", "ends\\", "a b\\", "\\\"x", "", "50%PATH%", "a&b|c>d", "é ü 日本", "--k=v w", "a \u{301}b", "\"\u{301}"])
    func quoting(_ argument: String) async throws {
        let git = URL(fileURLWithPath: HostTool.git)
        let result = try await ProcessSupervisor().run(
            source: "w-quote", executable: git, arguments: ["rev-parse", "--sq-quote", argument, "end"],
            logCenter: LogCenter())
        #expect(result.stdout == " '\(argument)' 'end'\n")
    }

    @Test("large output on both pipes does not deadlock")
    func largeOutput() async throws {
        let result = try await ProcessSupervisor().run(
            source: "w-large", executable: powershell,
            arguments: ["-NoProfile", "-Command", "$s='x'*1000; 1..2000 | % { [Console]::Out.WriteLine($s); [Console]::Error.WriteLine($s) }"],
            logCenter: LogCenter())
        #expect(result.stdout.utf8.count == 2000 * 1002)
        #expect(result.stderr.utf8.count == 2000 * 1002)
    }

    @Test("launch: output reaches the log before waitForExit returns", .timeLimit(.minutes(1)))
    func launchDrains() async throws {
        let supervisor = ProcessSupervisor()
        let center = LogCenter()
        let handle = try await supervisor.launch(
            source: "w-launch", executable: cmd, arguments: ["/d", "/c", "echo one& echo two& exit 4"], logCenter: center)
        let reason = await supervisor.waitForExit(handle)
        #expect(reason == .exited(code: 4))
        let lines = await center.snapshot().filter { $0.source == "w-launch" && $0.stream == .stdout }.map(\.text)
        #expect(lines == ["one", "two"], "log lines: \(lines.map(\.debugDescription))")
    }

    @Test("launch: stdin reaches the child", .timeLimit(.minutes(1)))
    func launchStdin() async throws {
        let supervisor = ProcessSupervisor()
        let center = LogCenter()
        let handle = try await supervisor.launch(
            source: "w-stdin", executable: powershell,
            arguments: ["-NoProfile", "-Command", "$l=[Console]::In.ReadLine(); \"got $l\""], attachStdin: true, logCenter: center)
        try await supervisor.writeStdin(handle, Data("hello\n".utf8))
        _ = await supervisor.waitForExit(handle)
        let text = await center.snapshot().filter { $0.source == "w-stdin" }.map(\.text).joined()
        #expect(text.contains("got hello"))
    }

    @Test("terminate stops the child", .timeLimit(.minutes(1)))
    func terminateLeader() async throws {
        let supervisor = ProcessSupervisor()
        let handle = try await supervisor.launch(
            source: "w-term", executable: URL(fileURLWithPath: "C:\\Windows\\System32\\PING.EXE"),
            arguments: ["-n", "60", "127.0.0.1"], logCenter: LogCenter())
        let start = ContinuousClock.now
        await supervisor.terminate(handle, timeout: 5)
        let reason = await supervisor.waitForExit(handle)
        #expect(reason == .terminated)
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test("terminate also stops the child's own children", .timeLimit(.minutes(2)))
    func terminateTree() async throws {
        let supervisor = ProcessSupervisor()
        let center = LogCenter()
        let handle = try await supervisor.launch(
            source: "w-tree", executable: powershell,
            arguments: ["-NoProfile", "-Command", "$p=Start-Process ping -ArgumentList '-n 40 127.0.0.1' -NoNewWindow -PassThru; \"pid=$($p.Id)\"; Start-Sleep 40"],
            logCenter: center)
        var pid: String?
        let deadline = ContinuousClock.now + .seconds(30)
        while pid == nil, ContinuousClock.now < deadline {
            pid = await center.snapshot().first { $0.text.contains("pid=") }
                .map { String($0.text.drop { $0 != "=" }.dropFirst().prefix { $0.isNumber }) }
            try await Task.sleep(for: .milliseconds(100)) // sleep-is-subject: polls a real child process's output
        }
        let child = try #require(pid)
        let start = ContinuousClock.now
        await supervisor.terminate(handle, timeout: 3)
        let alive = try await isAlive(child)
        #expect(!alive, "the grandchild still runs after terminate")
        _ = await supervisor.waitForExit(handle)
        #expect(ContinuousClock.now - start < .seconds(15), "waitForExit waited for the grandchild's pipe")
    }

    @Test("terminate stops a grandchild whose parent has ended", .timeLimit(.minutes(1)))
    func terminateOrphan() async throws {
        let supervisor = InProcessBackend()
        // `ping` has the output pipes, so the supervisor can't see the end of them when `cmd` ends.
        let handle = try await supervisor.launch(
            SpawnSpec(
                executable: cmd, arguments: ["/d", "/c", "start /b ping -n 40 127.0.0.1 & echo spawned"],
                logSource: "w-orphan"),
            restartPolicy: .never, onRespawn: nil, logCenter: LogCenter())
        let deadline = ContinuousClock.now + .seconds(20)
        while WindowsProcess.isAlive(handle.pid), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100)) // sleep-is-subject: polls a real child process's end
        }
        #expect(!WindowsProcess.isAlive(handle.pid))

        let start = ContinuousClock.now
        await supervisor.terminate(handle, timeout: 1)
        _ = await supervisor.waitForExit(handle)
        #expect(ContinuousClock.now - start < .seconds(10), "waitForExit waited for the grandchild")
    }

    @Test("git's own sh is found when only git is on PATH")
    func shellBesideGit() throws {
        let git = URL(fileURLWithPath: HostTool.git)
        let shell = try #require(HostTool.shell(besideGit: git.path))
        #expect(shell.hasSuffix("bin/sh.exe") || shell.hasSuffix("bin\\sh.exe"), "\(shell)")
        #expect(HostTool.shell(besideGit: "C:\\no\\cmd\\git.exe") == nil)
    }

    @Test("the git in the app's own folder comes before the one on PATH")
    func appGit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("w-git-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(HostTool.git(in: folder) == nil)
        let git = folder.appendingPathComponent("git/cmd/git.exe"), shell = folder.appendingPathComponent("git/usr/bin/sh.exe")
        for file in [git, shell] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: cmd, to: file)
        }
        #expect(HostTool.git(in: folder) == git.path)
        #expect(HostTool.shell(besideGit: git.path) == shell.path)
    }

    // The installer of Git for Windows turns this setting on, and a person can have it in their own
    // file. A merge would then take each line of a page for a change. An older site can say only that its
    // files are text, and then `core.eol` decides.
    @Test("git keeps the line ends of a file, whatever the computer's own setup says",
          arguments: ["/usr/bin/git", "/usr/bin/env"], ["", "* text=auto\n"])
    func lineEnds(_ program: String, attributes: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("w-eol-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let setup = folder.appendingPathComponent("setup"), page = folder.appendingPathComponent("page.md")
        try Data("[core]\n\tautocrlf = true\n[user]\n\tname = Test\n\temail = test@example.invalid\n".utf8).write(to: setup)
        try Data("one\ntwo\n".utf8).write(to: page)
        try Data(attributes.utf8).write(to: folder.appendingPathComponent(".gitattributes"))
        let environment = ProcessInfo.processInfo.environment.merging(["GIT_CONFIG_GLOBAL": setup.path]) { $1 }
        for arguments in [["init", "-q"], ["add", "page.md"], ["commit", "-q", "-m", "page"], ["rm", "-q", "page.md"], ["reset", "-q", "--hard"]] {
            let result = try await ProcessSupervisor().run(
                source: "w-eol", executable: URL(fileURLWithPath: program),
                arguments: (program.hasSuffix("env") ? ["git"] : []) + arguments,
                environment: environment, currentDirectoryURL: folder)
            #expect(result.exitCode == 0, "\(arguments): \(result.stderr)")
        }
        #expect(try Data(contentsOf: page) == Data("one\ntwo\n".utf8))
    }

    @Test("runDetaching returns while a grandchild still runs", .timeLimit(.minutes(1)))
    func detaching() async throws {
        let start = ContinuousClock.now
        let result = try await ProcessSupervisor().runDetaching(
            source: "w-detach", executable: cmd, arguments: ["/d", "/c", "start /b ping -n 12 127.0.0.1 >nul & echo spawned"],
            logCenter: LogCenter())
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("spawned"))
        #expect(ContinuousClock.now - start < .seconds(6))
    }

    @Test("isAlive knows a running process from an ended one")
    func isAlive() throws {
        #expect(WindowsProcess.isAlive(ProcessInfo.processInfo.processIdentifier))
        #expect(!WindowsProcess.isAlive(0))
        let process = WindowsProcess()
        process.executableURL = cmd
        process.arguments = ["/d", "/c", "exit 0"]
        try process.run()
        process.waitUntilExit()
        // `process` still holds the handle here, so the id can't be another process's by now.
        #expect(!WindowsProcess.isAlive(process.processIdentifier))
        withExtendedLifetime(process) {}
    }

    @Test("a missing program throws")
    func missing() async throws {
        await #expect(throws: ProcessSupervisor.SupervisorError.self) {
            _ = try await ProcessSupervisor().run(
                source: "w-missing", executable: URL(fileURLWithPath: "C:\\no\\such.exe"), arguments: [], logCenter: LogCenter())
        }
    }

    // Foundation can't do this before Swift 6.4, the oldest version we support on Windows.
    @Test("a path deeper than 260 characters works")
    func longPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("w-long-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var folder = root
        for _ in 0..<12 { folder.appendPathComponent(String(repeating: "d", count: 30), isDirectory: true) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("page.md")
        try Data("x".utf8).write(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "x")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["page.md"])
    }
}
#endif
