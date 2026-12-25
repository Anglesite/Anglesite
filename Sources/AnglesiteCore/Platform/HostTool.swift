import Foundation

/// Where the host's command-line tools are. macOS and Linux have them at fixed paths; Windows has
/// them wherever the installer put them, so there they come from `PATH`.
public enum HostTool {
    /// The path of `git`. On a Windows computer without git it stays the POSIX path, so a launch
    /// fails with "file not found".
    public static let git: String = path(of: "git", posix: "/usr/bin/git")

    /// The path of `name` in `PATH` on Windows, and `posix` on every other system.
    static func path(of name: String, posix: String) -> String {
        #if os(Windows)
        let search = ProcessInfo.processInfo.environment.first { $0.key.lowercased() == "path" }?.value ?? ""
        for folder in search.split(separator: ";") {
            let candidate = URL(fileURLWithPath: String(folder), isDirectory: true)
                .appendingPathComponent("\(name).exe")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate.path }
        }
        #endif
        return posix
    }

    /// What to start on this system for a command that names a POSIX path: on Windows, the `git`
    /// from `PATH` for `/usr/bin/git`, and the program that `/usr/bin/env` would look up.
    static func resolve(_ executable: URL, _ arguments: [String]) -> (executable: URL, arguments: [String]) {
        #if os(Windows)
        let path = executable.path
        if path.hasSuffix("/usr/bin/git") { return (URL(fileURLWithPath: git), arguments) }
        if path.hasSuffix("/usr/bin/env"), let name = arguments.first, !name.contains("=") {
            return (URL(fileURLWithPath: Self.path(of: name, posix: name)), Array(arguments.dropFirst()))
        }
        #endif
        return (executable, arguments)
    }
}
