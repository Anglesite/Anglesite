import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// The helper that the tests use to run `git` and other short programs.
@Suite("TestProgram", .enabled(if: HostPlatform.isPOSIX, "runs /bin/sh"))
struct TestProgramTests {
    private let folder = FileManager.default.temporaryDirectory

    @Test("gives the exit code and what the program wrote, with the folder and the variables")
    func result() throws {
        let inside = try makeTempDir(prefix: "test-program")
        defer { try? FileManager.default.removeItem(at: inside) }
        let result = try TestProgram.run(
            ["sh", "-c", "pwd -P; cat; echo \"$WORD\" >&2; exit 3"], in: inside, environment: ["WORD": "menü"])
        #expect(result.exitCode == 3)
        #expect(result.stdout.hasSuffix(inside.lastPathComponent + "\n"))
        #expect(result.stderr == "menü\n")
        #expect(try TestProgram.run(["/bin/sh", "-c", "kill -9 $$"], in: folder).exitCode == 137)
        #expect(throws: TestProgram.Failure.self) { try TestProgram.run(["/none/program"], in: folder) }
    }

    @Test("a program that doesn't end is stopped, with the programs that it started")
    func limit() throws {
        let started = ContinuousClock.now
        #expect(throws: TestProgram.Failure.self) {
            try TestProgram.run(["sh", "-c", "sleep 60; true"], in: folder, limit: 0.2)
        }
        #expect(started.duration(to: .now) < .seconds(30))
    }

    /// With `Process` and `waitUntilExit()`, a Mac can wait here for ever (#199).
    @Test("many programs at the same time all end, when tests wait for them on Swift's own threads")
    func together() async throws {
        let codes = try await withThrowingTaskGroup(of: [Int32].self) { group in
            for _ in 0..<64 {
                group.addTask { try (0..<8).map { _ in try TestProgram.run(["true"], in: folder).exitCode } }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        #expect(codes == Array(repeating: 0, count: 64 * 8))
    }
}
