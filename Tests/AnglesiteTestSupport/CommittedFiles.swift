#if os(Windows)
@testable import AnglesiteCore
#else
import AnglesiteCore
#endif
import Foundation

/// A site's `Source/` as a git repository, for a test that checks what the app committed.
public enum CommittedFiles {
    /// Thrown when a `git` command the fixture needs fails.
    public struct GitFailure: Error {
        /// The arguments of the command that failed.
        public let arguments: [String]
    }

    /// Makes `directory` a repository and commits everything in it.
    ///
    /// - Parameter directory: The site's `Source/` directory.
    public static func start(in directory: URL) throws {
        try git(["init", "-q", "-b", "main"], in: directory)
        try git(["config", "user.name", "Test"], in: directory)
        try git(["config", "user.email", "test@example.invalid"], in: directory)
        try git(["add", "-A"], in: directory)
        try git(["commit", "-q", "-m", "init"], in: directory)
    }

    /// The files in `directory` with changes that aren't committed, as `git status` lists them.
    ///
    /// - Parameter directory: The site's `Source/` directory.
    /// - Returns: The list, or an empty string when everything is committed.
    public static func uncommitted(in directory: URL) throws -> String {
        try git(["status", "--porcelain"], in: directory)
    }

    /// The last committed contents of `path`.
    ///
    /// - Parameters:
    ///   - path: The file, relative to `directory`.
    ///   - directory: The site's `Source/` directory.
    /// - Returns: The file's text.
    public static func contents(of path: String, in directory: URL) throws -> String {
        try git(["show", "HEAD:\(path)"], in: directory)
    }

    /// Runs `git`, without the settings of this computer.
    ///
    /// - Parameters:
    ///   - arguments: What `git` gets.
    ///   - directory: The folder to run it in.
    /// - Returns: What it wrote.
    /// - Throws: ``GitFailure`` when it fails.
    @discardableResult
    public static func git(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: HostTool.git)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // The fixture doesn't depend on this machine's git setup.
        process.environment = ProcessInfo.processInfo.environment
            .merging(["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]) { $1 }
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw GitFailure(arguments: arguments) }
        return String(decoding: data, as: UTF8.self)
    }
}
