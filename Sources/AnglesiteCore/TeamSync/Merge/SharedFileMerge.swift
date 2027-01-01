import Foundation

/// Merges one file that two people changed since they last had the same version. It is the same
/// code on every system, so a Mac and a PC give the same result.
///
/// The same function takes back an earlier publish: `base` is that publish, `ours` the site now, and
/// `theirs` the version before that publish.
public enum SharedFileMerge {
    /// What to do with the file.
    public enum Result: Sendable {
        /// Write these contents.
        case contents(Data)
        /// Delete the file: one person did, and the other didn't change it.
        case deleted
        /// Ask about some parts of the text. The rest of the file is merged.
        case parts(SharedTextMerge)
        /// Ask whose file to keep: both changed a file that isn't text, both added one under this
        /// name, or one deleted what the other changed.
        case wholeFile
        /// The app writes this file, so the newest app version decides and nobody is asked. Take
        /// the shared copy's file, then bring it up to date again.
        ///
        /// For `package.json` that isn't enough: a package that only this person added, for example
        /// with an integration, isn't in the shared copy's file. The caller adds it again.
        case appOwned
    }

    /// Merges a file.
    ///
    /// - Parameters:
    ///   - path: The file's path in `Source/`. It says how to read the file.
    ///   - base: The version that both people started from; `nil` when the file didn't exist.
    ///   - ours: This person's version; `nil` when they deleted it.
    ///   - theirs: The version in the shared copy; `nil` when it was deleted there.
    ///   - appOwnedPaths: The files that the app keeps up to date, from
    ///     ``TemplateScriptsManifest/appOwnedFiles(templateRoot:sourceDirectory:)``.
    /// - Returns: The merged file, or what to ask. When only one version changed, it is that version,
    ///   byte for byte.
    public static func merge(
        path: String, base: Data?, ours: Data?, theirs: Data?, appOwnedPaths: Set<String> = []
    ) -> Result {
        func result(_ contents: Data?) -> Result { contents.map(Result.contents) ?? .deleted }
        if ours == base || ours == theirs { return result(theirs) }
        if theirs == base { return result(ours) }
        if appOwnedPaths.contains(path) || packageFiles.contains(path) { return .appOwned }

        guard let base = base.flatMap(text), let ours = ours.flatMap(text), let theirs = theirs.flatMap(text) else {
            // Two versions of a text that differ only in their line ends are one version.
            if let ours = ours.flatMap(text), ours == theirs.flatMap(text) { return .contents(Data(ours.utf8)) }
            return .wholeFile
        }
        if ours == base || ours == theirs { return .contents(Data(theirs.utf8)) }
        if theirs == base { return .contents(Data(ours.utf8)) }

        let merge = merge(path: path, base: base, ours: ours, theirs: theirs)
        return merge.mergedText.map { .contents(Data($0.utf8)) } ?? .parts(merge)
    }

    /// Merges three texts with LF line ends.
    static func merge(path: String, base: String, ours: String, theirs: String) -> SharedTextMerge {
        let reader = reader(for: path)
        guard let b = reader(base), let o = reader(ours), let t = reader(theirs) else {
            return SharedTextMerge(
                base: MergeReader.lineFile(base), ours: MergeReader.lineFile(ours), theirs: MergeReader.lineFile(theirs))
        }
        if path == WebsiteAnalyticsAsset.configRelativePath {
            return SharedTextMerge(base: b, ours: o, theirs: t, combine: combineSetting)
        }
        if ["astro", "mdx"].contains(fileExtension(path)) {
            return SharedTextMerge(base: b, ours: o, theirs: t, finish: { MergeImports.restoring(in: $0, from: [theirs, ours]) })
        }
        return SharedTextMerge(base: b, ours: o, theirs: t)
    }

    /// npm's files. Their versions depend on each other, so they are never put together from parts.
    private static let packageFiles: Set<String> = ["package.json", "package-lock.json"]

    /// The text of `data` with LF line ends; `nil` for a file that isn't text.
    private static func text(_ data: Data) -> String? {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return nil }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private static func fileExtension(_ path: String) -> String {
        (path as NSString).pathExtension.lowercased()
    }

    private static func reader(for path: String) -> (String) -> MergeNode? {
        if path == WebsiteAnalyticsAsset.configRelativePath || path == EnvSchemaFile.path { return MergeReader.settings }
        return switch fileExtension(path) {
        case "md", "markdown", "mdoc", "mdx": MergeReader.markdown
        case "astro": MergeReader.astro
        case "html", "htm", "svg": { MergeReader.markup($0) }
        case "json", "webmanifest": MergeReader.json
        case "css": MergeReader.styleSheet
        default: MergeReader.lineFile
        }
    }

    /// The `.site-config` keys with a known answer: lists of hosts hold what both people added, and
    /// the newest app version stays.
    private static func combineSetting(name: String, base: String, ours: String, theirs: String) -> String? {
        func value(_ line: String) -> String {
            line.firstIndex(of: "=").map { line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? ""
        }
        switch name {
        case SiteConfigFile.cspKey, SiteConfigFile.frameKey:
            func hosts(_ line: String) -> [String] {
                value(line).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            let before = hosts(base), mine = hosts(ours), others = hosts(theirs)
            let kept = others.filter { mine.contains($0) || !before.contains($0) }
            let added = mine.filter { !before.contains($0) && !others.contains($0) }
            return "\(name)=\((kept + added).joined(separator: ","))"
        case "ANGLESITE_VERSION":
            return value(ours).compare(value(theirs), options: .numeric) == .orderedDescending ? ours : theirs
        default:
            return nil
        }
    }
}

/// Keeps the `import` of each component that a merged page uses. One person can remove the last use
/// of a component, and its import with it, while the other adds a use.
enum MergeImports {
    static func restoring(in text: String, from versions: [String]) -> String {
        var text = text
        var present = Set(imports(in: text).map(\.name))
        for (name, line) in versions.flatMap(imports) where !present.contains(name) && uses(name, in: text) {
            // A page that had this mistake before the merge keeps it.
            if versions.contains(where: { version in uses(name, in: version) && !imports(in: version).contains { $0.name == name } }) { continue }
            present.insert(name)
            if let last = imports(in: text).last.flatMap({ text.range(of: $0.line) }) {
                text.insert(contentsOf: "\n" + line, at: last.upperBound)
            } else if let front = MergeReader.split(text).front {
                // The code of an Astro file is between the `---` lines; in MDX it is after them.
                let isMDX = versions.contains { version in
                    MergeReader.split(version).body.split(separator: "\n").contains { $0 == line }
                }
                let place = isMDX ? "\(front.open)\(front.text ?? "")\(front.close)" : front.open
                text.insert(contentsOf: isMDX ? "\n\n" + line : line + "\n", at: text.index(text.startIndex, offsetBy: place.count))
            } else {
                text = line + "\n\n" + text
            }
        }
        return text
    }

    /// The names that an `import` gives to the file: `A`, `b` and `C` for
    /// `import A, { a as b, type C } from "…"`.
    static func names(in line: String) -> [String] {
        guard let match = line.prefixMatch(of: #/import\s([^"']*?)\sfrom\s*["']/#.dotMatchesNewlines()) else { return [] }
        return match.1
            .split { ",{}".contains($0) || $0.isNewline }
            .compactMap { $0.split(whereSeparator: \.isWhitespace).last.map(String.init) }
    }

    /// The imports of one default name, each on one line: `import Card from "…"`.
    private static func imports(in text: String) -> [(name: String, line: String)] {
        text.split(separator: "\n").compactMap { line in
            guard MergeReader.isImport(line), let match = line.prefixMatch(of: #/import\s+([A-Za-z_$][\w$]*)\s+from\s/#) else { return nil }
            return (String(match.1), String(line))
        }
    }

    private static func uses(_ name: String, in text: String) -> Bool {
        var rest = text[...]
        while let found = rest.range(of: "<" + name) {
            rest = rest[found.upperBound...]
            guard let next = rest.first else { return false }
            if next.isWhitespace || next == "/" || next == ">" { return true }
        }
        return false
    }
}
