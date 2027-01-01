import Foundation

/// Finds the files of a shared site that a computer of the team can't have. Windows refuses some
/// names that a Mac and Linux accept, and Git then stops before it gives that computer any of the
/// new version. So the check is for the sender, before the files go out.
///
/// The names Windows refuses are in
/// [Naming Files, Paths, and Namespaces](https://learn.microsoft.com/windows/win32/fileio/naming-a-file).
public enum SharedSiteFileNames {
    /// Why a team can't share a file with this name.
    public enum Problem: Sendable, Hashable {
        /// Windows keeps the name for a device, such as `con.md`, or Git keeps it for itself.
        case reserved(name: String)
        /// Windows doesn't allow this character in a name.
        case character(Unicode.Scalar, name: String)
        /// The name ends with a dot or a space, which Windows removes.
        case finalDotOrSpace(name: String)
        /// The same name is there with other capital letters (or another form of the same accent),
        /// which is one file on a Mac, on a PC, or on both.
        case sameAs(path: String)
    }

    /// A file, and why the team can't share it.
    public struct Finding: Sendable, Hashable {
        /// The file's path in `Source/`.
        public let path: String
        /// The first problem in that path.
        public let problem: Problem
    }

    /// Checks all the files of a site together, because two names can be right each on its own.
    ///
    /// - Parameter paths: The `Source/`-relative paths of every file in the version to send, with
    ///   `/` between folders.
    /// - Returns: At most one finding for each path, sorted by path. It is empty when the whole team
    ///   can have the files.
    public static func findings(in paths: [String]) -> [Finding] {
        var findings: [Finding] = []
        // Each folder and file, by the names that a PC and a Mac would look it up with.
        var firstSpelling: [String: String] = [:]
        for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if let problem = names.lazy.compactMap(problem(inName:)).first {
                findings.append(Finding(path: path, problem: problem))
                continue
            }
            var partial = ""
            for name in names {
                partial += partial.isEmpty ? name : "/" + name
                let keys = lookupKeys(partial)
                // By bytes: Swift takes two forms of the same accent for equal.
                if let other = keys.lazy.compactMap({ firstSpelling[$0] }).first(where: { !$0.utf8.elementsEqual(partial.utf8) }) {
                    findings.append(Finding(path: path, problem: .sameAs(path: other)))
                    break
                }
                for key in keys { firstSpelling[key] = partial }
            }
        }
        return findings
    }

    /// Checks the name of one file or folder.
    ///
    /// - Parameter name: The name, without its folder.
    /// - Returns: The first problem, or `nil` when every system can have the name.
    public static func problem(inName name: String) -> Problem? {
        if let character = name.unicodeScalars.first(where: { $0.value < 0x20 || forbidden.contains($0) }) {
            return .character(character, name: name)
        }
        // A device's name stays one with any ending, and with spaces before it: `con .md`.
        let base = name.prefix { $0 != "." }.trimmingSuffix(" ").uppercased()
        if devices.contains(base) || gitNames.contains(name.lowercased()) { return .reserved(name: name) }
        if name.hasSuffix(".") || name.hasSuffix(" ") { return .finalDotOrSpace(name: name) }
        return nil
    }

    private static let forbidden = Set("<>:\"\\|?*".unicodeScalars)
    private static let devices: Set<String> = {
        let numbers = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "\u{B9}", "\u{B2}", "\u{B3}"]
        return Set(["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"] + numbers.flatMap { ["COM\($0)", "LPT\($0)"] })
    }()
    /// Git for Windows refuses these, because Windows can take them for the repository's folder.
    private static let gitNames: Set<String> = [".git", "git~1"]

    /// `path` as file systems that ignore capital letters compare it. NTFS changes one character into
    /// one character, and a Mac's APFS also takes `ß` for `ss`.
    private static func lookupKeys(_ path: String) -> [String] {
        let path = path.precomposedStringWithCanonicalMapping
        var key = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            let upper = scalar.properties.uppercaseMapping.unicodeScalars
            key.append(upper.count == 1 ? upper[upper.startIndex] : scalar)
        }
        return ["ntfs " + String(key), "apfs " + path.lowercased().uppercased().precomposedStringWithCanonicalMapping]
    }
}

private extension Substring {
    func trimmingSuffix(_ character: Character) -> Substring {
        var result = self
        while result.last == character { result.removeLast() }
        return result
    }
}
