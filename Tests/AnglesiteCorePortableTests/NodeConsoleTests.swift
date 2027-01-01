import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// The levels of a Node program in the container, which ``NodeConsole`` carries to the log.
struct NodeConsoleTests {
    @Test("The script joins the Node options that are there") func options() {
        #expect(NodeConsole.adding(to: ["A": "1"]) == ["A": "1", "NODE_OPTIONS": NodeConsole.option])
        #expect(NodeConsole.adding(to: ["NODE_OPTIONS": "--no-warnings"])
            == ["NODE_OPTIONS": "--no-warnings \(NodeConsole.option)"])
        // Node splits its options at spaces.
        #expect(!NodeConsole.option.contains(" "))
    }

    @Test("The output that goes into a message has no marks") func result() {
        let stderr = "\(ConsoleLevel.warn.marking("one"))\n  \(ConsoleLevel.error.marking("two"))\nthree"
        #expect(ContainerExecResult(exitCode: 1, stdout: "", stderr: stderr).stderr == "one\n  two\nthree")
    }

    /// Runs `code` in Node as the app does in the container, and returns what the log gets.
    private func log(of code: String, as name: String = "program.mjs") async throws -> [String] {
        let node = try #require(E2EPrerequisites.locateNode())
        let directory = FileManager.default.temporaryDirectory.appending(path: "node-console-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let program = directory.appending(path: name)
        try code.write(to: program, atomically: true, encoding: .utf8)
        let center = LogCenter()
        let result = try await ProcessSupervisor().run(
            source: "node", executable: node, arguments: [program.path],
            environment: NodeConsole.adding(to: [:]), logCenter: center)
        #expect(result.exitCode == 0)
        return await center.snapshot().map { "\($0.level) \($0.text)" }
    }

    @Test("Each console method has its level in the log", .enabled(if: E2EPrerequisites.locateNode() != nil))
    func methods() async throws {
        let lines = try await log(of: """
            console.warn("careful\\nvery");
            console.error("broken");
            console.assert(1 === 1, "not shown");
            console.assert(1 === 2, "not equal");
            console.group("more");
            console.warn("in it");
            process.stderr.write("progress\\n");
            """)
        #expect(lines.filter { $0 != "log more" } == [
            "warn careful", "warn very", "error broken", "assert Assertion failed: not equal", "warn   in it", "log progress",
        ])
    }

    @Test("A trace doesn't show how the app reads it", .enabled(if: E2EPrerequisites.locateNode() != nil))
    func trace() async throws {
        let lines = try await log(of: #"console.trace("here");"#)
        #expect(lines.first == "trace Trace: here")
        #expect(!lines.contains { $0.contains("base64") })
    }

    @Test("cf keeps its own levels", .enabled(if: E2EPrerequisites.locateNode() != nil)) func cf() async throws {
        #expect(try await log(of: #"console.error("Uploading")"#, as: "cf") == ["log Uploading"])
    }
}
