import Foundation

/// Changes single connections in the text of `src/data/translations.json` (#2947). Every other byte
/// stays the same: the order of the groups, the way that somebody wrote them, and members that the app
/// doesn't know. A new entry is one line, so that a commit shows one line for each page.
struct PageTranslationsText {
    typealias Entry = PageTranslations.Entry

    private var bytes: [UInt8]
    private(set) var groups: [[Entry]]

    /// - Parameter text: The file's text, or `nil` for a site that has no file yet.
    /// - Throws: when the text isn't what the template reads, so that it is never replaced.
    init(_ text: String?) throws {
        bytes = Array((text ?? "{\n  \"groups\": []\n}\n").utf8)
        groups = try Self.groups(in: bytes)
    }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    private static func groups(in bytes: [UInt8]) throws -> [[Entry]] {
        try JSONDecoder().decode(PageTranslations.self, from: Data(bytes)).groups
    }

    // MARK: - Changing

    /// Gives an entry these values, and leaves its other members alone.
    mutating func set(_ entry: Entry, at index: Int, inGroup group: Int) throws {
        let old = groups[group][index]
        guard old != entry, var object = JSONObjectText(text(ofEntry: index, inGroup: group)) else { return }
        if old.path != entry.path { try object.set("path", to: entry.path) }
        for (key, was, value) in [("file", old.file, entry.file), ("lang", old.lang, entry.lang)] where was != value {
            if let value { try object.set(key, to: value) } else { object.remove(key) }
        }
        bytes.replaceSubrange(entryRanges(group)[index], with: Array(object.text.utf8))
        groups = try Self.groups(in: bytes)
    }

    mutating func append(_ entry: Entry, toGroup group: Int) throws {
        append(try Self.text(of: entry), toArrayAt: groupRanges[group].lowerBound)
        groups = try Self.groups(in: bytes)
    }

    /// Adds a group after the others.
    mutating func appendGroup(_ entries: [Entry]) throws {
        try appendGroup(texts: entries.map(Self.text(of:)))
    }

    /// Puts the entries of the group at `other` at the end of the one at `group`, which comes first.
    mutating func merge(group other: Int, into group: Int) throws {
        let texts = groups[other].indices.map { text(ofEntry: $0, inGroup: other) }
        remove(at: other, from: groupRanges, ofArrayAt: arrayStart)
        for text in texts { append(text, toArrayAt: groupRanges[group].lowerBound) }
        groups = try Self.groups(in: bytes)
    }

    mutating func removeEntry(at index: Int, fromGroup group: Int) throws {
        remove(at: index, from: entryRanges(group), ofArrayAt: groupRanges[group].lowerBound)
        groups = try Self.groups(in: bytes)
    }

    mutating func removeGroup(at index: Int) throws {
        remove(at: index, from: groupRanges, ofArrayAt: arrayStart)
        groups = try Self.groups(in: bytes)
    }

    /// Takes an entry out of its group into a group of its own.
    mutating func separateEntry(at index: Int, inGroup group: Int) throws {
        let text = text(ofEntry: index, inGroup: group)
        try removeEntry(at: index, fromGroup: group)
        try appendGroup(texts: [text])
    }

    private mutating func appendGroup(texts: [String]) throws {
        let start = lineStart(inArrayAt: arrayStart)
        let group = if start.contains("\n") {
            "[" + texts.map { start + "  " + $0 }.joined(separator: ",") + start + "]"
        } else {
            "[" + texts.joined(separator: ", ") + "]"
        }
        append(group, toArrayAt: arrayStart)
        groups = try Self.groups(in: bytes)
    }

    private static func text(of entry: Entry) throws -> String {
        let members = [("path", entry.path), ("file", entry.file), ("lang", entry.lang)]
        return "{ " + (try members.compactMap { key, value in
            try value.map { "\"\(key)\": \(try JSONObjectText.literal($0))" }
        }).joined(separator: ", ") + " }"
    }

    private func text(ofEntry index: Int, inGroup group: Int) -> String {
        String(decoding: bytes[entryRanges(group)[index]], as: UTF8.self)
    }

    // MARK: - Arrays

    private mutating func append(_ element: String, toArrayAt start: Int) {
        let space = lineStart(inArrayAt: start)
        if let last = elements(ofArrayAt: start).last {
            bytes.insert(contentsOf: Array(("," + space + element).utf8), at: last.upperBound)
        } else {
            let close = space.contains("\n") ? String(space.dropLast(2)) : ""
            bytes.replaceSubrange((start + 1)..<(valueEnd(from: start) - 1), with: Array((space + element + close).utf8))
        }
    }

    private mutating func remove(at index: Int, from elements: [Range<Int>], ofArrayAt start: Int) {
        if index > 0 {
            bytes.removeSubrange(elements[index - 1].upperBound..<elements[index].upperBound)
        } else if elements.count > 1 {
            bytes.removeSubrange(elements[0].lowerBound..<elements[1].lowerBound)
        } else {
            bytes.removeSubrange((start + 1)..<(valueEnd(from: start) - 1))
        }
    }

    /// The space before an element of the array: the one before its last element or, in an empty array,
    /// a new line that is indented by two spaces more than the array's own line.
    private func lineStart(inArrayAt start: Int) -> String {
        let elements = elements(ofArrayAt: start)
        if let last = elements.last {
            var space = last.lowerBound
            while Self.isSpace(bytes[space - 1]) { space -= 1 }
            let text = String(decoding: bytes[space..<last.lowerBound], as: UTF8.self)
            return text.isEmpty && elements.count == 1 ? " " : text
        }
        let line = bytes[..<start].lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? start
        let indent = bytes[line..<start].prefix { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
        return "\n" + String(decoding: indent, as: UTF8.self) + "  "
    }

    // MARK: - Reading the text

    private var groupRanges: [Range<Int>] { elements(ofArrayAt: arrayStart) }
    private func entryRanges(_ group: Int) -> [Range<Int>] { elements(ofArrayAt: groupRanges[group].lowerBound) }

    /// Where the `groups` array starts. The text was decoded, so it is an object that has one.
    private var arrayStart: Int {
        var found = 0
        var index = skippingSpace(from: 0) + 1
        while true {
            index = skippingSpace(from: index)
            guard bytes[index] == UInt8(ascii: "\"") else { return found }
            let keyEnd = valueEnd(from: index)
            let isGroups = Array(bytes[index..<keyEnd]) == Array("\"groups\"".utf8)
            let value = skippingSpace(from: skippingSpace(from: keyEnd) + 1)
            // A reader takes the last one when a key is there twice.
            if isGroups { found = value }
            index = skippingSpace(from: valueEnd(from: value))
            guard bytes[index] == UInt8(ascii: ",") else { return found }
            index += 1
        }
    }

    private func elements(ofArrayAt start: Int) -> [Range<Int>] {
        var found: [Range<Int>] = []
        var index = skippingSpace(from: start + 1)
        while bytes[index] != UInt8(ascii: "]") {
            let end = valueEnd(from: index)
            found.append(index..<end)
            index = skippingSpace(from: end)
            if bytes[index] == UInt8(ascii: ",") { index = skippingSpace(from: index + 1) }
        }
        return found
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        [UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "\t")].contains(byte)
    }

    private func skippingSpace(from index: Int) -> Int {
        bytes[index...].firstIndex { !Self.isSpace($0) } ?? bytes.endIndex
    }

    /// The end of the JSON value that starts at `start`.
    private func valueEnd(from start: Int) -> Int {
        var index = start
        var depth = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                index += 1
                while bytes[index] != UInt8(ascii: "\"") { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
                if depth == 0 { return index + 1 }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return index }
                depth -= 1
                if depth == 0 { return index + 1 }
            case UInt8(ascii: ",") where depth == 0:
                return index
            case let byte where depth == 0 && Self.isSpace(byte):
                return index
            default:
                break
            }
            index += 1
        }
        return index
    }
}
