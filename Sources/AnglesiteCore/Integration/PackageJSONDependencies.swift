import Foundation

/// Reads and surgically rewrites the `dependencies`/`devDependencies` version
/// ranges and the `overrides` in a package.json's raw text. `apply` never re-serializes the whole
/// file — it only replaces the specific `"name": "range"` substrings for accepted
/// offers, leaving formatting, key order, comments-adjacent content, and any
/// dependency the site added on its own completely untouched.
public enum PackageJSONDependencies {
    /// Why ``extract(from:)`` couldn't read the file. A single case: apart from unparseable
    /// JSON, every shape degrades gracefully (missing sections just yield an empty result).
    public enum ExtractionError: Error, Equatable {
        /// The text isn't valid JSON with an object root — nothing can be safely read from it.
        case invalidJSON
    }

    /// `dependencies` and `devDependencies`, kept separate (unlike `extract`,
    /// which merges them). Used where the caller needs to know which section a
    /// package belongs to, not just its version range.
    public static func extractSections(from text: String) throws -> (dependencies: [String: String], devDependencies: [String: String]) {
        let object = try rootObject(of: text)
        let deps = object["dependencies"] as? [String: String] ?? [:]
        let devDeps = object["devDependencies"] as? [String: String] ?? [:]
        return (dependencies: deps, devDependencies: devDeps)
    }

    /// The union of `dependencies` and `devDependencies` (name -> version range).
    /// If a name appears in both sections, `devDependencies` wins (checked second).
    public static func extract(from text: String) throws -> [String: String] {
        let sections = try extractSections(from: text)
        var result = sections.dependencies
        result.merge(sections.devDependencies) { _, new in new }
        return result
    }

    /// The root-level `overrides` (#2673). An entry that is neither a string nor an object
    /// is left out.
    ///
    /// - Parameter text: The raw `package.json`.
    /// - Returns: `overrides` key → value; empty when the file has none.
    /// - Throws: ``ExtractionError/invalidJSON`` when the text has no object root.
    public static func extractOverrides(from text: String) throws -> [String: DependencyOverride] {
        let overrides = try rootObject(of: text)["overrides"] as? [String: Any] ?? [:]
        return overrides.compactMapValues(DependencyOverride.init(json:))
    }

    /// Every package the project declares, in any section npm installs from, with its range. npm
    /// checks `overrides` against all of these, not only the two sections ``extract(from:)`` reads.
    ///
    /// - Parameter text: The raw `package.json`.
    /// - Returns: Package name → version range.
    /// - Throws: ``ExtractionError/invalidJSON`` when the text has no object root.
    public static func extractDeclaredRanges(from text: String) throws -> [String: String] {
        let object = try rootObject(of: text)
        return ["peerDependencies", "optionalDependencies", "dependencies", "devDependencies"].reduce(into: [:]) {
            $0.merge(object[$1] as? [String: String] ?? [:]) { _, new in new }
        }
    }

    /// Everything in a `package.json` that decides what npm installs, in one comparable form. Two
    /// files with equal values can use one lockfile, whatever else they hold and in any order.
    ///
    /// - Parameter text: The raw `package.json`.
    /// - Returns: `nil` when the text has no object root.
    static func installInputs(of text: String) -> Data? {
        guard let object = try? rootObject(of: text) else { return nil }
        let sections = object.filter { key, value in
            [
                "dependencies", "devDependencies", "optionalDependencies", "peerDependencies",
                "peerDependenciesMeta", "bundleDependencies", "bundledDependencies", "overrides", "workspaces",
            ].contains(key) && (value as? [String: Any])?.isEmpty != true
        }
        return try? JSONSerialization.data(withJSONObject: sections, options: .sortedKeys)
    }

    private static func rootObject(of text: String) throws -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data),
              let object = json as? [String: Any]
        else { throw ExtractionError.invalidJSON }
        return object
    }

    /// Rewrites `text`, replacing the version-range string for each offer's
    /// package name wherever it appears as a `"name": "range"` pair *within the
    /// `dependencies`/`devDependencies` object spans* — never against the whole
    /// file. This matters because a future template dependency could share a
    /// name with an unrelated top-level key (a script name, `"version"`, a
    /// nested config value); scoping the match to the two known object spans
    /// means such a collision can never silently corrupt the wrong field. A
    /// name present in both `dependencies` and `devDependencies` gets the same
    /// new range in both places (matches `extract`'s dedup rule). A name not
    /// found in either span is silently ignored — `apply` never adds anything.
    public static func apply(_ offers: [DependencyUpdateOffer], to text: String) -> String {
        var result = text
        for offer in offers {
            let escapedName = NSRegularExpression.escapedPattern(for: offer.name)
            guard let regex = try? NSRegularExpression(pattern: "\"\(escapedName)\"\\s*:\\s*\"[^\"]*\"") else { continue }
            let replacement = "\"\(offer.name)\": \"\(offer.offeredRange)\""
            let template = NSRegularExpression.escapedTemplate(for: replacement)
            // Recompute each span against the current `result` (not once up front):
            // an earlier replacement in this same loop can shift the indices of a
            // later one, and a `Range<String.Index>` from a prior string value isn't
            // valid to reuse against a newly-mutated string.
            for key in ["dependencies", "devDependencies"] {
                guard let span = objectSpan(forKey: key, in: result) else { continue }
                let nsRange = NSRange(span, in: result)
                result = regex.stringByReplacingMatches(in: result, range: nsRange, withTemplate: template)
            }
        }
        return result
    }

    /// Inserts each offer's `"name": "range"` as a new first entry in its
    /// target `dependencies`/`devDependencies` section, copying the
    /// indentation of whatever currently comes first in that section. A
    /// section that isn't in `text` is made at the end of the file (#2773):
    /// a new Astro project has no `devDependencies`, and what a site publishes
    /// with goes there. An offer whose name is *already* a key in the
    /// target section is also silently skipped — inserting it anyway would
    /// produce a second `"name": ...` key in the same JSON object, which is
    /// semantically broken even though most parsers (including
    /// `JSONSerialization`) tolerate it by keeping only the last value. This
    /// shouldn't be reachable through the real `DependencySync.diff` ->
    /// `DependencySyncApplier` path (diff only offers additions for names
    /// absent from the site), but this function is public and should stay
    /// safe against a stale or already-present offer regardless of caller
    /// discipline.
    public static func applyAdditions(_ offers: [DependencyAdditionOffer], to text: String) -> String {
        var result = text
        for offer in offers {
            let key = offer.section == .devDependencies ? "devDependencies" : "dependencies"
            guard let span = objectSpan(forKey: key, in: result) else {
                result = addingSection(key, with: offer, to: result)
                continue
            }
            let escapedExistingName = NSRegularExpression.escapedPattern(for: offer.name)
            if let existsRegex = try? NSRegularExpression(pattern: "\"\(escapedExistingName)\"\\s*:"),
               existsRegex.firstMatch(in: result, range: NSRange(span, in: result)) != nil {
                continue
            }
            let openBrace = span.lowerBound
            let afterBrace = result.index(after: openBrace)
            var firstContent = afterBrace
            while firstContent < span.upperBound, result[firstContent].isWhitespace {
                firstContent = result.index(after: firstContent)
            }
            let escapedName = offer.name.replacingOccurrences(of: "\"", with: "\\\"")
            let escapedRange = offer.offeredRange.replacingOccurrences(of: "\"", with: "\\\"")
            let entry = "\"\(escapedName)\": \"\(escapedRange)\""
            if result[firstContent] != "}" {
                // Non-empty section: prepend as a new first entry, copying the
                // whitespace that currently precedes the existing first entry.
                let indent = String(result[afterBrace..<firstContent])
                result.insert(contentsOf: "\(indent)\(entry),", at: afterBrace)
            } else {
                // Empty section (`{}` or `{ }`): no existing indentation to copy.
                result.replaceSubrange(afterBrace..<firstContent, with: "\n  \(entry)\n")
            }
        }
        return result
    }

    /// `text` with a new section `key` that has `offer`, or `text` unchanged when it isn't a JSON
    /// object, or has something else under that name.
    private static func addingSection(_ key: String, with offer: DependencyAdditionOffer, to text: String) -> String {
        guard let root = try? rootObject(of: text), root[key] == nil,
              let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}")
        else { return text }
        let layout = Layout(leading: text[text.index(after: open)...].prefix(while: \.isWhitespace))
        let entry = layout.lineStart(2) + "\(quoted(offer.name)): \(quoted(offer.offeredRange))"
        let section = layout.lineStart(1) + "\(quoted(key)): {" + entry + layout.lineStart(1) + "}"
        return appending(section, toObject: open...close, closingWith: layout.lineStart(0), in: text)
    }

    /// Takes each package out of `dependencies` and `devDependencies`, with its comma, and leaves
    /// the rest of the file as it is.
    ///
    /// - Parameters:
    ///   - names: The packages to take out. One that isn't there is skipped.
    ///   - text: The raw `package.json`.
    /// - Returns: The new text.
    static func removing(_ names: [String], from text: String) -> String {
        var result = text
        for name in names {
            let entry = "\"\(NSRegularExpression.escapedPattern(for: name))\"\\s*:\\s*\"[^\"]*\""
            // After another entry it goes with the comma before it; as the first, with the one after.
            guard let regex = try? NSRegularExpression(pattern: "\\s*,\\s*\(entry)|\(entry)\\s*,\\s*|\(entry)") else { continue }
            for key in ["dependencies", "devDependencies"] {
                guard let span = objectSpan(forKey: key, in: result) else { continue }
                result = regex.stringByReplacingMatches(in: result, range: NSRange(span, in: result), withTemplate: "")
            }
        }
        return result
    }

    /// Adds each offer to the end of the root-level `overrides`, making that object at the end of
    /// the file when there is none (#2673). Unlike ``applyAdditions(_:to:)``, this has to be able
    /// to make its section: most projects that weren't scaffolded by Anglesite have no `overrides`,
    /// and the packages just added to them may not install without it. New lines copy the file's
    /// own indentation, and nothing else in the file changes but the comma before them.
    ///
    /// - Parameters:
    ///   - offers: The overrides to add. One whose key is already there is skipped.
    ///   - text: The raw `package.json`.
    /// - Returns: The new text, or `text` unchanged when there is nothing to add or `overrides`
    ///   isn't an object.
    public static func applyOverrides(_ offers: [DependencyOverrideOffer], to text: String) -> String {
        guard let root = try? rootObject(of: text),
              let rootOpen = text.firstIndex(of: "{"), let rootClose = text.lastIndex(of: "}")
        else { return text }
        let present = root["overrides"] as? [String: Any]
        guard present != nil || root["overrides"] == nil else { return text }
        let missing = offers.filter { present?[$0.key] == nil }
        guard !missing.isEmpty else { return text }

        let layout = Layout(leading: text[text.index(after: rootOpen)...].prefix(while: \.isWhitespace))
        let entries = missing
            .map { layout.lineStart(2) + "\(quoted($0.key)): \(rendered($0.value, depth: 2, layout: layout))" }
            .joined(separator: ",")
        if present == nil {
            let section = layout.lineStart(1) + "\"overrides\": {" + entries + layout.lineStart(1) + "}"
            return appending(section, toObject: rootOpen...rootClose, closingWith: layout.lineStart(0), in: text)
        }
        guard let span = objectSpan(forKey: "overrides", in: text) else { return text }
        return appending(
            entries, toObject: span.lowerBound...text.index(before: span.upperBound),
            closingWith: layout.lineStart(1), in: text)
    }

    /// How the file breaks and indents its lines, read from the whitespace after its first brace.
    private struct Layout {
        /// The file's own line break, or `nil` for a file written on one line.
        let lineBreak: String?
        let unit: String

        init(leading: Substring) {
            guard let last = leading.lastIndex(where: \.isNewline) else {
                lineBreak = nil
                unit = ""
                return
            }
            lineBreak = String(leading[last])
            unit = String(leading[leading.index(after: last)...])
        }

        /// What goes before something `depth` levels deep.
        func lineStart(_ depth: Int) -> String {
            lineBreak.map { $0 + String(repeating: unit, count: depth) } ?? " "
        }
    }

    /// Inserts `entries` after the last thing in the object whose braces are at `span`'s bounds.
    /// `closing` goes before the closing brace of an object that was empty; any other keeps its own.
    private static func appending(
        _ entries: String, toObject span: ClosedRange<String.Index>, closingWith closing: String, in text: String
    ) -> String {
        let inside = text.index(after: span.lowerBound)..<span.upperBound
        var result = text
        if let last = text[inside].lastIndex(where: { !$0.isWhitespace }) {
            result.insert(contentsOf: ",\(entries)", at: text.index(after: last))
        } else {
            result.replaceSubrange(inside, with: entries + closing)
        }
        return result
    }

    private static func rendered(_ value: DependencyOverride, depth: Int, layout: Layout) -> String {
        switch value {
        case .range(let range):
            return quoted(range)
        case .nested(let entries):
            guard !entries.isEmpty else { return "{}" }
            let lines = entries.sorted { $0.key < $1.key }.map {
                layout.lineStart(depth + 1) + "\(quoted($0.key)): \(rendered($0.value, depth: depth + 1, layout: layout))"
            }
            return "{" + lines.joined(separator: ",") + layout.lineStart(depth) + "}"
        }
    }

    /// `string` as a JSON string literal.
    private static func quoted(_ string: String) -> String {
        let escaped = string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Finds the `{ ... }` span (braces inclusive) of the object value for a
    /// top-level `"key": { ... }` entry, or `nil` if the key isn't present at
    /// the root of the document or isn't followed by an object. Brace-depth
    /// tracking skips over quoted string content (respecting `\"` escapes) so
    /// a version range or other string value can never be mistaken for a
    /// structural brace. Candidate matches of `"key": {` are checked against
    /// their enclosing brace depth so a nested object that happens to reuse
    /// the same key name (e.g. an `"overrides": { "dependencies": {...} }`
    /// block) is skipped in favor of the real top-level one.
    private static func objectSpan(forKey key: String, in text: String) -> Range<String.Index>? {
        let escapedKey = NSRegularExpression.escapedPattern(for: key)
        guard let keyRegex = try? NSRegularExpression(pattern: "\"\(escapedKey)\"\\s*:\\s*\\{") else { return nil }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let candidates = keyRegex.matches(in: text, range: fullRange)
        guard let matchRange = candidates.lazy
            .compactMap({ Range($0.range, in: text) })
            .first(where: { enclosingBraceDepth(in: text, upTo: $0.lowerBound) == 1 })
        else { return nil }

        let objectStart = text.index(before: matchRange.upperBound)  // the `{` itself
        var depth = 1
        var index = matchRange.upperBound
        var inString = false
        var escaped = false
        while index < text.endIndex {
            let char = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 {
                    return objectStart..<text.index(after: index)
                }
            }
            index = text.index(after: index)
        }
        return nil  // unbalanced braces — malformed input, no span to offer
    }

    /// The brace-nesting depth at `index`, counting only unclosed `{` seen so
    /// far (a root document's own top-level keys sit at depth 1, just inside
    /// its opening `{`). Quoted string content is skipped (respecting `\"`
    /// escapes) so braces inside a string value are never mistaken for
    /// structural ones.
    private static func enclosingBraceDepth(in text: String, upTo index: String.Index) -> Int {
        var depth = 0
        var inString = false
        var escaped = false
        var cursor = text.startIndex
        while cursor < index {
            let char = text[cursor]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
            }
            cursor = text.index(after: cursor)
        }
        return depth
    }
}
