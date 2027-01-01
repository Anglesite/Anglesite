import Foundation

/// Where the host's command-line tools are. macOS and Linux have them at fixed paths. On Windows the
/// app brings its own `git` (`packaging/windows/get-git.ps1`), and the rest comes from `PATH`.
public enum HostTool {
    /// The path of `git`. On Windows it is the app's own, and without that, as in a build from
    /// source, the one on `PATH`. With neither it stays the POSIX path, so a launch fails with "file
    /// not found".
    public static let git: String = {
        #if os(Windows)
        if let folder = Bundle.main.executableURL?.deletingLastPathComponent(), let git = git(in: folder) { return git }
        #endif
        return path(of: "git", posix: "/usr/bin/git")
    }()

    /// The path of `name` in `PATH` on Windows, and `posix` on every other system.
    static func path(of name: String, posix: String) -> String {
        #if os(Windows)
        let search = ProcessInfo.processInfo.environment.first { $0.key.lowercased() == "path" }?.value ?? ""
        for folder in search.split(separator: ";") {
            let candidate = URL(fileURLWithPath: String(folder), isDirectory: true)
                .appendingPathComponent("\(name).exe")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate.path }
        }
        if name == "sh", let shell = shell(besideGit: git) { return shell }
        #endif
        return posix
    }

    #if os(Windows)
    /// The `git` that the app in `folder` brings, if it is there.
    static func git(in folder: URL) -> String? {
        let git = folder.appendingPathComponent("git/cmd/git.exe").path
        return FileManager.default.isExecutableFile(atPath: git) ? git : nil
    }

    /// What the app needs from every `git` on Windows, whatever the person's own setup says: the
    /// bytes of a file stay the same, and a path can have more than 260 characters.
    /// `core.eol` counts too: with `* text=auto` in a site, its default on Windows is CRLF.
    /// And git must not pack the repository on its own after a command: on Windows the command waits
    /// for that, which takes two minutes in a site with 2 GB of photos.
    static let gitSettings = [
        "-c", "core.autocrlf=false", "-c", "core.eol=lf", "-c", "core.longpaths=true", "-c", "maintenance.auto=false",
    ]

    /// The `sh` of the Git for Windows that `git` belongs to. Its installer puts only the `cmd`
    /// folder on `PATH`, which has no `sh`.
    static func shell(besideGit git: String) -> String? {
        // `git.exe` is in `cmd`, `bin`, or the `bin` of `ucrt64`, `mingw64` or `clangarm64`.
        var root = URL(fileURLWithPath: git).deletingLastPathComponent().deletingLastPathComponent()
        if ["ucrt64", "mingw64", "clangarm64"].contains(root.lastPathComponent.lowercased()) { root.deleteLastPathComponent() }
        // The small git that the app brings has no `bin`.
        return ["bin/sh.exe", "usr/bin/sh.exe"].map { root.appendingPathComponent($0).path }
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }
    #endif

    /// What to start on this system for a command that names a POSIX path: on Windows, ``git`` with
    /// its settings for `/usr/bin/git`, and the program that `/usr/bin/env` would look up.
    static func resolve(_ executable: URL, _ arguments: [String]) -> (executable: URL, arguments: [String]) {
        #if os(Windows)
        let path = executable.path
        if path.hasSuffix("/usr/bin/git") { return (URL(fileURLWithPath: git), gitSettings + arguments) }
        if path.hasSuffix("/usr/bin/env"), let name = arguments.first, !name.contains("=") {
            if name == "git" { return (URL(fileURLWithPath: git), gitSettings + arguments.dropFirst()) }
            return (URL(fileURLWithPath: Self.path(of: name, posix: name)), Array(arguments.dropFirst()))
        }
        #endif
        return (executable, arguments)
    }
}
