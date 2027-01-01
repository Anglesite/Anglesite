import Foundation

extension MergeReader {
    /// A JSON file: each value of an object is a part with its name, and each value of an array is
    /// one too.
    static func json(_ text: String) -> MergeNode? {
        var cursor = Cursor(text)
        let open = cursor.takeSpace()
        guard let value = jsonValue(&cursor, prefix: "", key: wholeValueKey, depth: 0) else { return nil }
        let close = cursor.takeSpace()
        return cursor.isAtEnd ? MergeNode(open: open, children: [value], close: close, rule: .array) : nil
    }

    /// The name of a file's only value, so that it is never there twice. It isn't in
    /// ``SharedTextMerge/Question/place``.
    static let wholeValueKey = "{}"

    /// - Parameter prefix: The name and the colon before the value, for a value in an object.
    private static func jsonValue(_ cursor: inout Cursor, prefix: String, key: String?, depth: Int) -> MergeNode? {
        let start = cursor.index
        switch cursor.current {
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            guard depth < maximumDepth else { return nil }
            let isObject = cursor.current == UInt8(ascii: "{")
            let rule = isObject ? MergeGroupRule.object : .array
            let end = isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")
            cursor.index += 1
            _ = cursor.takeSpace()
            let open = prefix + cursor.text(from: start)
            var children: [MergeNode] = []
            if cursor.current == end {
                cursor.index += 1
                return MergeNode(open: open, children: [], close: isObject ? "}" : "]", rule: rule, key: key)
            }
            while true {
                var name: String?
                var childPrefix = ""
                if isObject {
                    let nameStart = cursor.index
                    guard cursor.current == UInt8(ascii: "\""), cursor.skipQuoted() else { return nil }
                    name = cursor.text(from: nameStart + 1, to: cursor.index - 1)
                    _ = cursor.takeSpace()
                    guard cursor.current == UInt8(ascii: ":") else { return nil }
                    cursor.index += 1
                    _ = cursor.takeSpace()
                    childPrefix = cursor.text(from: nameStart)
                }
                guard let child = jsonValue(&cursor, prefix: childPrefix, key: name, depth: depth + 1) else { return nil }
                children.append(child)
                let gapStart = cursor.index
                _ = cursor.takeSpace()
                if cursor.current == end {
                    cursor.index += 1
                    return MergeNode(
                        open: open, children: children, close: cursor.text(from: gapStart), rule: rule, key: key)
                }
                guard cursor.current == UInt8(ascii: ",") else { return nil }
                cursor.index += 1
                _ = cursor.takeSpace()
                children[children.count - 1].gap = cursor.text(from: gapStart)
            }
        case UInt8(ascii: "\""):
            guard cursor.skipQuoted() else { return nil }
        default:
            while let byte = cursor.current, !Cursor.isSpace(byte), !",]}:".utf8.contains(byte) { cursor.index += 1 }
            guard cursor.index > start else { return nil }
        }
        return MergeNode(prefix + cursor.text(from: start), key: key)
    }
}
