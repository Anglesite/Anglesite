import Foundation

// MathML Core (https://www.w3.org/TR/mathml-core/), out of the tree and into it.

extension MathFormula {
    /// The formula as a `<math>` element, on one line.
    ///
    /// Its LaTeX goes in an annotation, which a browser doesn't show and other programs read: a Fediverse
    /// server that can't draw MathML shows it instead (FEP-dc88). A formula with a sealed part has none,
    /// because LaTeX can't say what that part is. Annotations that the formula had before are left out:
    /// they describe the old one.
    public var mathML: String {
        let start = (["math"] + (isBlock ? ["display=\"block\""] : []) + attributes).joined(separator: " ")
        let parts = Self.markup(of: row)
        let body = parts.count == 1 && parts[0].hasPrefix("<mrow>") ? parts[0] : "<mrow>\(parts.joined())</mrow>"
        guard let latex else { return "<\(start)>\(body)</math>" }
        return "<\(start)><semantics>\(body)<annotation encoding=\"application/x-tex\">\(Self.escaped(latex))</annotation></semantics></math>"
    }

    /// Text as HTML has it. The braces are for an Astro page, where one starts an expression.
    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { escaped, character in
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "{": escaped += "&#123;"
            case "}": escaped += "&#125;"
            case "\u{A0}": escaped += "&nbsp;"
            default: escaped.append(character)
            }
        }
    }

    /// One element for each part, but one number for digits that follow each other.
    private static func markup(of row: [MathNode]) -> [String] {
        var parts: [String] = []
        var number = ""
        for (index, node) in row.enumerated() {
            if case .digit(let digit) = node {
                number.append(digit)
                continue
            }
            if !number.isEmpty { parts.append("<mn>\(number)</mn>") }
            number = ""
            parts.append(markup(of: node))
            if node.isFunction, index + 1 < row.count { parts += application(to: row[index + 1]) }
        }
        if !number.isEmpty { parts.append("<mn>\(number)</mn>") }
        return parts
    }

    /// What is between a function and the thing it is of: the invisible operator that a screen reader
    /// reads as "of", and a thin space where there is no bracket.
    private static func application(to next: MathNode) -> [String] {
        switch next {
        case .op(let bracket) where MathSymbols.brackets[String(bracket)] != nil: [functionApplication]
        case .fence, .table: [functionApplication]
        case .op, .space: []
        default: [functionApplication, thinSpace]
        }
    }
    fileprivate static let functionApplication = "<mo>&#x2061;</mo>"
    fileprivate static let thinSpace = "<mspace width=\"0.17em\"></mspace>"

    /// A place as one element, for the elements that count their children.
    private static func one(_ row: [MathNode]) -> String {
        let parts = markup(of: row)
        return parts.count == 1 ? parts[0] : "<mrow>\(parts.joined())</mrow>"
    }

    private static func markup(of node: MathNode) -> String {
        func bracket(_ bracket: String) -> String { bracket.isEmpty ? "" : "<mo>\(escaped(bracket))</mo>" }
        switch node {
        case .letter(let letter): return "<mi>\(escaped(letter))</mi>"
        case .name(let name):
            // One letter alone would be in italics, as a variable.
            return name.count == 1 ? "<mi mathvariant=\"normal\">\(escaped(name))</mi>" : "<mi>\(escaped(name))</mi>"
        case .digit(let digit): return "<mn>\(digit)</mn>"
        case .op(let op): return "<mo>\(escaped(String(op)))</mo>"
        case .words(let words):
            // A page doesn't show a plain space at the end of an element.
            var text = Substring(words), before = "", after = ""
            while text.first == " " { text.removeFirst(); before += "\u{A0}" }
            while text.last == " " { text.removeLast(); after += "\u{A0}" }
            return "<mtext>\(escaped(before + text + after))</mtext>"
        case .space(let width): return "<mspace width=\"\(width)\"></mspace>"
        case .fraction(let top, let bottom): return "<mfrac>\(one(top))\(one(bottom))</mfrac>"
        case .root(let body, nil): return "<msqrt>\(markup(of: body).joined())</msqrt>"
        case .root(let body, let degree?): return "<mroot>\(one(body))\(one(degree))</mroot>"
        case .accent(let mark, let body): return "<mover accent=\"true\">\(one(body))<mo>\(escaped(String(mark)))</mo></mover>"
        case .fence(let open, let body, let close): return "<mrow>\(bracket(open))\(markup(of: body).joined())\(bracket(close))</mrow>"
        case .script(let base, let lower, let upper):
            let isBelow = base.count == 1 && base[0].hasLimits
            let tag = switch (lower, upper) {
            case (_?, _?): isBelow ? "munderover" : "msubsup"
            case (_, nil): isBelow ? "munder" : "msub"
            case (nil, _): isBelow ? "mover" : "msup"
            }
            return "<\(tag)>\([base, lower, upper].compactMap { $0.map(one) }.joined())</\(tag)>"
        case .table(let open, let columns, let cells, let close):
            let rows = stride(from: 0, to: cells.count, by: max(columns, 1)).map { start in
                "<mtr>\(cells[start..<min(start + columns, cells.count)].map { "<mtd>\(markup(of: $0).joined())</mtd>" }.joined())</mtr>"
            }
            let table = "<mtable>\(rows.joined())</mtable>"
            return open.isEmpty && close.isEmpty ? table : "<mrow>\(bracket(open))\(table)\(bracket(close))</mrow>"
        case .sealed(let source): return source
        }
    }
}

extension MathNode {
    /// Whether this is a name that is used on what comes after it.
    fileprivate var isFunction: Bool {
        switch self {
        case .name(let name): MathSymbols.functions.contains(name)
        case .script(let base, _, _): base.count == 1 && base[0].isFunction
        default: false
        }
    }

    fileprivate var hasLimits: Bool {
        switch self {
        case .op(let op): MathSymbols.withLimits.contains(String(op))
        case .name(let name): MathSymbols.withLimits.contains(name)
        default: false
        }
    }
}

// MARK: - Reading

extension MathFormula {
    /// Reads a `<math>` element.
    ///
    /// Each part that ``MathNode`` can't hold without a loss becomes a ``MathNode/sealed(_:)`` one: an
    /// element that the editor doesn't know, and an element with an attribute that it can't show, such as
    /// an author's color.
    /// An `<mrow>` that only holds parts together isn't a part, so a changed formula goes back without it.
    /// - Parameter source: The element as the file has it, from `<math` to `</math>`.
    /// - Returns: `nil` when the source isn't one complete `<math>` element, or holds a comment. The
    ///   formula can't be edited then, and stays as it is.
    public init?(mathML source: String) {
        guard !source.contains("<!--"), var reader = MathElementReader(source), let math = reader.read(), math.tag == "math" else { return nil }
        self.init(math, in: source)
    }

    private init?(_ math: MathElement, in source: String) {
        var content = math.children
        if content.count == 1, content[0].tag == "semantics", content[0].attributes.isEmpty, let first = content[0].children.first {
            content = [first]
        }
        guard !math.hasOwnText else { return nil }
        row = content.count == 1 ? content[0].asRow : content.asRow
        isBlock = math.attributes.contains { $0.name == "display" && $0.value == "block" }
        attributes = math.attributes.filter { $0.name != "display" }.map(\.source)
    }
}

/// An element of the source, before it has a meaning.
private struct MathElement {
    struct Attribute {
        var name: String
        var value: String
        var source: String
    }

    var tag: String
    var attributes: [Attribute]
    var children: [MathElement]
    /// The text right in this element, with no spaces at its ends, or `nil` when it has a character
    /// reference that the reader doesn't know.
    var text: String?
    /// All of the element, as it is in the source.
    var source: Substring

    /// Whether there is text beside the children, where MathML has no place for it.
    var hasOwnText: Bool { text != "" }

    func has(only name: String, _ value: String) -> Bool {
        attributes.count == 1 && attributes[0].name == name && attributes[0].value == value
    }

    /// The parts in a place. An `<mrow>` is only what holds them together, unless it is a pair of brackets.
    var asRow: [MathNode] {
        tag == "mrow" && attributes.isEmpty && !hasOwnText && fence == nil ? children.asRow : [asNode].flatMap(\.self)
    }

    /// The parts in an element that can have any number of children.
    var content: [MathNode] { children.count == 1 ? children[0].asRow : children.asRow }

    private var sealed: [MathNode] { [.sealed(String(source))] }

    var asNode: [MathNode] {
        guard let text else { return sealed }
        switch tag {
        case "mi" where children.isEmpty:
            if has(only: "mathvariant", "normal"), !text.isEmpty { return [.name(text)] }
            guard attributes.isEmpty, !text.isEmpty else { return sealed }
            guard text.count == 1 else { return [.name(text)] }
            return MathSymbols.isLetter(text) ? [.letter(text)] : sealed
        case "mn" where children.isEmpty && attributes.isEmpty:
            guard !text.isEmpty, text.allSatisfy({ "0123456789.,".contains($0) }) else { return sealed }
            return text.map(MathNode.digit)
        case "mo" where children.isEmpty && attributes.isEmpty:
            if MathSymbols.functions.contains(text) { return [.name(text)] }
            // LaTeX says something else with the last four.
            guard text.count == 1, let op = text.first, !MathSymbols.isLetter(text), !op.isNumber, !"^~.@".contains(op) else { return sealed }
            return [.op(MathSymbols.typed[op] ?? op)]
        case "mtext" where children.isEmpty && attributes.isEmpty:
            return [.words(text.replacing("\u{A0}", with: " "))]
        case "mspace" where children.isEmpty && attributes.count == 1 && attributes[0].name == "width" && MathSymbols.isWidth(attributes[0].value):
            return [.space(attributes[0].value)]
        default: break
        }
        guard !hasOwnText else { return sealed }
        if tag == "mover", has(only: "accent", "true"), children.count == 2, children[1].tag == "mo", children[1].attributes.isEmpty,
           let mark = children[1].text, mark.count == 1, MathSymbols.accents.values.contains(mark.first!) {
            return [.accent(mark.first!, over: children[0].asRow)]
        }
        guard attributes.isEmpty else { return sealed }
        switch (tag, children.count) {
        case ("mrow", _):
            guard let fence else { return children.asRow }
            if fence.inside.count == 1, let table = fence.inside[0].table(open: fence.open, close: fence.close) { return [table] }
            return [.fence(open: fence.open, fence.inside.asRow, close: fence.close)]
        case ("mfrac", 2): return [.fraction(top: children[0].asRow, bottom: children[1].asRow)]
        case ("msqrt", _): return [.root(content, degree: nil)]
        case ("mroot", 2): return [.root(children[0].asRow, degree: children[1].asRow)]
        case ("msub", 2), ("munder", 2): return script(lower: children[1], upper: nil)
        case ("msup", 2), ("mover", 2): return script(lower: nil, upper: children[1])
        case ("msubsup", 3), ("munderover", 3): return script(lower: children[1], upper: children[2])
        case ("mtable", _): return table(open: "", close: "").map { [$0] } ?? sealed
        default: return sealed
        }
    }

    /// Limits that aren't where this editor puts them stay as they are: `<munder>` on a letter would
    /// come back as an index.
    private func script(lower: MathElement?, upper: MathElement?) -> [MathNode] {
        let base = children[0].asRow
        let isBelow = base.count == 1 && base[0].hasLimits
        guard tag.hasPrefix(isBelow ? "mu" : "ms") || (isBelow && tag == "mover") else { return sealed }
        return [.script(base: base, lower: lower?.asRow, upper: upper?.asRow)]
    }

    /// The brackets at the two ends of an `<mrow>`, when the first belongs to the last: not in `(a)+(b)`.
    /// One of them is an empty string when the other has no partner, as in `\left\{ a \right.`.
    var fence: (open: String, inside: [MathElement], close: String)? {
        func bracket(_ element: MathElement?) -> String? {
            guard let element, element.tag == "mo", element.attributes.isEmpty, element.children.isEmpty else { return nil }
            return element.text
        }
        guard !children.isEmpty else { return nil }
        // What each bracket does to the depth. The same mark opens and closes an absolute value.
        let marks = children.map { child in bracket(child).flatMap { MathSymbols.bracketKind($0) } }
        let isBar = { (kind: MathSymbols.BracketKind?) in kind == .both }
        if isBar(marks.first!) || isBar(marks.last!) {
            let bars = children.compactMap { bracket($0) }.filter { $0 == "|" || $0 == "‖" }
            if bars.count == 1 {
                return isBar(marks.first!) ? (bars[0], Array(children.dropFirst()), "") : ("", Array(children.dropLast()), bars[0])
            }
            guard bars.count == 2, bars[0] == bars[1], isBar(marks.first!), isBar(marks.last!) else { return nil }
            return (bars[0], Array(children.dropFirst().dropLast()), bars[1])
        }
        var open: [Int] = []
        var pairs: [Int: Int] = [:]
        var alone: [Int] = []
        for (index, kind) in marks.enumerated() {
            if kind == .opens { open.append(index) }
            if kind == .closes { if let start = open.popLast() { pairs[start] = index } else { alone.append(index) } }
        }
        alone += open
        let last = children.count - 1
        if pairs[0] == last { return (bracket(children[0])!, Array(children.dropFirst().dropLast()), bracket(children[last])!) }
        if alone == [0], marks[0] == .opens { return (bracket(children[0])!, Array(children.dropFirst()), "") }
        if alone == [last], marks[last] == .closes { return ("", Array(children.dropLast()), bracket(children[last])!) }
        return nil
    }

    func table(open: String, close: String) -> MathNode? {
        guard tag == "mtable", attributes.isEmpty, !hasOwnText, let columns = children.first?.children.count, columns > 0,
              MathSymbols.tables.contains(where: { $0.open == open && $0.close == close }),
              children.allSatisfy({ row in
                  row.tag == "mtr" && row.attributes.isEmpty && !row.hasOwnText && row.children.count == columns
                      && row.children.allSatisfy { $0.tag == "mtd" && $0.attributes.isEmpty && !$0.hasOwnText }
              })
        else { return nil }
        return .table(open: open, columns: columns, cells: children.flatMap(\.children).map(\.content), close: close)
    }
}

extension [MathElement] {
    fileprivate var asRow: [MathNode] {
        var row: [MathNode] = []
        var index = 0
        while index < count {
            let element = self[index]
            index += 1
            // What `application(to:)` puts after a function isn't a part of its own.
            if element.tag == "mo", element.attributes.isEmpty, element.text == "\u{2061}", row.last?.isFunction == true {
                if index < count, self[index].tag == "mspace", self[index].has(only: "width", "0.17em") { index += 1 }
                continue
            }
            row += element.asNode
        }
        return row
    }
}

/// Splits the source of a `<math>` element into elements. It keeps where each one is, because a sealed
/// part must go back exactly as it was, which an XML parser can't say. It reads what HTML allows in a
/// `<math>`: attributes with no quotes, and `<mspace/>`.
private struct MathElementReader {
    private let source: String
    private var index: String.Index
    private var depth = 0
    /// Deeper than any real formula. Each level is a level of the call stack too.
    private static let maxDepth = 100

    init?(_ source: String) {
        self.source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        index = self.source.startIndex
    }

    /// The one element that the source is, or `nil`.
    mutating func read() -> MathElement? {
        guard let element = element(), index == source.endIndex else { return nil }
        return element
    }

    private mutating func take(_ text: String) -> Bool {
        guard source[index...].hasPrefix(text) else { return false }
        index = source.index(index, offsetBy: text.count)
        return true
    }

    private mutating func take(while matches: (Character) -> Bool) -> Substring {
        let start = index
        while index < source.endIndex, matches(source[index]) { index = source.index(after: index) }
        return source[start..<index]
    }

    private mutating func element() -> MathElement? {
        depth += 1
        defer { depth -= 1 }
        let start = index
        guard depth <= Self.maxDepth, take("<") else { return nil }
        let tag = take { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        guard tag.first?.isLetter == true else { return nil }
        var attributes: [MathElement.Attribute] = []
        while true {
            _ = take(while: \.isWhitespace)
            if take("/>") {
                return MathElement(tag: String(tag), attributes: attributes, children: [], text: "", source: source[start..<index])
            }
            if take(">") { break }
            guard let attribute = attribute() else { return nil }
            attributes.append(attribute)
        }
        var children: [MathElement] = []
        var text = ""
        while !source[index...].hasPrefix("</") {
            guard index < source.endIndex else { return nil }
            if source[index] == "<" {
                guard let child = element() else { return nil }
                children.append(child)
            } else {
                text += take { $0 != "<" }
            }
        }
        guard take("</"), take(String(tag)) else { return nil }
        _ = take(while: \.isWhitespace)
        guard take(">") else { return nil }
        return MathElement(tag: String(tag), attributes: attributes, children: children, text: Self.decoded(text), source: source[start..<index])
    }

    private mutating func attribute() -> MathElement.Attribute? {
        let start = index
        let name = take { !$0.isWhitespace && !"=/>\"'<{}".contains($0) }
        guard !name.isEmpty else { return nil }
        let end = index
        _ = take(while: \.isWhitespace)
        guard take("=") else {
            index = end
            return MathElement.Attribute(name: String(name), value: "", source: String(name))
        }
        _ = take(while: \.isWhitespace)
        var value: Substring
        if let quote = ["\"", "'"].first(where: { take($0) }) {
            value = take { String($0) != quote }
            guard take(quote) else { return nil }
        } else {
            value = take { !$0.isWhitespace && !"\"'<>{}`".contains($0) }
            // In HTML the slash of `<mspace width=1em/>` is part of the value.
            guard !value.isEmpty, value.last != "/" else { return nil }
        }
        return MathElement.Attribute(name: String(name), value: Self.decoded(String(value)) ?? String(value), source: String(source[start..<index]))
    }

    /// Character references that formulas are often written with. HTML has more than 2,000 others, and a
    /// part with one of those is sealed.
    private static let references: [String: Character] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "minus": "\u{2212}", "times": "×", "divide": "÷",
        "plusmn": "±", "PlusMinus": "±", "pm": "±", "sdot": "⋅", "le": "≤", "ge": "≥", "ne": "≠", "infin": "∞", "sum": "∑", "int": "∫",
        "prod": "∏", "radic": "√", "part": "∂", "nabla": "∇", "isin": "∈", "rarr": "→", "pi": "π", "alpha": "α", "beta": "β",
        "gamma": "γ", "delta": "δ", "Delta": "Δ", "theta": "θ", "lambda": "λ", "mu": "μ", "sigma": "σ", "phi": "φ", "omega": "ω",
        "ApplyFunction": "\u{2061}", "af": "\u{2061}", "InvisibleTimes": "\u{2062}", "it": "\u{2062}", "hellip": "…", "prime": "′",
    ]

    /// `text` with its references as characters and no spaces at its ends, or `nil` when one isn't known.
    private static func decoded(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\u{C}"))
        guard trimmed.contains("&") else { return trimmed }
        var decoded = ""
        var rest = Substring(trimmed)
        while let start = rest.firstIndex(of: "&") {
            decoded += rest[..<start]
            guard let end = rest[start...].firstIndex(of: ";") else { return nil }
            let name = rest[rest.index(after: start)..<end]
            if let character = references[String(name)] {
                decoded.append(character)
            } else if name.hasPrefix("#") {
                let isHex = name.hasPrefix("#x") || name.hasPrefix("#X")
                guard let code = UInt32(name.dropFirst(isHex ? 2 : 1), radix: isHex ? 16 : 10), let scalar = Unicode.Scalar(code) else { return nil }
                decoded.unicodeScalars.append(scalar)
            } else {
                return nil
            }
            rest = rest[rest.index(after: end)...]
        }
        return decoded + rest
    }
}
