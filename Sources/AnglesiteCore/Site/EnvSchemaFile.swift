import Foundation

/// A site's `.env.schema` (#2374): the one environment file that is committed with the site. It
/// names the secrets and settings the site's Worker reads, in the
/// [@env-spec](https://varlock.dev/env-spec/overview/) format, and holds no values, so someone who
/// clones the site and deploys it without the app knows what to set.
///
/// Every check that keeps environment files out of a push lets this file through only when it
/// holds no value. The pre-deploy scan applies the same rule (`envSchemaValueLine` in
/// `Resources/Template/scripts/pre-deploy-check.ts`); keep the two and their tests in step.
public enum EnvSchemaFile {
    /// Its path in `Source/`. A file with this name anywhere else is an ordinary environment file.
    public static let path = ".env.schema"

    /// The first line of `content` that holds, or could hold, a value (1-based), or `nil` when the
    /// file holds names only. Anything but a blank line, a comment or a bare `NAME=` counts. In a
    /// comment, a commented-out assignment counts, and so do `NAME=value` and `SOME_NAME: value`
    /// anywhere in it and an example value. A value written as plain prose isn't found.
    public static func firstValueLine(in content: String) -> Int? {
        let name = #/(?:export\s+)?[A-Za-z_][A-Za-z0-9_.\-]*\s*=/#
        let commentedAssignment = #/[#\s]*(?:export\s+)?[A-Za-z_][A-Za-z0-9_.\-]*\s*=\s*\S/#
        let mentionedValue = #/\b[A-Z][A-Z0-9_]*\s*=\s*\S|\b[A-Z][A-Z0-9]*_[A-Z0-9_]*\s*:\s*\S/#
            .wordBoundaryKind(.simple)
        let exampleValue = #/@(?:example|placeholder)\b/#.ignoresCase().wordBoundaryKind(.simple)
        for (index, raw) in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let allowed = line.hasPrefix("#")
                ? line.prefixMatch(of: commentedAssignment) == nil && line.firstMatch(of: mentionedValue) == nil
                    && line.firstMatch(of: exampleValue) == nil
                : line.isEmpty || line.wholeMatch(of: name) != nil
            if !allowed { return index + 1 }
        }
        return nil
    }

    /// Whether `gitignore` names the schema itself as a file to ignore: the owner's own choice to keep
    /// it out of the repo.
    public static func isIgnoredByName(in gitignore: String) -> Bool {
        gitignore.split(whereSeparator: \.isNewline).contains { line in
            ["", "/", "**/"].contains { "\($0)\(path)" == line.trimmingCharacters(in: .whitespaces) }
        }
    }

    /// Whether a change to the environment file at `path` in `sourceDirectory` may be committed: it
    /// is the schema, and it holds names only or was deleted. One that can't be read may not.
    public static func isCommittable(_ path: String, sourceDirectory: URL) -> Bool {
        guard path == Self.path else { return false }
        let file = sourceDirectory.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: file.path) else { return true }
        guard let content = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return firstValueLine(in: content) == nil
    }
}
