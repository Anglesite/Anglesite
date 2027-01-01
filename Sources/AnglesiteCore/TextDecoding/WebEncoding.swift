import Foundation

/// A character encoding of the [Encoding standard](https://encoding.spec.whatwg.org), which every
/// browser follows.
///
/// The app decodes with this type and not with Foundation, because Foundation reads some labels in
/// another way than browsers do: a page that says `iso-8859-1` is `windows-1252` in the standard, and
/// only then are its curly quotes correct. Foundation also knows fewer encodings on Linux than on a Mac.
///
/// The app only reads these encodings. It writes UTF-8.
enum WebEncoding: String, CaseIterable, Sendable {
    case utf8 = "UTF-8"
    case ibm866 = "IBM866"
    case iso8859x2 = "ISO-8859-2"
    case iso8859x3 = "ISO-8859-3"
    case iso8859x4 = "ISO-8859-4"
    case iso8859x5 = "ISO-8859-5"
    case iso8859x6 = "ISO-8859-6"
    case iso8859x7 = "ISO-8859-7"
    case iso8859x8 = "ISO-8859-8"
    case iso8859x8i = "ISO-8859-8-I"
    case iso8859x10 = "ISO-8859-10"
    case iso8859x13 = "ISO-8859-13"
    case iso8859x14 = "ISO-8859-14"
    case iso8859x15 = "ISO-8859-15"
    case iso8859x16 = "ISO-8859-16"
    case koi8r = "KOI8-R"
    case koi8u = "KOI8-U"
    case macintosh = "macintosh"
    case windows874 = "windows-874"
    case windows1250 = "windows-1250"
    case windows1251 = "windows-1251"
    case windows1252 = "windows-1252"
    case windows1253 = "windows-1253"
    case windows1254 = "windows-1254"
    case windows1255 = "windows-1255"
    case windows1256 = "windows-1256"
    case windows1257 = "windows-1257"
    case windows1258 = "windows-1258"
    case xMacCyrillic = "x-mac-cyrillic"
    case gbk = "GBK"
    case gb18030 = "gb18030"
    case big5 = "Big5"
    case eucJP = "EUC-JP"
    case iso2022JP = "ISO-2022-JP"
    case shiftJIS = "Shift_JIS"
    case eucKR = "EUC-KR"
    /// For a few old encodings that attackers can use to hide markup. Text in one of them reads as a
    /// single replacement character.
    case replacement = "replacement"
    case utf16BE = "UTF-16BE"
    case utf16LE = "UTF-16LE"
    case xUserDefined = "x-user-defined"

    /// The encoding that a page, a feed or an HTTP header means by `label`, or `nil` when the standard
    /// doesn't have the label.
    init?(label: String) {
        let name = label.trimmingCharacters(in: Self.asciiWhitespace).lowercased()
        guard let encoding = Self.byLabel[name] else { return nil }
        self = encoding
    }

    /// The encoding that a byte order mark at the start of `bytes` names, and the length of the mark.
    static func byteOrderMark(in bytes: some Collection<UInt8>) -> (encoding: WebEncoding, length: Int)? {
        let start = Array(bytes.prefix(3))
        if start == [0xEF, 0xBB, 0xBF] { return (.utf8, 3) }
        if start.starts(with: [0xFE, 0xFF]) { return (.utf16BE, 2) }
        if start.starts(with: [0xFF, 0xFE]) { return (.utf16LE, 2) }
        return nil
    }

    /// `data` as text. A byte order mark counts for more than this encoding and is not in the text.
    /// Each sequence of bytes that is not correct gives a replacement character, U+FFFD.
    func decode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        guard let mark = Self.byteOrderMark(in: bytes) else { return decodeWithoutMark(bytes[...]) }
        return mark.encoding.decodeWithoutMark(bytes.dropFirst(mark.length))
    }

    private func decodeWithoutMark(_ bytes: ArraySlice<UInt8>) -> String {
        switch self {
        case .utf8: String(decoding: bytes, as: UTF8.self)
        case .utf16BE: WebDecoders.utf16(bytes, bigEndian: true)
        case .utf16LE: WebDecoders.utf16(bytes, bigEndian: false)
        case .gbk, .gb18030: WebDecoders.gb18030(bytes)
        case .big5: WebDecoders.big5(bytes)
        case .eucJP: WebDecoders.eucJP(bytes)
        case .iso2022JP: WebDecoders.iso2022JP(bytes)
        case .shiftJIS: WebDecoders.shiftJIS(bytes)
        case .eucKR: WebDecoders.eucKR(bytes)
        case .replacement: bytes.isEmpty ? "" : "\u{FFFD}"
        case .xUserDefined: WebDecoders.singleByte(bytes, index: (0xF780...0xF7FF).map { $0 })
        default: WebDecoders.singleByte(bytes, index: WebEncodingIndex.singleByte[self] ?? [])
        }
    }

    private static let asciiWhitespace = CharacterSet(charactersIn: "\t\n\u{0C}\r ")

    private static let byLabel: [String: WebEncoding] = {
        var encodings: [String: WebEncoding] = [:]
        for line in WebEncodingTables.labels.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            guard let name = words.first, let encoding = WebEncoding(rawValue: name) else { continue }
            for label in words.dropFirst() { encodings[label] = encoding }
        }
        return encodings
    }()
}

/// The indexes of the standard: for each pointer, its code point, or 0 where the index has none.
enum WebEncodingIndex {
    static let big5 = unpacked(WebEncodingTables.big5)
    static let eucKR = unpacked(WebEncodingTables.eucKR)
    static let gb18030 = unpacked(WebEncodingTables.gb18030)
    static let jis0208 = unpacked(WebEncodingTables.jis0208)
    static let jis0212 = unpacked(WebEncodingTables.jis0212)

    /// The index of each single-byte encoding, for the bytes from 0x80.
    static let singleByte: [WebEncoding: [UInt32]] = {
        var indexes: [WebEncoding: [UInt32]] = [:]
        for line in WebEncodingTables.singleByte.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            guard words.count == 2, let encoding = WebEncoding(rawValue: words[0]) else { continue }
            indexes[encoding] = unpacked(words[1])
        }
        // The two differ only in the direction of the text.
        indexes[.iso8859x8i] = indexes[.iso8859x8]
        return indexes
    }()

    /// Reads what `packed` in `scripts/generate-web-encoding-tables.py` wrote: one number for each
    /// pointer, in groups of seven bits with the lowest first. 0 is a pointer without a code point.
    /// Any other number, less 1, is the difference from the code point before: an even number is twice
    /// a difference up, and an odd number is twice a difference down, less 1.
    private static func unpacked(_ text: String) -> [UInt32] {
        let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? Data()
        var index: [UInt32] = []
        var number = 0, shift = 0, previous = 0
        for byte in data {
            number |= Int(byte & 0x7F) << shift
            shift += 7
            guard byte < 0x80 else { continue }
            if number == 0 {
                index.append(0)
            } else {
                let value = number - 1
                previous += value.isMultiple(of: 2) ? value / 2 : -(value + 1) / 2
                index.append(UInt32(previous))
            }
            (number, shift) = (0, 0)
        }
        return index
    }
}
