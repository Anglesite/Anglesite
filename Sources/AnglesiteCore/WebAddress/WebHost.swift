import Foundation

/// The host parser of the URL Standard (<https://url.spec.whatwg.org/#host-parsing>).
enum WebHost {
    /// The host that a browser makes of `text`, as text, or `nil` when it refuses it.
    /// - Parameter isOpaque: Whether the address's scheme is one that browsers don't know, so that
    ///   its host is plain text and not a domain.
    static func parse(_ text: some Collection<Unicode.Scalar>, isOpaque: Bool) -> String? {
        if text.first == "[" {
            guard text.count > 2, text[text.index(text.endIndex, offsetBy: -1)] == "]" else { return nil }
            return IPv6.parse(Array(text.dropFirst().dropLast())).map { "[" + IPv6.text($0) + "]" }
        }
        if isOpaque {
            guard !text.contains(where: isForbidden) else { return nil }
            return PercentEncoding.c0Control.encode(text)
        }
        // Most hosts are a plain name already.
        if !text.isEmpty, text.allSatisfy({ $0.isASCIILetter || $0.isASCIIDigit || $0 == "-" || $0 == "." }) {
            let name = String(String.UnicodeScalarView(text.map(\.asciiLowercased)))
            if !endsInNumber(name) { return name }
        }
        // A host can be percent-encoded, and bytes that aren't UTF-8 become U+FFFD, which no domain holds.
        let domain = String(decoding: PercentEncoding.decode(text), as: UTF8.self)
        guard let ascii = asciiDomain(domain) else { return nil }
        return endsInNumber(ascii) ? IPv4.parse(ascii).map(IPv4.text) : ascii
    }

    /// The standard's "domain to ASCII": `domain` in lower case, with each label that isn't ASCII in
    /// its `xn--` form, or `nil` when it isn't a domain.
    private static func asciiDomain(_ domain: String) -> String? {
        guard !domain.isEmpty, !domain.unicodeScalars.contains(where: isForbiddenInDomain) else { return nil }
        if domain.utf8.allSatisfy({ $0 < 0x80 }) {
            return String(String.UnicodeScalarView(domain.unicodeScalars.map(\.asciiLowercased)))
        }
        // Foundation converts a domain with ICU, and with the options that the standard asks for.
        var components = URLComponents()
        components.scheme = "https"
        components.host = domain
        // Foundation falls back to percent-encoding when it can't convert, and no domain holds a `%`.
        guard let ascii = components.encodedHost, !ascii.isEmpty, ascii.utf8.allSatisfy({ $0 < 0x80 }),
              !ascii.unicodeScalars.contains(where: isForbiddenInDomain) else { return nil }
        return ascii
    }

    private static let forbidden = Set("\0\t\n\r #/:<>?@[\\]^|".unicodeScalars)

    private static func isForbidden(_ scalar: Unicode.Scalar) -> Bool { forbidden.contains(scalar) }

    private static func isForbiddenInDomain(_ scalar: Unicode.Scalar) -> Bool {
        forbidden.contains(scalar) || scalar.value <= 0x1F || scalar == "%" || scalar.value == 0x7F
    }

    /// Whether a browser reads the host as an IPv4 address and never as a domain.
    private static func endsInNumber(_ host: String) -> Bool {
        var parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.last?.isEmpty == true {
            guard parts.count > 1 else { return false }
            parts.removeLast()
        }
        guard let last = parts.last else { return false }
        if !last.isEmpty, last.unicodeScalars.allSatisfy(\.isASCIIDigit) { return true }
        return IPv4.number(last) != nil
    }
}

/// An IPv4 address as browsers read it, short forms and octal and hexadecimal numbers included.
private enum IPv4 {
    static func parse(_ host: String) -> UInt32? {
        var parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count > 1, parts.last?.isEmpty == true { parts.removeLast() }
        guard parts.count <= 4 else { return nil }
        let numbers = parts.compactMap(number)
        guard numbers.count == parts.count, let last = numbers.last,
              numbers.dropLast().allSatisfy({ $0 <= 255 }) else { return nil }
        // The last number fills all the bytes that the others left.
        guard last < (UInt64(1) << (8 * UInt64(5 - numbers.count))) else { return nil }
        return numbers.dropLast().enumerated().reduce(UInt32(last)) { $0 + UInt32($1.element) << UInt32(8 * (3 - $1.offset)) }
    }

    /// A number in base 8, 10 or 16. One that is too large for any address is `UInt64.max`, because
    /// it is still a number, and so the host is a bad IPv4 address and not a domain.
    static func number(_ part: Substring) -> UInt64? {
        guard !part.isEmpty else { return nil }
        var digits = part
        var radix = 10
        if digits.hasPrefix("0x") || digits.hasPrefix("0X") {
            digits = digits.dropFirst(2)
            radix = 16
        } else if digits.count > 1, digits.hasPrefix("0") {
            digits = digits.dropFirst()
            radix = 8
        }
        guard !digits.isEmpty else { return 0 }
        guard digits.unicodeScalars.allSatisfy(\.isASCIIHexDigit),
              digits.allSatisfy({ ($0.hexDigitValue ?? 16) < radix }) else { return nil }
        return UInt64(digits, radix: radix) ?? .max
    }

    static func text(_ address: UInt32) -> String {
        stride(from: 24, through: 0, by: -8).map { String(address >> UInt32($0) & 255) }.joined(separator: ".")
    }
}

private enum IPv6 {
    /// The eight pieces of the address between the brackets.
    static func parse(_ input: [Unicode.Scalar]) -> [UInt16]? {
        var pieces: [UInt16] = []
        var compress: Int?
        var index = 0
        func character(_ index: Int) -> Unicode.Scalar? { index < input.count ? input[index] : nil }

        if character(0) == ":" {
            guard character(1) == ":" else { return nil }
            index = 2
            compress = 0
        }
        while let c = character(index) {
            guard pieces.count < 8 else { return nil }
            if c == ":" {
                guard compress == nil else { return nil }
                index += 1
                compress = pieces.count
                continue
            }
            let start = index
            while let digit = character(index), digit.isASCIIHexDigit, index - start < 4 { index += 1 }
            if character(index) == "." {
                guard index > start, pieces.count <= 6, let last = embeddedIPv4(input[start...]) else { return nil }
                pieces += last
                index = input.count
                break
            }
            guard let value = UInt16(index == start ? "0" : String(String.UnicodeScalarView(input[start..<index])), radix: 16)
            else { return nil }
            if character(index) == ":" {
                index += 1
                guard character(index) != nil else { return nil }
            } else if character(index) != nil {
                return nil
            }
            pieces.append(value)
        }
        if let compress {
            guard pieces.count < 8 else { return nil }
            pieces.insert(contentsOf: repeatElement(0, count: 8 - pieces.count), at: compress)
        }
        return pieces.count == 8 ? pieces : nil
    }

    /// The last two pieces, written as an IPv4 address with exactly four decimal numbers.
    private static func embeddedIPv4(_ input: ArraySlice<Unicode.Scalar>) -> [UInt16]? {
        let parts = input.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part -> UInt16? in
            guard part.allSatisfy(\.isASCIIDigit), part.count == 1 || part.first != "0" else { return nil }
            return UInt8(String(String.UnicodeScalarView(part))).map(UInt16.init)
        }
        guard parts.count == 4, numbers.count == 4 else { return nil }
        return [numbers[0] << 8 | numbers[1], numbers[2] << 8 | numbers[3]]
    }

    /// The shortest text: the first longest run of two or more zero pieces becomes `::`.
    static func text(_ pieces: [UInt16]) -> String {
        var longest = 0..<0
        var index = 0
        while index < pieces.count {
            let end = pieces[index...].firstIndex { $0 != 0 } ?? pieces.count
            if end - index > max(longest.count, 1) { longest = index..<end }
            index = max(end, index + 1)
        }
        func join(_ pieces: ArraySlice<UInt16>) -> String { pieces.map { String($0, radix: 16) }.joined(separator: ":") }
        return longest.isEmpty ? join(pieces[...]) : join(pieces[..<longest.lowerBound]) + "::" + join(pieces[longest.upperBound...])
    }
}
