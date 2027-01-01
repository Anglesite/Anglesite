/// A percent-encode set of the URL Standard: which characters a part of an address can't hold as
/// they are (<https://url.spec.whatwg.org/#percent-encoded-bytes>). Every set also holds the
/// control characters and everything outside ASCII.
struct PercentEncoding: Sendable {
    /// One bit for each of the characters from U+0000 to U+007F.
    private let low: UInt64, high: UInt64

    private init(_ characters: String, and smaller: PercentEncoding? = nil) {
        var low = smaller?.low ?? 0xFFFF_FFFF, high = smaller?.high ?? 1 << 63
        for byte in characters.utf8 {
            if byte < 64 { low |= 1 << UInt64(byte) } else { high |= 1 << UInt64(byte - 64) }
        }
        self.low = low
        self.high = high
    }

    static let c0Control = PercentEncoding("")
    static let fragment = PercentEncoding(" \"<>`")
    static let query = PercentEncoding(" \"#<>")
    static let specialQuery = PercentEncoding("'", and: query)
    static let path = PercentEncoding("?^`{}", and: query)
    static let userInfo = PercentEncoding("/:;=@[\\]|", and: path)

    private func contains(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0..<64: low >> UInt64(scalar.value) & 1 == 1
        case 64..<128: high >> UInt64(scalar.value - 64) & 1 == 1
        default: true
        }
    }

    /// `text` as it stands in an address: each character as it is, or as the escapes of its UTF-8 bytes.
    func encode(_ text: some Sequence<Unicode.Scalar>) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.underestimatedCount)
        for scalar in text {
            if contains(scalar) {
                for byte in UTF8.encode(scalar) ?? .init() { bytes.append(contentsOf: Self.escape(byte).utf8) }
            } else {
                bytes.append(UInt8(scalar.value))
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func escape(_ byte: UInt8) -> String {
        let digits = String(byte, radix: 16, uppercase: true)
        return digits.count == 1 ? "%0" + digits : "%" + digits
    }

    /// The bytes that `text` stands for. A `%` that no two hexadecimal digits follow stays.
    static func decode(_ text: some Sequence<Unicode.Scalar>) -> [UInt8] {
        let bytes = text.flatMap { Array(String($0).utf8) }
        var result: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
               let high = Character(Unicode.Scalar(bytes[index + 1])).hexDigitValue,
               let low = Character(Unicode.Scalar(bytes[index + 2])).hexDigitValue {
                result.append(UInt8(high * 16 + low))
                index += 3
            } else {
                result.append(bytes[index])
                index += 1
            }
        }
        return result
    }
}

extension Unicode.Scalar {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
    var isASCIIHexDigit: Bool { isASCIIDigit || ("a"..."f").contains(self) || ("A"..."F").contains(self) }
    var asciiLowercased: Unicode.Scalar { ("A"..."Z").contains(self) ? Unicode.Scalar(UInt8(value) + 32) : self }
}
