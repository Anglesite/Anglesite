import Foundation

/// Changes single members of a JSON object in its own text. Everything else stays byte for byte:
/// the order of the keys, the spaces and line breaks, and members that the app doesn't know.
///
/// It works on UTF-8 bytes, because a Swift `Character` can hold a carriage return and a line feed
/// together, or a quotation mark with a combining mark after it.
struct JSONObjectText {
    private struct Member {
        let key: String
        /// From the key's first quotation mark to the end of the value.
        let whole: Range<Int>
        let value: Range<Int>
    }

    private var bytes: [UInt8]

    /// - Parameter text: Text that `JSONSerialization` reads as an object. `nil` for anything else.
    init?(_ text: String) {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any] else { return nil }
        bytes = Array(text.utf8)
    }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    /// Gives `key` a value: in place when the object has the key, and otherwise as its last member.
    mutating func set(_ key: String, to value: String) throws {
        try set(key, toJSON: Self.literal(value))
    }

    /// The same for a list, with one line for each value where the object itself has lines.
    mutating func set(_ key: String, to values: [String]) throws {
        let layout = layout
        let lines = try values.map { layout.lineStart(2) + (try Self.literal($0)) }
        try set(key, toJSON: "[" + lines.joined(separator: ",") + layout.lineStart(1) + "]")
    }

    /// Takes the member out, with its comma and the space before it.
    mutating func remove(_ key: String) {
        while let index = members.lastIndex(where: { $0.key == key }) {
            let members = members
            if index > 0 {
                bytes.removeSubrange(members[index - 1].whole.upperBound..<members[index].whole.upperBound)
            } else if members.count > 1 {
                bytes.removeSubrange(members[0].whole.lowerBound..<members[1].whole.lowerBound)
            } else {
                bytes.removeSubrange(members[0].whole)
            }
        }
    }

    private mutating func set(_ key: String, toJSON json: String) throws {
        let members = members
        // A reader takes the last one when a key is there twice.
        if let member = members.last(where: { $0.key == key }) {
            bytes.replaceSubrange(member.value, with: Array(json.utf8))
            return
        }
        let entry = "\(try Self.literal(key)): \(json)"
        if let last = members.last {
            bytes.insert(contentsOf: Array((",\(layout.lineStart(1))\(entry)").utf8), at: last.whole.upperBound)
        } else {
            let inside = (bytes.firstIndex(of: UInt8(ascii: "{"))! + 1)..<bytes.lastIndex(of: UInt8(ascii: "}"))!
            bytes.replaceSubrange(inside, with: Array("\n  \(entry)\n".utf8))
        }
    }

    private static func literal(_ value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Reading the text

    /// How the object breaks and indents its lines, from the space before its first key.
    private struct Layout {
        /// `nil` for an object on one line.
        var lineBreak: String?
        var unit = ""

        func lineStart(_ depth: Int) -> String {
            lineBreak.map { $0 + String(repeating: unit, count: depth) } ?? (depth == 1 ? " " : "")
        }
    }

    private var layout: Layout {
        guard let first = members.first, let open = bytes.firstIndex(of: UInt8(ascii: "{")) else {
            return Layout(lineBreak: "\n", unit: "  ")
        }
        let space = bytes[(open + 1)..<first.whole.lowerBound]
        guard let lineFeed = space.lastIndex(of: UInt8(ascii: "\n")) else { return Layout() }
        let hasReturn = lineFeed > space.startIndex && space[lineFeed - 1] == UInt8(ascii: "\r")
        return Layout(lineBreak: hasReturn ? "\r\n" : "\n", unit: String(decoding: space[(lineFeed + 1)...], as: UTF8.self))
    }

    /// The object's own members, in their order. The text is known to be JSON, so this only has to
    /// find where each one starts and ends.
    private var members: [Member] {
        var found: [Member] = []
        var depth = 0
        var key: (range: Range<Int>, name: String)?
        var valueStart: Int?
        var valueEnd = 0
        var index = 0

        func finishMember() {
            if let key, let valueStart {
                found.append(Member(key: key.name, whole: key.range.lowerBound..<valueEnd, value: valueStart..<valueEnd))
            }
            key = nil
            valueStart = nil
        }

        while index < bytes.count {
            let start = index
            switch bytes[index] {
            case UInt8(ascii: "\""):
                index += 1
                while bytes[index] != UInt8(ascii: "\"") { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
                if depth == 1, key == nil {
                    let range = start..<(index + 1)
                    let name = try? JSONSerialization.jsonObject(with: Data(bytes[range]), options: .fragmentsAllowed) as? String
                    key = (range, name ?? "")
                } else if depth == 1, valueStart == nil {
                    valueStart = start
                }
                valueEnd = index + 1
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                if depth == 1, valueStart == nil { valueStart = start }
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 { finishMember() }
                valueEnd = index + 1
            case UInt8(ascii: ",") where depth == 1:
                finishMember()
            case UInt8(ascii: ":"), UInt8(ascii: ","), UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "\t"):
                break
            default:
                if depth == 1, key != nil, valueStart == nil { valueStart = start }
                valueEnd = index + 1
            }
            index += 1
        }
        return found
    }
}
