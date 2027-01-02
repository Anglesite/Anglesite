#if !canImport(Darwin)
import Foundation

/// The `git` command of Linux and Windows, for the history of a site. The Mac app has libgit2 for that.
enum HostGit {
    /// Runs a command, and gives what it printed.
    ///
    /// - Returns: `nil` when the command fails. The log says why.
    static func run(_ arguments: [String], in folder: URL, source: String = "git:content") async -> String? {
        let result = try? await ProcessSupervisor.shared.run(
            source: source, executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: arguments, currentDirectoryURL: folder)
        guard let result, result.exitCode == 0 else { return nil }
        return result.stdout
    }

    /// The settings that a commit needs on a computer where nobody told git who they are, such as an
    /// owner's own PC (#969). Without them a commit fails, or git makes up an address from the computer's
    /// name. They are empty where git has a name and an address.
    static func identity(in folder: URL) async -> [String] {
        // `git var GIT_COMMITTER_IDENT` would put an error in the log at each change.
        let lines = await run(["config", "--get-regexp", #"^user\.(name|email)$"#], in: folder)?.split(whereSeparator: \.isNewline) ?? []
        // The last line of a setting holds, and it can be empty.
        let hasBoth = ["user.name", "user.email"].allSatisfy { key in
            lines.last { $0.hasPrefix(key) }?.dropFirst(key.count).contains { !$0.isWhitespace } == true
        }
        return hasBoth ? [] : ["-c", "user.name=Anglesite", "-c", "user.email=noreply@anglesite.app"]
    }
}
#endif
