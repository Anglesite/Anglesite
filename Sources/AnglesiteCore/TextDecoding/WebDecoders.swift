/// The decoders of the [Encoding standard](https://encoding.spec.whatwg.org), each for a full text and
/// not for a stream.
///
/// They follow the standard also where the bytes are wrong: an ASCII byte after a wrong lead byte
/// stays in the text, so that wrong bytes can't hide the `"` or the `<` that comes after them.
enum WebDecoders {
    private typealias Scalars = String.UnicodeScalarView

    private static let wrong: Unicode.Scalar = "\u{FFFD}"

    /// `index` has the code points for the bytes from 0x80.
    static func singleByte(_ bytes: ArraySlice<UInt8>, index: [UInt32]) -> String {
        var text = Scalars()
        text.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte < 0x80 {
                text.append(Unicode.Scalar(byte))
            } else {
                text.append(codePoint(Int(byte) - 0x80, in: index) ?? wrong)
            }
        }
        return String(text)
    }

    static func utf16(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var position = bytes.startIndex
        while position + 1 < bytes.endIndex {
            let first = UInt16(bytes[position]), second = UInt16(bytes[position + 1])
            units.append(bigEndian ? first << 8 | second : second << 8 | first)
            position += 2
        }
        let hasHalfUnit = position < bytes.endIndex
        // At the end, half a pair and half a unit together are one error.
        if hasHalfUnit, let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
        return String(decoding: units, as: UTF16.self) + (hasHalfUnit ? "\u{FFFD}" : "")
    }

    static func gb18030(_ bytes: ArraySlice<UInt8>) -> String {
        var text = Scalars()
        text.reserveCapacity(bytes.count)
        var position = bytes.startIndex
        while position < bytes.endIndex {
            let first = bytes[position]
            position += 1
            if first < 0x80 {
                text.append(Unicode.Scalar(first))
                continue
            }
            if first == 0x80 {
                text.append("€")
                continue
            }
            guard first != 0xFF else {
                text.append(wrong)
                continue
            }
            let rest = bytes[position...].prefix(3)
            guard let second = rest.first else {
                text.append(wrong)
                break
            }
            guard (0x30...0x39).contains(second) else {
                let offset = second < 0x7F ? 0x40 : 0x41
                let isTrail = (0x40...0x7E).contains(second) || (0x80...0xFE).contains(second)
                let pointer = (Int(first) - 0x81) * 190 + Int(second) - offset
                let found = isTrail ? codePoint(pointer, in: WebEncodingIndex.gb18030) : nil
                text.append(found ?? wrong)
                if found != nil || second >= 0x80 { position += 1 }
                continue
            }
            // Four bytes. When they are wrong, only the first one is lost.
            guard let third = rest.dropFirst().first else {
                text.append(wrong)
                break
            }
            guard (0x81...0xFE).contains(third) else {
                text.append(wrong)
                continue
            }
            guard let fourth = rest.dropFirst(2).first else {
                text.append(wrong)
                break
            }
            guard (0x30...0x39).contains(fourth) else {
                text.append(wrong)
                continue
            }
            let pointer = (Int(first) - 0x81) * 12_600 + (Int(second) - 0x30) * 1_260
                + (Int(third) - 0x81) * 10 + Int(fourth) - 0x30
            text.append(gb18030Range(pointer) ?? wrong)
            position += 3
        }
        return String(text)
    }

    private static func gb18030Range(_ pointer: Int) -> Unicode.Scalar? {
        guard pointer <= 39_419 || (189_000...1_237_575).contains(pointer) else { return nil }
        if pointer == 7_457 { return "\u{E7C7}" }
        guard let range = WebEncodingTables.gb18030Ranges.last(where: { $0.pointer <= pointer }) else { return nil }
        return Unicode.Scalar(range.codePoint + UInt32(pointer - range.pointer))
    }

    static func big5(_ bytes: ArraySlice<UInt8>) -> String {
        pairs(bytes, leads: { (0x81...0xFE).contains($0) }) { lead, trail, text in
            guard (0x40...0x7E).contains(trail) || (0xA1...0xFE).contains(trail) else { return false }
            let pointer = (Int(lead) - 0x81) * 157 + Int(trail) - (trail < 0x7F ? 0x40 : 0x62)
            // Four letters that Unicode has only as a letter and a mark.
            switch pointer {
            case 1133: text.append(contentsOf: "\u{CA}\u{304}".unicodeScalars)
            case 1135: text.append(contentsOf: "\u{CA}\u{30C}".unicodeScalars)
            case 1164: text.append(contentsOf: "\u{EA}\u{304}".unicodeScalars)
            case 1166: text.append(contentsOf: "\u{EA}\u{30C}".unicodeScalars)
            default: return append(codePoint(pointer, in: WebEncodingIndex.big5), to: &text)
            }
            return true
        }
    }

    static func eucKR(_ bytes: ArraySlice<UInt8>) -> String {
        pairs(bytes, leads: { (0x81...0xFE).contains($0) }) { lead, trail, text in
            guard (0x41...0xFE).contains(trail) else { return false }
            let pointer = (Int(lead) - 0x81) * 190 + Int(trail) - 0x41
            return append(codePoint(pointer, in: WebEncodingIndex.eucKR), to: &text)
        }
    }

    static func shiftJIS(_ bytes: ArraySlice<UInt8>) -> String {
        pairs(bytes, leads: { (0x81...0x9F).contains($0) || (0xE0...0xFC).contains($0) }, single: { byte in
            if byte == 0x80 { return "\u{80}" }
            return (0xA1...0xDF).contains(byte) ? halfWidthKatakana(byte - 0xA1) : nil
        }) { lead, trail, text in
            guard (0x40...0x7E).contains(trail) || (0x80...0xFC).contains(trail) else { return false }
            let pointer = (Int(lead) - (lead < 0xA0 ? 0x81 : 0xC1)) * 188 + Int(trail) - (trail < 0x7F ? 0x40 : 0x41)
            // Windows gives these to characters that the owner of the computer draws.
            if (8836...10_715).contains(pointer) {
                return append(Unicode.Scalar(UInt32(0xE000 + pointer - 8836)), to: &text)
            }
            return append(codePoint(pointer, in: WebEncodingIndex.jis0208), to: &text)
        }
    }

    static func eucJP(_ bytes: ArraySlice<UInt8>) -> String {
        var text = Scalars()
        text.reserveCapacity(bytes.count)
        let isHigh = { (byte: UInt8) in (0xA1...0xFE).contains(byte) }
        var position = bytes.startIndex
        while position < bytes.endIndex {
            var lead = bytes[position]
            position += 1
            if lead < 0x80 {
                text.append(Unicode.Scalar(lead))
                continue
            }
            guard lead == 0x8E || lead == 0x8F || isHigh(lead) else {
                text.append(wrong)
                continue
            }
            var index = WebEncodingIndex.jis0208
            if lead == 0x8F, position < bytes.endIndex, isHigh(bytes[position]) {
                index = WebEncodingIndex.jis0212
                lead = bytes[position]
                position += 1
            }
            guard position < bytes.endIndex else {
                text.append(wrong)
                break
            }
            let trail = bytes[position]
            var found: Unicode.Scalar?
            if lead == 0x8E, (0xA1...0xDF).contains(trail) {
                found = halfWidthKatakana(trail - 0xA1)
            } else if isHigh(lead), isHigh(trail) {
                found = codePoint((Int(lead) - 0xA1) * 94 + Int(trail) - 0xA1, in: index)
            }
            text.append(found ?? wrong)
            if found != nil || trail >= 0x80 { position += 1 }
        }
        return String(text)
    }

    /// The character sets that an escape sequence of ISO-2022-JP starts.
    private enum JapaneseSet { case ascii, roman, katakana, jis0208 }

    static func iso2022JP(_ bytes: ArraySlice<UInt8>) -> String {
        var text = Scalars()
        text.reserveCapacity(bytes.count)
        var set = JapaneseSet.ascii
        // Two escape sequences with no text between them are an error, because they can hide markup.
        var isAfterEscape = false
        var position = bytes.startIndex
        while position < bytes.endIndex {
            let byte = bytes[position]
            position += 1
            if byte == 0x1B {
                if let next = escaped(bytes[position...].prefix(2)) {
                    set = next
                    position += 2
                    if isAfterEscape { text.append(wrong) }
                    isAfterEscape = true
                } else {
                    text.append(wrong)
                    isAfterEscape = false
                }
                continue
            }
            isAfterEscape = false
            switch (set, byte) {
            case (.ascii, 0x0E), (.ascii, 0x0F), (.roman, 0x0E), (.roman, 0x0F):
                text.append(wrong)
            case (.roman, 0x5C):
                text.append("¥")
            case (.roman, 0x7E):
                text.append("\u{203E}")
            case (.ascii, 0x00...0x7F), (.roman, 0x00...0x7F):
                text.append(Unicode.Scalar(byte))
            case (.katakana, 0x21...0x5F):
                text.append(halfWidthKatakana(byte - 0x21))
            case (.jis0208, 0x21...0x7E):
                // An escape sequence in the middle of a character starts as usual after the error.
                guard position < bytes.endIndex, bytes[position] != 0x1B else {
                    text.append(wrong)
                    continue
                }
                let trail = bytes[position]
                position += 1
                let pointer = (Int(byte) - 0x21) * 94 + Int(trail) - 0x21
                let isTrail = (0x21...0x7E).contains(trail)
                text.append((isTrail ? codePoint(pointer, in: WebEncodingIndex.jis0208) : nil) ?? wrong)
            default:
                text.append(wrong)
            }
        }
        return String(text)
    }

    /// The character set that the two bytes after an escape byte start, if they are a correct sequence.
    private static func escaped(_ bytes: ArraySlice<UInt8>) -> JapaneseSet? {
        switch Array(bytes) {
        case [0x28, 0x42]: .ascii
        case [0x28, 0x4A]: .roman
        case [0x28, 0x49]: .katakana
        case [0x24, 0x40], [0x24, 0x42]: .jis0208
        default: nil
        }
    }

    // MARK: - Parts

    /// The text of an encoding where a byte is ASCII, or `single` knows it, or it is the first of two.
    /// `pair` adds the text of two bytes, or returns `false` when they are not a character.
    private static func pairs(
        _ bytes: ArraySlice<UInt8>, leads: (UInt8) -> Bool, single: (UInt8) -> Unicode.Scalar? = { _ in nil },
        pair: (_ lead: UInt8, _ trail: UInt8, _ text: inout Scalars) -> Bool
    ) -> String {
        var text = Scalars()
        text.reserveCapacity(bytes.count)
        var position = bytes.startIndex
        while position < bytes.endIndex {
            let byte = bytes[position]
            position += 1
            if byte < 0x80 {
                text.append(Unicode.Scalar(byte))
            } else if let scalar = single(byte) {
                text.append(scalar)
            } else if leads(byte), position < bytes.endIndex {
                let trail = bytes[position]
                if pair(byte, trail, &text) {
                    position += 1
                } else {
                    text.append(wrong)
                    if trail >= 0x80 { position += 1 }
                }
            } else {
                text.append(wrong)
            }
        }
        return String(text)
    }

    private static func append(_ scalar: Unicode.Scalar?, to text: inout Scalars) -> Bool {
        guard let scalar else { return false }
        text.append(scalar)
        return true
    }

    private static func codePoint(_ pointer: Int, in index: [UInt32]) -> Unicode.Scalar? {
        guard index.indices.contains(pointer), index[pointer] != 0 else { return nil }
        return Unicode.Scalar(index[pointer])
    }

    /// The character at `offset` in the half-width katakana, from `｡` to `ﾟ`.
    private static func halfWidthKatakana(_ offset: UInt8) -> Unicode.Scalar {
        Unicode.Scalar(0xFF61 + UInt32(offset)) ?? wrong
    }
}
