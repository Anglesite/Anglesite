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
        let known = await run(["-c", "user.useConfigOnly=true", "var", "GIT_COMMITTER_IDENT"], in: folder)
        return known == nil ? ["-c", "user.name=Anglesite", "-c", "user.email=noreply@anglesite.app"] : []
    }
}
#endif
