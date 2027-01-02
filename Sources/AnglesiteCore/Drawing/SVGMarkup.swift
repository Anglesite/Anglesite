import Foundation

/// Why a text isn't a drawing that Anglesite can read.
public enum SVGReadError: Error, Equatable, Sendable {
    /// There is no `<svg>` element, or the text isn't UTF-8 or UTF-16.
    case notSVG
    /// The file breaks a rule of XML, so a browser doesn't show it as a picture either.
    case damaged
    /// The file is larger than ``SVGDocument/maximumBytes``, or its parts are in each other too deeply.
    case tooLarge
}

/// One thing in an SVG file.
public enum SVGNode: Sendable, Equatable {
    case element(SVGElement)
    /// Text as the file has it, with its entities, or a CDATA section.
    case text(String)
    /// A comment, with its marks.
    case comment(String)
    /// The XML declaration, another instruction or a DOCTYPE, with its marks.
    case instruction(String)
}

/// An element of an SVG file.
///
/// Each piece keeps the text that it was read from, so writing an element that nobody changed gives the
/// same text again: a site's files are in Git, and an edit changes only what the owner edited.
public struct SVGElement: Sendable, Equatable {
    /// One attribute: its value, and its text in the file with the space before it.
    public struct Attribute: Sendable, Equatable {
        public let name: String
        public let value: String
        let source: String
    }

    /// Identifies a part of an open drawing. Zero until ``SVGDrawing`` gives it a number.
    var id = 0
    /// The name, with its prefix if it has one.
    public let name: String
    public private(set) var attributes: [Attribute]
    public var children: [SVGNode]
    /// What ends the start tag: `>` or `/>`, with the space before it.
    private var tagEnd: String
    /// The end tag, and empty after `/>`.
    private var endTag: String

    /// Makes a new element.
    ///
    /// - Parameters:
    ///   - name: The name.
    ///   - attributes: The attributes, in the order that the file gets them.
    ///   - children: What is in the element.
    public init(_ name: String, _ attributes: KeyValuePairs<String, String> = [:], children: [SVGNode] = []) {
        self.init(name: name, attributes: attributes.map { Self.attribute($0.key, $0.value) }, tagEnd: children.isEmpty ? "/>" : ">")
        self.children = children
        if !children.isEmpty { endTag = "</\(name)>" }
    }

    fileprivate init(name: String, attributes: [Attribute], tagEnd: String) {
        (self.name, self.attributes, self.tagEnd, children, endTag) = (name, attributes, tagEnd, [], "")
    }

    fileprivate var isOpen: Bool { !tagEnd.hasSuffix("/>") }
    fileprivate mutating func close(with tag: String) { endTag = tag }

    /// The words of its `class`.
    var classes: [String] {
        get { (self["class"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init) }
        set { self["class"] = newValue.isEmpty ? nil : newValue.joined(separator: " ") }
    }

    /// The value of an attribute, without entities. A new value goes where the old one was; `nil` removes
    /// the attribute with the space before it.
    public subscript(name: String) -> String? {
        get { attributes.first { $0.name == name }?.value }
        set {
            let index = attributes.firstIndex { $0.name == name }
            switch (index, newValue) {
            case (let index?, let value?): if attributes[index].value != value { attributes[index] = Self.attribute(name, value, as: attributes[index].source) }
            case (let index?, nil): attributes.remove(at: index)
            case (nil, let value?): attributes.append(Self.attribute(name, value))
            case (nil, nil): break
            }
        }
    }

    private static func attribute(_ name: String, _ value: String, as source: String = " ") -> Attribute {
        Attribute(name: name, value: value, source: "\(source.prefix { $0.isWhitespace })\(name)=\"\(SVGText.escaped(value, isAttribute: true))\"")
    }

    /// The same element with another name.
    func renamed(_ name: String) -> SVGElement {
        var element = SVGElement(name: name, attributes: attributes, tagEnd: tagEnd)
        element.children = children
        if isOpen { element.endTag = "</\(name)>" }
        element.id = id
        return element
    }

    /// The text in the element and in its children, without entities.
    public var text: String {
        children.map { node in
            switch node {
            case .text(let source): SVGText.plain(source) ?? ""
            case .element(let element): element.text
            case .comment, .instruction: ""
            }
        }.joined()
    }

    /// The elements directly in this one.
    public var elements: [SVGElement] {
        children.compactMap { if case .element(let element) = $0 { element } else { nil } }
    }

    fileprivate func write(to output: inout String) {
        output += "<\(name)"
        for attribute in attributes { output += attribute.source }
        // A tag that closed itself and now has children.
        let hasNewChildren = !isOpen && !children.isEmpty
        output += hasNewChildren ? ">" : tagEnd
        for child in children { child.write(to: &output) }
        output += hasNewChildren ? "</\(name)>" : endTag
    }
}

extension SVGNode {
    fileprivate func write(to output: inout String) {
        switch self {
        case .element(let element): element.write(to: &output)
        case .text(let source), .comment(let source), .instruction(let source): output += source
        }
    }

    /// Whether this is only space between elements.
    var isSpace: Bool {
        if case .text(let source) = self { source.utf8.allSatisfy { [0x20, 0x09, 0x0A, 0x0D].contains($0) } } else { false }
    }
}

/// An SVG file: its `<svg>` element, and what is before and after it.
public struct SVGDocument: Sendable, Equatable {
    /// The largest file that is read. A drawing is some kilobytes, and a page has to load it.
    public static let maximumBytes = 5 * 1024 * 1024
    /// How deeply elements can be in each other.
    static let maximumDepth = 200

    public var before: [SVGNode]
    public var root: SVGElement
    public var after: [SVGNode]

    /// The file's text.
    public var source: String {
        var output = ""
        for node in before + [.element(root)] + after { node.write(to: &output) }
        return output
    }

    /// Reads a file's bytes.
    ///
    /// - Parameter data: UTF-8, or UTF-16 with a byte order mark.
    /// - Throws: ``SVGReadError``.
    public init(data: Data) throws(SVGReadError) {
        guard data.count <= Self.maximumBytes else { throw .tooLarge }
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard let text = String(data: data, encoding: isUTF16 ? .utf16 : .utf8) else { throw .notSVG }
        try self.init(source: text)
    }

    /// Reads a file's text.
    ///
    /// This is stricter than an HTML parser and as strict as XML: a browser shows an SVG picture only when
    /// its XML has no mistakes. Nothing outside the text is ever read. Short names that the file declares
    /// for a piece of text, as old drawing programs do, are replaced with that text.
    /// - Parameter source: The text.
    /// - Throws: ``SVGReadError``.
    public init(source: String) throws(SVGReadError) {
        guard source.utf8.count <= Self.maximumBytes else { throw .tooLarge }
        guard source.contains("<svg") else { throw .notSVG }
        var text = source
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var reader = SVGReader(try SVGText.replacingDeclaredNames(in: text))
        self = try reader.document()
    }

    init(root: SVGElement) { self.init(before: [], root: root, after: [.text("\n")]) }

    fileprivate init(before: [SVGNode], root: SVGElement, after: [SVGNode]) {
        (self.before, self.root, self.after) = (before, root, after)
    }
}

// MARK: - Text

enum SVGText {
    static func escaped(_ text: String, isAttribute: Bool = false) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"" where isAttribute: escaped += "&quot;"
            case "\n" where isAttribute: escaped += "&#10;"
            case "\n", "\t": escaped.unicodeScalars.append(scalar)
            // XML has no way to write the other control characters.
            case _ where scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF: break
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    /// The text that the source stands for, or `nil` when it has an entity that isn't XML's own.
    static func plain(_ source: String) -> String? {
        if source.hasPrefix("<![CDATA[") { return String(source.dropFirst("<![CDATA[".count).dropLast("]]>".count)) }
        guard source.utf8.contains(UInt8(ascii: "&")) else { return source }
        // By code points, as a browser reads it: for a `Character`, an accent after the `&` is a part of it.
        var plain = String.UnicodeScalarView()
        var rest = source.unicodeScalars[...]
        while let start = rest.firstIndex(of: "&") {
            plain += rest[..<start]
            guard let end = rest[start...].firstIndex(of: ";"),
                  let character = character(Substring(rest[rest.index(after: start)..<end])) else { return nil }
            plain.append(character)
            rest = rest[rest.index(after: end)...]
        }
        return String(plain + rest)
    }

    private static func character(_ name: Substring) -> Unicode.Scalar? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            guard name.hasPrefix("#") else { return nil }
            let digits = name.dropFirst()
            let value = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard let value, value >= 0x20 || [0x9, 0xA, 0xD].contains(value), value != 0xFFFE, value != 0xFFFF else { return nil }
            return Unicode.Scalar(value)
        }
    }

    /// Illustrator's older files write `xmlns="&ns_svg;"` and declare `ns_svg` in the DOCTYPE. Only a plain
    /// text is replaced: a name that stands for markup, a file or another name makes the file unreadable,
    /// so a small file can't grow into a large one.
    static func replacingDeclaredNames(in source: String) throws(SVGReadError) -> String {
        guard let type = source.firstMatch(of: #/<!DOCTYPE[^>\[]*\[(?<names>[^\]]*)\]\s*>/#.matchingSemantics(.unicodeScalar)) else { return source }
        var text = source[type.range.upperBound...]
        for name in type.output.names.matches(of: #/<!ENTITY\s+(?<name>[\w.\-]+)\s+(?:"(?<double>[^"<&%]{0,300})"|'(?<single>[^'<&%]{0,300})')\s*>/#).prefix(50) {
            let value = name.output.double ?? name.output.single ?? "", reference = "&\(name.output.name);"
            guard text.utf8.count + text.ranges(of: reference).count * value.utf8.count <= SVGDocument.maximumBytes else { throw .tooLarge }
            text.replace(reference, with: value)
        }
        return String(source[..<type.range.lowerBound] + text)
    }
}

// MARK: - Reading

/// Reads XML byte by byte: all the marks of XML are ASCII, and a byte of another character is never one.
private struct SVGReader {
    private let bytes: [UInt8]
    private var position = 0

    init(_ source: String) { bytes = Array(source.utf8) }

    mutating func document() throws(SVGReadError) -> SVGDocument {
        var before: [SVGNode] = [], after: [SVGNode] = []
        var root: SVGElement?
        var open: [SVGElement] = []

        func add(_ node: SVGNode) throws(SVGReadError) {
            if !open.isEmpty { open[open.count - 1].children.append(node) }
            else if case .element(let element) = node {
                guard root == nil else { throw .damaged }
                guard element.name == "svg" else { throw .notSVG }
                root = element
            }
            else if case .text = node, !node.isSpace { throw .damaged }
            else if root == nil { before.append(node) }
            else { after.append(node) }
        }

        while position < bytes.count {
            if starts(with: "<!--") {
                let comment = try through("-->", from: 4)
                // XML has no `--` in a comment, and no `-` at its end.
                guard !Self.contains("--", in: comment.utf8.dropFirst(4).dropLast(2)) else { throw .damaged }
                try add(.comment(comment))
            } else if starts(with: "<![CDATA[") {
                guard !open.isEmpty else { throw .damaged }
                try add(.text(try through("]]>", from: 9)))
            } else if starts(with: "<?") {
                try add(.instruction(try through("?>", from: 2)))
            } else if starts(with: "<!") {
                guard open.isEmpty, root == nil, starts(with: "<!DOCTYPE") else { throw .damaged }
                let type = try through(">", from: 2)
                guard !type.contains("[") else { throw .damaged }
                try add(.instruction(type))
            } else if starts(with: "</") {
                let tag = try through(">", from: 2)
                let name = tag.dropFirst(2).dropLast()
                guard var element = open.popLast(), element.name == String(name).trimmingSuffix() else { throw .damaged }
                element.close(with: tag)
                try add(.element(element))
            } else if starts(with: "<") {
                let element = try startTag()
                if element.isOpen {
                    guard open.count < SVGDocument.maximumDepth else { throw .tooLarge }
                    open.append(element)
                } else {
                    try add(.element(element))
                }
            } else {
                let start = position
                while position < bytes.count, bytes[position] != UInt8(ascii: "<") { position += 1 }
                let text = try string(start..<position)
                guard SVGText.plain(text) != nil, !Self.contains("]]>", in: text.utf8[...]) else { throw .damaged }
                try add(.text(text))
            }
        }
        guard open.isEmpty, let root else { throw .damaged }
        return SVGDocument(before: before, root: root, after: after)
    }

    private mutating func startTag() throws(SVGReadError) -> SVGElement {
        position += 1
        let name = try self.name()
        var attributes: [SVGElement.Attribute] = []
        while true {
            let start = position
            while position < bytes.count, Self.isSpace(bytes[position]) { position += 1 }
            if starts(with: "/>") || starts(with: ">") {
                position += starts(with: ">") ? 1 : 2
                return SVGElement(name: name, attributes: attributes, tagEnd: try string(start..<position))
            }
            guard position > start else { throw .damaged }
            let attribute = try self.name()
            while position < bytes.count, Self.isSpace(bytes[position]) { position += 1 }
            guard starts(with: "=") else { throw .damaged }
            position += 1
            while position < bytes.count, Self.isSpace(bytes[position]) { position += 1 }
            guard position < bytes.count, [UInt8(ascii: "\""), UInt8(ascii: "'")].contains(bytes[position]) else { throw .damaged }
            let quote = bytes[position], first = position + 1
            guard let last = bytes[first...].firstIndex(of: quote) else { throw .damaged }
            position = last + 1
            let source = try string(first..<last)
            guard !source.utf8.contains(UInt8(ascii: "<")), let value = SVGText.plain(source), !attributes.contains(where: { $0.name == attribute }) else { throw .damaged }
            attributes.append(.init(name: attribute, value: value, source: try string(start..<position)))
        }
    }

    private mutating func name() throws(SVGReadError) -> String {
        let start = position
        while position < bytes.count, Self.isInName(bytes[position]) { position += 1 }
        guard position > start, !(0x2D...0x3A).contains(bytes[start]) else { throw .damaged }
        return try string(start..<position)
    }

    /// The text from here to the end of `mark`.
    private mutating func through(_ mark: String, from offset: Int) throws(SVGReadError) -> String {
        let start = position, mark = Array(mark.utf8)
        var end = position + offset
        while end + mark.count <= bytes.count {
            if bytes[end] == mark[0], bytes[end..<(end + mark.count)].elementsEqual(mark) {
                position = end + mark.count
                return try string(start..<position)
            }
            end += 1
        }
        throw .damaged
    }

    private func starts(with mark: String) -> Bool { bytes[position...].starts(with: mark.utf8) }

    /// Control characters aren't XML, and some programs show a text with one in a different way.
    private func string(_ range: Range<Int>) throws(SVGReadError) -> String {
        guard bytes[range].allSatisfy({ $0 >= 0x20 || Self.isSpace($0) }) else { throw .damaged }
        return String(decoding: bytes[range], as: UTF8.self)
    }

    /// Whether bytes of a text have the ASCII text `mark` in them.
    private static func contains(_ mark: String, in text: Substring.UTF8View) -> Bool {
        text.indices.contains { text[$0...].starts(with: mark.utf8) }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }

    /// Letters, digits, `-`, `.`, `:` and `_`. SVG has no name with another character.
    private static func isInName(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: ":"),
             UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"): true
        default: false
        }
    }
}

extension String {
    fileprivate func trimmingSuffix() -> String {
        var text = self
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }
}
