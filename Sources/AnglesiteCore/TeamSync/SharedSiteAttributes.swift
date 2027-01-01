import Foundation

/// The `.gitattributes` of a site that more than one person edits. Without it, Git for Windows
/// gives text files other line ends than a Mac does, and a merge then takes each line of such a
/// file for a change.
///
/// A new site gets the file from the template. A site that is older gets the rules when it becomes
/// a shared one, which is when ``apply(sourceDirectory:templateDirectory:)`` runs: a site of one
/// person doesn't need them, and isn't changed.
public enum SharedSiteAttributes {
    /// The file's path in `Source/`.
    public static let path = ".gitattributes"

    /// Adds the template's rules that a site's file doesn't have.
    ///
    /// Git goes by the last line that matches, for each setting on its own. So the rules go before
    /// the site's own lines, and a rule that the owner wrote stays in effect. But an owner's line
    /// for every file, such as `* text=auto`, would then take away the rules for one kind of file.
    /// Those go directly after the last such line.
    ///
    /// - Parameters:
    ///   - template: The text of the template's file.
    ///   - contents: The text of the site's file; `nil` when it has none.
    /// - Returns: The text for the site's file. It is `contents` when no rule is missing.
    public static func addingRules(of template: String, to contents: String?) -> String {
        guard let contents, !contents.allSatisfy(\.isWhitespace) else { return template }
        let present = Set(lines(of: contents).map(rule))
        let missing = lines(of: template).map(rule).filter { !$0.isEmpty && !$0.hasPrefix("#") && !present.contains($0) }
        if missing.isEmpty { return contents }

        var start = "", rest = contents[...]
        var next = rest.startIndex
        while next < contents.endIndex {
            let end = contents[next...].firstIndex(where: \.isNewline).map { contents.index(after: $0) } ?? contents.endIndex
            if isForEveryFile(rule(contents[next..<end])) {
                start = String(contents[..<end])
                rest = contents[end...]
            }
            next = end
        }
        if start.isEmpty { return template + (template.hasSuffix("\n") ? "\n" : "\n\n") + contents }
        if start.last?.isNewline == false { start += "\n" }
        let general = missing.filter(isForEveryFile), kinds = missing.filter { !isForEveryFile($0) }
        return general.map { $0 + "\n" }.joined() + start + kinds.map { $0 + "\n" }.joined() + rest
    }

    private static func isForEveryFile(_ rule: String) -> Bool {
        ["* ", "** ", "**/* "].contains { rule.hasPrefix($0) }
    }

    /// Writes the rules into the site whose `Source/` is `sourceDirectory`.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - templateDirectory: The website template.
    /// - Returns: The `Source/`-relative paths it wrote, for the caller to commit.
    /// - Throws: An error of Foundation when a file can't be read or written. The site's file is
    ///   then as it was.
    public static func apply(sourceDirectory: URL, templateDirectory: URL) throws -> [String] {
        let template = try String(contentsOf: templateDirectory.appendingPathComponent(path), encoding: .utf8)
        let file = sourceDirectory.appendingPathComponent(path)
        let present = (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil
        let contents = present ? try String(contentsOf: file, encoding: .utf8) : nil
        let updated = addingRules(of: template, to: contents)
        if updated == contents { return [] }
        try updated.write(to: file, atomically: true, encoding: .utf8)
        return [path]
    }

    private static func lines(of text: String) -> [Substring] {
        text.split(whereSeparator: \.isNewline)
    }

    /// The rule on `line`, with one space between its words.
    private static func rule(_ line: some StringProtocol) -> String {
        line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
