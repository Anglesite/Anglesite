import Foundation

/// Small text edits of a site's `package.json` and `.gitignore` that leave every other byte as it is.
enum ProjectFileEdits {
    /// One npm script to change: the value it has now, and the new one.
    struct ScriptChange: Sendable, Equatable {
        let name: String
        let old: String
        let new: String
    }

    /// One `.gitignore` entry and the comment to write above it.
    struct IgnoreEntry: Sendable, Equatable {
        let entry: String
        let header: String
    }

    /// `contents` (a `package.json`) with every script in `changes` that still has its old value set
    /// to the new one, or `nil` when none does. Only the matched `"name": "value"` pairs change; every
    /// other byte, formatting included, stays. `nil` too when `contents` isn't a JSON object, or the
    /// edit would leave it one that doesn't read back as intended.
    static func updatingScripts(_ changes: [ScriptChange], in contents: String) -> String? {
        guard let scripts = scriptsObject(contents) else { return nil }
        var updated = contents
        var changed: [ScriptChange] = []
        for change in changes where scripts[change.name] == change.old {
            let pattern = NSRegularExpression.escapedPattern(for: jsonQuoted(change.name))
                + #"(\s*:\s*)"#
                + NSRegularExpression.escapedPattern(for: jsonQuoted(change.old))
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(updated.startIndex..., in: updated)
            // Exactly one pair, or the file holds the script twice (a nested "scripts" object, say)
            // and a text edit can't tell which one npm runs.
            guard regex.numberOfMatches(in: updated, range: range) == 1 else { return nil }
            let template = NSRegularExpression.escapedTemplate(for: jsonQuoted(change.name))
                + "$1"
                + NSRegularExpression.escapedTemplate(for: jsonQuoted(change.new))
            updated = regex.stringByReplacingMatches(in: updated, range: range, withTemplate: template)
            changed.append(change)
        }
        guard !changed.isEmpty, let after = scriptsObject(updated),
              changed.allSatisfy({ after[$0.name] == $0.new }) else { return nil }
        return updated
    }

    /// `contents` (a `.gitignore`) with every one of `entries` it doesn't list yet added at the end
    /// under its comment; `contents` unchanged when it lists them all.
    static func addingIgnoreEntries(_ entries: [IgnoreEntry], to contents: String) -> String {
        var lines = contents.isEmpty ? [] : contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        let listed = Set(lines.map { line -> String in
            var entry = line.trimmingCharacters(in: .whitespaces)
            if entry.hasPrefix("/") { entry.removeFirst() }
            if entry.hasSuffix("/") { entry.removeLast() }
            return entry
        })
        var added = false
        for item in entries {
            let bare = item.entry.hasSuffix("/") ? String(item.entry.dropLast()) : item.entry
            guard !listed.contains(bare) else { continue }
            if !lines.isEmpty { lines.append("") }
            lines.append(item.header)
            lines.append(item.entry)
            added = true
        }
        return added ? lines.joined(separator: "\n") + "\n" : contents
    }

    /// The `scripts` object of `contents`, string values only; `nil` when `contents` isn't a JSON
    /// object. A package without scripts reads as empty.
    static func scriptsObject(_ contents: String) -> [String: String]? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(contents.utf8))) as? [String: Any] else {
            return nil
        }
        return (object["scripts"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }

    /// `value` as a JSON string literal. It escapes backslashes and double quotes, so
    /// `value` can't hold control characters.
    private static func jsonQuoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
