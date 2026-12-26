// Sources/AnglesiteCore/Authoring/FrontmatterDocument.swift
import Foundation

/// A read/write model of a content file's YAML frontmatter + body.
///
/// Unlike `Frontmatter.parse` (read-only, drops unknown keys, no serialization), this preserves
/// **every** source segment — known keys, unknown keys, comments, and blank lines — in order, each
/// with its verbatim source text. A key is re-rendered only when it is `set`. Consequences the
/// editor relies on:
///
/// - An unedited `parse(...).serialized()` is the identity (modulo uniform line-ending
///   normalization for mixed endings).
/// - Editing one field never disturbs untouched keys or the body.
/// - Form-only editing can never silently drop a hand-authored key or body content.
///
/// Scalar/array parsing reuses `Frontmatter`'s internal helpers, and values are the existing
/// `FrontmatterValue`. Pure value type, no I/O.
public struct FrontmatterDocument: Equatable, Sendable {
    /// One ordered segment of the frontmatter block. A `key` segment is editable; a raw segment
    /// (comment / blank / stray line) is opaque and always serialized verbatim.
    private struct Segment: Equatable {
        var key: String?               // nil ⟹ raw passthrough segment
        var value: FrontmatterValue?   // logical value for key segments
        var verbatim: [String]?        // original source lines; nil once a key segment is mutated
        /// `true` when the source lines hold more than `value` does; see `isReadInFull(_:)`.
        var hasMore = false
        /// The comment at the end of the key's own line, with the spaces before it. It stays when the
        /// value is edited.
        var comment = ""
    }

    private var segments: [Segment]
    /// Index into `segments` by key, for O(1) get/set. Only key segments are listed.
    ///
    /// Known limitation: if a malformed source has the **same key twice**, `indexByKey` points at
    /// the last occurrence (so get/set address it), but both segments remain in `segments`. An
    /// unedited round-trip still reproduces the duplicate verbatim (identity holds); editing that
    /// key re-renders only the last segment, leaving the first with its old value. Duplicate
    /// top-level keys are already invalid YAML, so this is accepted rather than de-duplicated.
    private var indexByKey: [String: Int]
    /// Text after the closing `---` fence, verbatim (internally newline = "\n").
    public var body: String
    private let newline: String
    private let hadFrontmatter: Bool
    /// The lines up to and with the opening `---`, and the closing one, verbatim: blank lines can come
    /// before the block, and spaces after a fence.
    private var opening = ["---"]
    private var closing = "---"
    /// Whether the source had anything (a body, or just a terminal newline) after the closing
    /// `---` fence. Distinguishes `"---\n…\n---"` (no trailing newline) from `"---\n…\n---\n"`, so
    /// `serialized()` doesn't inject a newline the source never had.
    private let hasBodySection: Bool

    /// The frontmatter keys in **source order** — the order a form editor should present fields
    /// in, so the UI mirrors the file the author actually wrote. Raw passthrough segments
    /// (comments, blank lines) are excluded.
    public var keys: [String] { segments.compactMap(\.key) }

    /// The logical value for `key`, or `nil` when the key isn't present. With a malformed
    /// duplicate key, this reads the last occurrence (see `indexByKey`).
    public func value(for key: String) -> FrontmatterValue? {
        guard let i = indexByKey[key] else { return nil }
        return segments[i].value
    }

    /// Whether ``value(for:)`` has all that the file says for `key`: `false` for a value in a form
    /// this doesn't read, such as a nested map or a list with comments in it. Setting such a key
    /// replaces all its lines, so a form shows it as locked instead. `true` for a missing key.
    public func isReadInFull(_ key: String) -> Bool {
        indexByKey[key].map { segments[$0].verbatim == nil || !segments[$0].hasMore } ?? true
    }

    /// Sets `key` to `value`, marking that one segment for re-render. This is the *only* way a
    /// segment loses its verbatim source text — an edited key serializes in canonical form
    /// (matching `ContentScaffold`'s rendering), while every untouched segment still round-trips
    /// byte-for-byte. A key not present yet is appended at the end of the frontmatter block.
    public mutating func set(_ value: FrontmatterValue, for key: String) {
        if let i = indexByKey[key] {
            segments[i].value = value
            segments[i].verbatim = nil   // force re-render
        } else {
            indexByKey[key] = segments.count
            segments.append(Segment(key: key, value: value, verbatim: nil))
        }
    }

    /// Removes `key` and its value lines from the frontmatter block, leaving every other segment
    /// (keys, comments, blank lines) verbatim — the same minimal-diff contract as ``set(_:for:)``.
    /// A no-op when the key isn't present. With a malformed duplicate key, every occurrence is
    /// removed, so ``value(for:)`` and the serialized text agree that the key is gone.
    public mutating func remove(_ key: String) {
        guard indexByKey[key] != nil else { return }
        segments.removeAll { $0.key == key }
        indexByKey = [:]
        for (i, seg) in segments.enumerated() {
            if let k = seg.key { indexByKey[k] = i }
        }
    }

    /// Renders the document back to file text. Unedited segments (and the body) are reproduced
    /// verbatim — so `parse(...).serialized()` with no intervening ``set(_:for:)`` is the identity
    /// — while edited keys re-render canonically. The source's original line ending (`\r\n` vs
    /// `\n`) is restored on the way out, and no trailing newline is invented for a source that
    /// ended flush against its closing `---` fence.
    public func serialized() -> String {
        guard hadFrontmatter else { return body.replacingOccurrences(of: "\n", with: newline) }
        var lines = opening
        for seg in segments {
            if let verbatim = seg.verbatim {
                lines.append(contentsOf: verbatim)
            } else if let key = seg.key, let value = seg.value {
                let rendered = Self.render(key: key, value: value).split(separator: "\n", maxSplits: 1)
                lines.append(rendered[0] + seg.comment)
                lines += rendered.dropFirst().map(String.init)
            }
        }
        lines.append(closing)
        var out = lines.joined(separator: "\n")
        if hasBodySection { out += "\n" + body }
        return out.replacingOccurrences(of: "\n", with: newline)
    }

    // MARK: Parse

    /// Parses `source` into an editable document. Never fails: a file with no leading `---` fence
    /// (or an unterminated one) becomes a body-only document that serializes back unchanged, so
    /// a malformed file can pass through the editor without being mangled. Every source line —
    /// including comments, blank lines, and lines this parser doesn't understand — is retained
    /// as a segment, which is what makes the unedited round-trip an identity.
    public static func parse(_ source: String) -> FrontmatterDocument {
        let newline = source.contains("\r\n") ? "\r\n" : "\n"
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")

        let all = normalized.components(separatedBy: "\n")
        // No leading fence, or an unterminated one — treat the whole source as body.
        guard let open = Frontmatter.openingFenceIndex(of: all), let close = Frontmatter.closingFenceIndex(of: all) else {
            return FrontmatterDocument(segments: [], indexByKey: [:], body: normalized,
                                       newline: newline, hadFrontmatter: false, hasBodySection: false)
        }
        // Anything after the closing fence (even just a terminal newline → one trailing "") means
        // the source had a body section to reproduce.
        let hasBodySection = (close + 1) < all.count
        let block = Array(all[(open + 1)..<close])
        // body = everything after the closing fence, rejoined (the leading separator after `---`
        // is represented by the first element being "").
        let body = Array(all[(close + 1)...]).joined(separator: "\n")

        var segments: [Segment] = []
        var indexByKey: [String: Int] = [:]
        var j = 0
        while j < block.count {
            let line = block[j]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Comment / blank / stray-indent → raw passthrough.
            let indented = (line.first == " " || line.first == "\t")
            if trimmed.isEmpty || trimmed.hasPrefix("#") || indented {
                segments.append(Segment(key: nil, value: nil, verbatim: [line]))
                j += 1
                continue
            }
            guard let (key, text) = Frontmatter.splitKeyValue(line) else {
                segments.append(Segment(key: nil, value: nil, verbatim: [line]))
                j += 1
                continue
            }

            let rawValue = Frontmatter.withoutComment(text)
            var comment = String(text.dropFirst(rawValue.count))
            if comment.hasPrefix("#") { comment = " " + comment }
            var verbatim = [line]
            var hasMore = false
            let value: FrontmatterValue
            let continuation = Frontmatter.continuation(of: rawValue, in: block[(j + 1)...])
            if !continuation.isEmpty {
                // Text over several lines (`description: >-`) belongs to its key: re-rendering only
                // the key's own line would leave the rest behind and break the file.
                let read = Frontmatter.value(rawValue, continuedBy: continuation)
                value = read ?? (rawValue.isEmpty ? Frontmatter.onlyValue(in: continuation) : nil) ?? .string(rawValue)
                hasMore = read == nil
                // This comment is between the items of a `[list]`, not after the value.
                if rawValue.hasPrefix("["), !comment.isEmpty {
                    hasMore = true
                    comment = ""
                }
                verbatim += continuation
                j += 1 + continuation.count
            } else if rawValue.isEmpty {
                // A bare `key:` header followed by `- …` lines is either a flat string list or a
                // list of records (`  - field: value` starts a record; deeper-indented
                // `field: value` lines continue it). Walk the block **once**, building both
                // readings, then let what the whole block actually contained decide.
                //
                // The rule: it is an object array iff at least one record anywhere in the block
                // consumed a continuation line.
                //
                // Why not "the first item parses as `key: value`" — that alone is far too weak.
                // `Frontmatter.splitKeyValue` splits on the first colon with no space required, so
                // unquoted flat-array items like `- https://example.com` (key "https") or
                // `- Monday: 9:00-17:00` (key "Monday") match it. Those are exactly the shapes of
                // two shipped `.stringArray` fields — `member.links` and `businessProfile.hours` —
                // and misreading one as an object array makes `TypedContentEditor.decode` yield an
                // empty list, which the next save writes back over the author's real data.
                //
                // Why the evidence must come from the *whole* block, not a peek at the first
                // record: records need not be uniform. A hand-edited, incrementally filled-in list
                // can easily put the short record first —
                //
                //     experience:
                //       - title: "Engineer"
                //       - title: "Intern"
                //         org: "Acme"
                //
                // — and judging from the first record alone would call that flat, stranding
                // `org: "Acme"` as an orphaned raw line detached from `experience` and showing the
                // editor zero rows. Scanning the whole block gets both orderings right.
                //
                // Documented trade-off: a block whose records are *all* single-field (nothing
                // indented under any dash) is read as a flat string list. Nothing in the source
                // distinguishes it from a flat list of `key: value`-shaped strings, and every
                // planned use of this primitive (h-resume `experience`/`education`:
                // title/org/start/end/description) has several fields in at least one record.
                // Losing real data is not an acceptable price for the degenerate case.
                var records: [[FrontmatterRecordField]] = []
                var items: [String] = []
                var sawContinuation = false
                // An edit writes the whole list again, without the comments in it.
                var hasComment = false
                func read(_ text: String) -> String {
                    let value = Frontmatter.withoutComment(text)
                    if value != text { hasComment = true }
                    return value
                }
                var k = j + 1
                while k < block.count, let itemText = Frontmatter.blockArrayItem(block[k]) {
                    let itemIndent = dashIndent(of: block[k])
                    var record: [FrontmatterRecordField] = []
                    if let (fieldKey, fieldRaw) = Frontmatter.splitKeyValue(itemText) {
                        record.append(FrontmatterRecordField(fieldKey, Frontmatter.parseScalarOrArray(read(fieldRaw))))
                    }
                    items.append(Frontmatter.unquote(read(itemText)))
                    verbatim.append(block[k])
                    k += 1
                    while k < block.count,
                          let (fieldKey, fieldRaw) = recordContinuation(block[k], dashIndent: itemIndent) {
                        record.append(FrontmatterRecordField(fieldKey, Frontmatter.parseScalarOrArray(read(fieldRaw))))
                        verbatim.append(block[k])
                        sawContinuation = true
                        k += 1
                    }
                    records.append(record)
                }
                // With no continuation anywhere, the inner loop consumed nothing, so `k` and
                // `verbatim` are exactly what a flat-only walk would have produced — the two
                // readings only diverge once there is record evidence.
                if sawContinuation {
                    value = .objectArray(records)
                } else {
                    value = items.isEmpty ? .string("") : .array(items)
                }
                // Lines after the last item that was read are still this key's: an item over several
                // lines, or one after a comment.
                let rest = Self.listRemainder(block[k...])
                verbatim += rest
                hasMore = !rest.isEmpty || hasComment
                j = k + rest.count
            } else {
                value = Frontmatter.parseScalarOrArray(rawValue)
                j += 1
            }
            indexByKey[key] = segments.count
            segments.append(Segment(key: key, value: value, verbatim: verbatim, hasMore: hasMore, comment: comment))
        }
        return FrontmatterDocument(segments: segments, indexByKey: indexByKey, body: body,
                                   newline: newline, hadFrontmatter: true, opening: Array(all[...open]),
                                   closing: all[close], hasBodySection: hasBodySection)
    }

    /// The lines that go on with a list after the items `parse` read: up to the next key, without
    /// the blank lines and comments before it.
    private static func listRemainder(_ lines: ArraySlice<String>) -> ArraySlice<String> {
        var rest = lines.prefix { Frontmatter.isBlankOrComment($0) || $0.first == " " || $0.first == "\t"
            || Frontmatter.blockArrayItem($0) != nil }
        while let last = rest.last, Frontmatter.isBlankOrComment(last) { rest.removeLast() }
        return rest
    }

    /// Leading-space count of a block-array item line — the indent its record's continuation lines
    /// must exceed.
    private static func dashIndent(of line: String) -> Int {
        line.prefix(while: { $0 == " " }).count
    }

    /// If `line` continues the record started by a `- key: value` item whose dash sits at
    /// `dashIndent`, returns that continuation's parsed `key: value`; otherwise `nil`.
    ///
    /// A continuation is indented strictly deeper than the dash, is not itself a new `-` item, and
    /// parses as `key: value`. Single source of truth for that shape: `parse` uses it both to
    /// *detect* an object array (peeking at the line after the first item) and to *consume* each
    /// record's remaining fields, so the two can't drift apart.
    private static func recordContinuation(_ line: String, dashIndent: Int) -> (key: String, value: String)? {
        guard Self.dashIndent(of: line) > dashIndent else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("-") else { return nil }
        return Frontmatter.splitKeyValue(trimmed)
    }

    // MARK: Render (mirrors ContentScaffold: double-quoted scalars, `[]` empty arrays, block lists)

    private static func render(key: String, value: FrontmatterValue) -> String {
        switch value {
        case .string(let s):
            return "\(key): \(Frontmatter.doubleQuoted(s))"
        case .bool(let b):
            // Bool fields canonicalize to true/false on write. YAML also accepts yes/no/on/off/1/0,
            // but we intentionally normalize here (matching ContentScaffold) — an edited bool loses
            // a non-canonical original spelling. Verbatim is still preserved for *unedited* bools.
            return "\(key): \(b)"
        case .number(let n):
            // Numbers serialize unquoted so YAML reads them as numbers (a quoted "4" fails a
            // collection's z.number() schema). Integral values drop the decimal point; the
            // magnitude guard avoids the Int(_:) overflow trap.
            return "\(key): \(formatNumber(n))"
        case .date(let s):
            // Already-formatted date scalar, emitted unquoted (matching ContentScaffold) so YAML
            // reads it as a date — a quoted scalar fails a non-coercing date schema.
            return "\(key): \(s)"
        case .array(let items):
            if items.isEmpty { return "\(key): []" }
            return ([ "\(key):" ] + items.map { "  - \(Frontmatter.doubleQuoted($0))" }).joined(separator: "\n")
        case .objectArray(let records):
            if records.isEmpty { return "\(key): []" }
            var lines = ["\(key):"]
            for record in records {
                if let first = record.first {
                    lines.append("  - \(first.name): \(renderScalar(first.value))")
                    for field in record.dropFirst() {
                        lines.append("    \(field.name): \(renderScalar(field.value))")
                    }
                } else {
                    lines.append("  - {}")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    private static func formatNumber(_ n: Double) -> String {
        (n == n.rounded() && abs(n) < 1e15) ? String(Int(n)) : String(n)
    }

    /// Renders one record field's value the same way its top-level `render(key:value:)` counterpart
    /// would, minus the `key: ` prefix (the caller supplies that at either 2- or 4-space indent).
    /// Exhaustive over every `FrontmatterValue` case for compiler-checked totality, even though
    /// record fields are conventionally scalar-only (see `FrontmatterValue.objectArray`'s doc
    /// comment) — `.array`/`.objectArray` never actually reach here in practice.
    private static func renderScalar(_ value: FrontmatterValue) -> String {
        switch value {
        case .string(let s): return Frontmatter.doubleQuoted(s)
        case .bool(let b): return "\(b)"
        case .number(let n): return formatNumber(n)
        case .date(let s): return s
        case .array(let items):
            if items.isEmpty { return "[]" }
            return "[" + items.map { Frontmatter.doubleQuoted($0) }.joined(separator: ", ") + "]"
        case .objectArray:
            return "[]"
        }
    }
}
