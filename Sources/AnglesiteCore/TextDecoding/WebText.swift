import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Turns the bytes of a page or an XML file from another site into text, as a browser does.
///
/// A page can name its encoding in four places. The first one that is there counts: the byte order
/// mark, the `Content-Type` header, the page itself, and last a default. The steps are those of the
/// [HTML standard](https://html.spec.whatwg.org/multipage/parsing.html#determining-the-character-encoding).
///
/// Use it for everything that another site wrote. JSON is always UTF-8, and the files of the owner's
/// own site are too.
enum WebText {
    // MARK: - HTML

    /// The text of the page in `response`.
    static func html(_ data: Data, response: HTTPURLResponse) -> String {
        html(data, contentType: response.value(forHTTPHeaderField: "Content-Type"))
    }

    /// The text of a page.
    ///
    /// - Parameters:
    ///   - data: The bytes of the page, or its start.
    ///   - contentType: The page's `Content-Type` header, if it has one.
    static func html(_ data: Data, contentType: String?) -> String {
        htmlEncoding(data, contentType: contentType).decode(data)
    }

    static func htmlEncoding(_ data: Data, contentType: String?) -> WebEncoding {
        if let mark = WebEncoding.byteOrderMark(in: data) { return mark.encoding }
        if let encoding = encoding(inContentType: contentType) { return encoding }
        var scan = HTMLEncodingScan(data)
        if let encoding = scan.encoding() ?? xmlDeclaration(in: data)?.encoding { return encoding }
        // The standard leaves the default to the browser. Text that is correct UTF-8 is nearly never
        // anything else, and windows-1252 is the standard's default for most languages.
        return isUTF8(data) ? .utf8 : .windows1252
    }

    /// Whether `data` is UTF-8. Its last character may be cut, because a caller can have only the
    /// start of a page.
    private static func isUTF8(_ data: Data) -> Bool {
        if String(data: data, encoding: .utf8) != nil { return true }
        // At least one full character that isn't ASCII has to say so: one last "é" in windows-1252
        // also looks like a cut character.
        guard let lead = data.suffix(3).lastIndex(where: { $0 >= 0xC2 }), data[lead] <= 0xF4,
              data[lead...].dropFirst().allSatisfy({ (0x80...0xBF).contains($0) })
        else { return false }
        let start = data[..<lead]
        return start.contains { $0 >= 0x80 } && String(data: start, encoding: .utf8) != nil
    }

    // MARK: - XML

    /// `data` for an `XMLParser`, which knows only some of the encodings and doesn't read their labels
    /// as browsers do.
    ///
    /// A file in an old encoding becomes UTF-8, and a wrong byte in it a replacement character: one
    /// wrong byte in years of posts must not stop an import. The parser gets any other file as it is,
    /// and refuses it if it is damaged:
    /// - UTF-8 files.
    /// - Files with a label that the standard doesn't have, such as `cp437`. The parser may know it. If
    ///   the bytes are correct UTF-8, only the label is wrong, and the file is read as UTF-8.
    static func forXMLParser(_ data: Data) -> Data {
        let mark = WebEncoding.byteOrderMark(in: data)
        let declaration = xmlDeclaration(in: data.dropFirst(mark?.length ?? 0))
        let encoding = mark?.encoding ?? declaration?.encoding ?? .utf8
        if encoding == .utf8 {
            let isNamedCorrectly = declaration?.label.flatMap(WebEncoding.init(label:)) == .utf8
            if declaration == nil || isNamedCorrectly || String(data: data, encoding: .utf8) == nil { return data }
        }
        return forXMLParser(encoding.decode(data))
    }

    /// `text` for an `XMLParser`. The text is no longer in the encoding that its XML declaration names,
    /// so the declaration goes: without one, XML is UTF-8.
    static func forXMLParser(_ text: String) -> Data {
        guard text.hasPrefix("<?xml"), let end = text.range(of: "?>") else { return Data(text.utf8) }
        return Data(text[end.upperBound...].utf8)
    }

    // MARK: - Where an encoding is named

    /// The encoding in the `charset` of a `Content-Type` header.
    private static func encoding(inContentType header: String?) -> WebEncoding? {
        for parameter in (header ?? "").split(separator: ";").dropFirst() {
            let parts = parameter.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "charset" else { continue }
            // Two headers arrive as one, with a comma between them.
            let value = parts[1].prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)
            return WebEncoding(label: value.trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        }
        return nil
    }

    /// What the XML declaration at the start of `data` says. An old page can have one too.
    ///
    /// `encoding` is never UTF-16 when the declaration is in ASCII, because then it can't be true.
    private static func xmlDeclaration(in data: Data) -> (label: String?, encoding: WebEncoding?)? {
        let start = [UInt8](data.prefix(6))
        if start == [0x3C, 0, 0x3F, 0, 0x78, 0] { return (nil, .utf16LE) }
        if start == [0, 0x3C, 0, 0x3F, 0, 0x78] { return (nil, .utf16BE) }
        guard data.starts(with: Array("<?xml".utf8)), let end = data.firstIndex(of: UInt8(ascii: ">")) else { return nil }
        let declaration = String(decoding: data[..<end], as: UTF8.self)
        guard let match = declaration.firstMatch(of: #/encoding\s*=\s*(?:"([^"]*)"|'([^']*)')/#),
              let label = match.output.1 ?? match.output.2
        else { return nil }
        let encoding = WebEncoding(label: String(label))
        return (String(label), encoding == .utf16BE || encoding == .utf16LE ? .utf8 : encoding)
    }
}

/// Looks for the `<meta>` element that names the encoding of a page: the
/// [prescan](https://html.spec.whatwg.org/multipage/parsing.html#prescan-a-byte-stream-to-determine-its-encoding)
/// of the HTML standard.
///
/// A browser does this for the first 1024 bytes only, but it starts again when its parser finds the
/// element later. So this scan goes on to the end of the page's head.
///
/// It also skips the text of a script, a title and similar elements. A tag in there is no element, and
/// the scan goes much further than a browser's.
struct HTMLEncodingScan {
    private static let textElements: [(start: StaticString, end: StaticString)] = [
        ("<script", "</script"), ("<style", "</style"), ("<title", "</title"),
        ("<textarea", "</textarea"), ("<noscript", "</noscript"), ("<noframes", "</noframes"),
        ("<noembed", "</noembed"), ("<iframe", "</iframe"), ("<xmp", "</xmp"),
    ]
    private let bytes: [UInt8]
    private var position = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    /// The encoding that the page names, or `nil` when it names none that the standard has.
    mutating func encoding() -> WebEncoding? {
        while position < bytes.count {
            if starts(with: "<!--") {
                // The two hyphens of the start can also be the ones of the end, as in `<!-->`.
                position += 2
                while position < bytes.count, !starts(with: "-->") { position += 1 }
                position += 3
            } else if position >= 1024, starts(with: "<body") || starts(with: "</head") {
                return nil
            } else if starts(with: "<meta"), let next = byte(at: position + 5), Self.isSpaceOrSlash(next) {
                position += 5
                if let encoding = metaEncoding() { return encoding }
                position += 1
            } else if isTagStart {
                let textElement = Self.textElements.first { element in
                    guard starts(with: element.start),
                          let next = byte(at: position + element.start.utf8CodeUnitCount)
                    else { return false }
                    return Self.isSpaceOrSlash(next) || next == UInt8(ascii: ">")
                }
                while let next = byte(at: position), !Self.isSpace(next), next != UInt8(ascii: ">") { position += 1 }
                while attribute() != nil {}
                position += 1
                if let textElement {
                    while position < bytes.count, !starts(with: textElement.end) { position += 1 }
                }
            } else if starts(with: "<!") || starts(with: "</") || starts(with: "<?") {
                while let next = byte(at: position), next != UInt8(ascii: ">") { position += 1 }
                position += 1
            } else {
                position += 1
            }
        }
        return nil
    }

    private mutating func metaEncoding() -> WebEncoding? {
        var names: Set<String> = []
        var isContentType = false
        var needsContentType: Bool?
        var encoding: WebEncoding?
        while let (name, value) = attribute() {
            guard names.insert(name).inserted else { continue }
            switch name {
            case "http-equiv":
                if value == "content-type" { isContentType = true }
            case "content":
                if !names.contains("charset"), let named = Self.encoding(inContent: value) {
                    encoding = named
                    needsContentType = true
                }
            case "charset":
                encoding = WebEncoding(label: value)
                needsContentType = false
            default: break
            }
        }
        guard let needsContentType, isContentType || !needsContentType else { return nil }
        // The scan could read the element as ASCII, so the page isn't UTF-16.
        switch encoding {
        case .utf16BE, .utf16LE: return .utf8
        case .xUserDefined: return .windows1252
        default: return encoding
        }
    }

    /// The encoding in the `content` of `<meta http-equiv="Content-Type">`. `value` is in lowercase.
    static func encoding(inContent value: String) -> WebEncoding? {
        let space = #/[\t\n\f\r ]*/#
        var rest = value[...]
        while let found = rest.range(of: "charset") {
            rest = rest[found.upperBound...].trimmingPrefix(space)
            guard rest.first == "=" else { continue }
            rest = rest.dropFirst().trimmingPrefix(space)
            guard let first = rest.first else { return nil }
            if first == "\"" || first == "'" {
                let quoted = rest.dropFirst()
                return quoted.firstIndex(of: first).flatMap { WebEncoding(label: String(quoted[..<$0])) }
            }
            return WebEncoding(label: String(rest.prefix { !"\t\n\u{0C}\r ;".contains($0) }))
        }
        return nil
    }

    /// The next attribute of the tag at ``position``, in lowercase, or `nil` at the end of the tag or
    /// of the page.
    private mutating func attribute() -> (name: String, value: String)? {
        while let next = byte(at: position), Self.isSpaceOrSlash(next) { position += 1 }
        guard let first = byte(at: position), first != UInt8(ascii: ">") else { return nil }
        var name: [UInt8] = []
        while let next = byte(at: position), !Self.isSpaceOrSlash(next), next != UInt8(ascii: ">"),
              next != UInt8(ascii: "=") || name.isEmpty {
            name.append(Self.lowercased(next))
            position += 1
        }
        skipSpace()
        guard byte(at: position) == UInt8(ascii: "=") else { return (Self.text(name), "") }
        position += 1
        skipSpace()
        var value: [UInt8] = []
        if let quote = byte(at: position), quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
            position += 1
            while let next = byte(at: position), next != quote {
                value.append(Self.lowercased(next))
                position += 1
            }
            // The page ended inside the value, so this isn't an attribute.
            guard position < bytes.count else { return nil }
            position += 1
        } else {
            while let next = byte(at: position), !Self.isSpace(next), next != UInt8(ascii: ">") {
                value.append(Self.lowercased(next))
                position += 1
            }
        }
        return (Self.text(name), Self.text(value))
    }

    // MARK: - Bytes

    private func byte(at index: Int) -> UInt8? { index < bytes.count ? bytes[index] : nil }

    /// Whether `lowercase` is at ``position``, in any case.
    private func starts(with lowercase: StaticString) -> Bool {
        guard position + lowercase.utf8CodeUnitCount <= bytes.count else { return false }
        return (0..<lowercase.utf8CodeUnitCount).allSatisfy {
            Self.lowercased(bytes[position + $0]) == lowercase.utf8Start[$0]
        }
    }

    /// Whether a start or end tag is at ``position``.
    private var isTagStart: Bool {
        guard bytes[position] == UInt8(ascii: "<"), var letter = byte(at: position + 1) else { return false }
        if letter == UInt8(ascii: "/") { letter = byte(at: position + 2) ?? 0 }
        return (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(Self.lowercased(letter))
    }

    private mutating func skipSpace() {
        while let next = byte(at: position), Self.isSpace(next) { position += 1 }
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }

    private static func isSpaceOrSlash(_ byte: UInt8) -> Bool { isSpace(byte) || byte == UInt8(ascii: "/") }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 0x20 : byte
    }

    private static func text(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }
}
