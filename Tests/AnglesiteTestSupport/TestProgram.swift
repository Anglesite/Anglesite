#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if os(Windows)
@testable import AnglesiteCore
#else
import AnglesiteCore
#endif
import Foundation

/// Runs a short program, such as `git`, for a test that waits for its result without `await`.
///
/// Don't use `Process` with `waitUntilExit()` for that. `waitUntilExit()` returns only after Foundation
/// has received a message that the program ended, and that message needs a free thread. Tests that wait
/// like that at the same time can take all the threads. Then no message arrives, and every test waits
/// for ever (#199). Here the operating system itself says when the program has ended.
public enum TestProgram {
    /// Thrown when a program can't start, or doesn't end in time.
    public struct Failure: Error, CustomStringConvertible {
        /// What happened, with the command.
        public let description: String
    }

    /// Runs a program to its end.
    ///
    /// The program gets no input. What it writes goes to two files, so a process that it leaves behind
    /// can't keep the test waiting.
    ///
    /// - Parameters:
    ///   - argv: The program, as a path or as a name to find in `PATH`, and its arguments.
    ///   - directory: The folder to run it in.
    ///   - environment: Variables to add to those of the tests.
    ///   - limit: The seconds after which the program is stopped. Windows has no limit.
    /// - Returns: The exit code, and what the program wrote. A program that a signal ended has 128 and
    ///   the number of the signal.
    /// - Throws: ``Failure`` when the program can't start, or runs longer than `limit`.
    public static func run(
        _ argv: [String], in directory: URL, environment: [String: String] = [:], limit: TimeInterval = 60
    ) throws -> ContainerExecResult {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("test-program-\(UUID().uuidString)")
        let files = [output.appendingPathExtension("out"), output.appendingPathExtension("err")]
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        for file in files { try Data().write(to: file) }
        // A path starts as it is. `env` finds a name.
        let command = argv.first?.contains(where: { $0 == "/" || $0 == "\\" }) == true ? argv : ["/usr/bin/env"] + argv
        let environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let exitCode = try start(command, in: directory, environment: environment, files: files, limit: limit)
        return ContainerExecResult(
            exitCode: exitCode,
            stdout: String(decoding: try Data(contentsOf: files[0]), as: UTF8.self),
            stderr: String(decoding: try Data(contentsOf: files[1]), as: UTF8.self))
    }

    #if os(Windows)
    private static func start(
        _ command: [String], in directory: URL, environment: [String: String], files: [URL], limit: TimeInterval
    ) throws -> Int32 {
        let handles = try files.map { try FileHandle(forWritingTo: $0) }
        defer { for handle in handles { try? handle.close() } }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handles[0]
        process.standardError = handles[1]
        try process.run()
        // `WindowsProcess` waits for Windows itself, so this has no need of a free thread.
        process.waitUntilExit()
        return process.terminationStatus
    }
    #else
    private static func start(
        _ command: [String], in directory: URL, environment: [String: String], files: [URL], limit: TimeInterval
    ) throws -> Int32 {
        func check(_ result: Int32, _ step: String) throws {
            guard result == 0 else {
                throw Failure(description: "\(command.joined(separator: " ")): \(step): \(String(cString: strerror(result)))")
            }
        }
        // These two types are pointers on a Mac, and structs on Linux.
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        try check(posix_spawn_file_actions_init(&actions), "file actions")
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes), "attributes")
        defer { posix_spawnattr_destroy(&attributes) }

        try check(posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0), "input")
        for (number, file) in zip([Int32(1), 2], files) {
            try check(posix_spawn_file_actions_addopen(&actions, number, file.path, O_WRONLY | O_APPEND, 0), "output")
        }
        try check(posix_spawn_file_actions_addchdir_np(&actions, directory.path), "folder")
        // The program doesn't get the files that other tests have open. It has a process group of its own,
        // so that the limit also stops the programs that it started.
        #if canImport(Darwin)
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)), "flags")
        #else
        try check(posix_spawn_file_actions_addclosefrom_np(&actions, 3), "open files")
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)), "flags")
        #endif
        try check(posix_spawnattr_setpgroup(&attributes, 0), "process group")

        let arguments = command.map { strdup($0) } + [nil]
        let variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for text in arguments + variables { free(text) } }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, command[0], &actions, &attributes, arguments, variables), "start")

        let end = ContinuousClock.now.advanced(by: .seconds(limit))
        var status: Int32 = 0
        while true {
            let ended = waitpid(pid, &status, WNOHANG)
            if ended == pid { break }
            if ended == -1, errno != EINTR { try check(errno, "wait") }
            if ContinuousClock.now >= end {
                kill(-pid, SIGKILL)
                while waitpid(pid, &status, 0) == -1, errno == EINTR {}
                throw Failure(description: "\(command.joined(separator: " ")): stopped after \(limit) seconds")
            }
            usleep(1_000)
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }
    #endif
}
