import Foundation

// The part of LaTeX's math mode that a formula on a page needs, out of the tree and into it.

/// Why some LaTeX isn't a formula yet. Each case is a sentence in the Equation sheet, so it says what the
/// owner can correct.
public enum MathLaTeXProblem: Error, Equatable, Sendable {
    /// A command that the editor doesn't know, with its backslash.
    case unknownCommand(String)
    /// A `\begin{…}` of a kind that the editor doesn't know.
    case unknownEnvironment(String)
    /// A brace, a `\right` or an `\end{…}` that must come and doesn't.
    case missing(String)
    /// The LaTeX ends where a command needs something more.
    case incomplete
    /// A character that means nothing where it is, such as a `&` outside of a matrix.
    case misplaced(String)
    /// Parts in parts, more than any formula has.
    case tooDeep
}

extension MathFormula {
    /// Reads LaTeX, with or without the `$` signs or the `\[ \]` around it.
    /// - Parameters:
    ///   - latex: What the owner typed or pasted.
    ///   - isBlock: Whether the formula is on a line of its own.
    /// - Throws: ``MathLaTeXProblem`` for the first thing in it that isn't right.
    public init(latex: String, isBlock: Bool) throws(MathLaTeXProblem) {
        var reader = LaTeXReader(Self.withoutDelimiters(latex))
        self.init(row: try reader.formula(), isBlock: isBlock)
    }

    private static func withoutDelimiters(_ latex: String) -> String {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        for (start, end) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")]
        where trimmed.hasPrefix(start) && trimmed.hasSuffix(end) && trimmed.count >= start.count + end.count {
            return String(trimmed.dropFirst(start.count).dropLast(end.count))
        }
        return trimmed
    }

    /// The formula as LaTeX, or `nil` when it has a sealed part, which LaTeX can't say.
    public var latex: String? {
        hasSealedPart ? nil : Self.latex(row)
    }

    private static func latex(_ row: [MathNode]) -> String {
        row.reduce(into: "") { latex, node in
            let next = Self.latex(node)
            // `\pi r`, because `\pir` is another command.
            if next.first?.isASCIILetter == true, latex.contains(#/\\[A-Za-z]+$/#) { latex += " " }
            latex += next
        }
    }

    private static func group(_ row: [MathNode]) -> String { "{\(latex(row))}" }

    /// `2` in `x^2`, but `{10}` in `x^{10}`.
    private static func short(_ row: [MathNode]) -> String {
        let latex = latex(row)
        return latex.count == 1 ? latex : "{\(latex)}"
    }

    private static func symbol(_ symbol: String) -> String {
        for alphabet in MathSymbols.alphabets {
            if let plain = alphabet.letters.first(where: { $0.value == symbol })?.key { return "\\\(alphabet.command){\(plain)}" }
        }
        return MathSymbols.names[symbol].map { "\\\($0)" } ?? symbol
    }

    private static func words(_ words: String) -> String {
        words.reduce(into: "") { $0 += "{}%$#_&".contains($1) ? "\\\($1)" : $1 == "\\" ? "\\backslash " : String($1) }
    }

    private static func latex(_ node: MathNode) -> String {
        switch node {
        case .letter(let letter): return symbol(letter)
        case .name(let name): return MathSymbols.functions.contains(name) ? "\\\(name)" : "\\mathrm{\(words(name))}"
        case .digit(","): return "{,}"
        case .digit(let digit): return String(digit)
        case .op("\u{2212}"): return "-"
        case .op("∗"): return "*"
        case .op(let op): return symbol(String(op))
        case .words(let text): return "\\text{\(words(text))}"
        case .space(let width):
            return MathSymbols.spaces.first { $0.value == width }.map { "\\\($0.key)" } ?? "\\hspace{\(width)}"
        case .fraction(let top, let bottom): return "\\frac\(group(top))\(group(bottom))"
        case .root(let body, nil): return "\\sqrt\(group(body))"
        case .root(let body, let degree?):
            let degree = latex(degree)
            return "\\sqrt[\(degree.contains("]") ? "{\(degree)}" : degree)]\(group(body))"
        case .accent(let mark, let body):
            return "\\\(MathSymbols.accents.first { $0.value == mark }?.key ?? "hat")\(group(body))"
        case .script(let base, let lower, let upper):
            var isShort = base.count == 1
            if case .script? = base.first { isShort = false }
            let start = (isShort ? latex(base) : group(base)) + (lower.map { "_\(short($0))" } ?? "")
            guard let upper else { return start }
            // `f'` is the short form of `f^{\prime}`.
            let isPrimes = !upper.isEmpty && upper.allSatisfy { $0 == .op("′") }
            return start + (isPrimes ? String(repeating: "'", count: upper.count) : "^\(short(upper))")
        case .fence(let open, let body, let close):
            return ["\\left" + (open.isEmpty ? "." : symbol(open)), latex(body), "\\right" + (close.isEmpty ? "." : symbol(close))]
                .reduce(into: "") { latex, next in
                    if next.first?.isASCIILetter == true, latex.contains(#/\\[A-Za-z]+$/#) { latex += " " }
                    latex += next
                }
        case .table(let open, let columns, let cells, let close):
            let name = MathSymbols.tables.first { $0.open == open && $0.close == close }?.name ?? "matrix"
            let rows = stride(from: 0, to: cells.count, by: max(columns, 1)).map { start in
                cells[start..<min(start + columns, cells.count)].map(latex).joined(separator: " & ")
            }
            return "\\begin{\(name)}\(rows.joined(separator: " \\\\ "))\\end{\(name)}"
        case .sealed: return ""
        }
    }
}

extension Character {
    fileprivate var isASCIILetter: Bool { isASCII && isLetter }
}

private struct LaTeXReader {
    /// A command with its backslash, a run of spaces, or one character.
    private var tokens: [Substring]
    private var index = 0
    private var depth = 0
    /// Each level is a level of the call stack too. ``MathFormula/init(mathML:)`` has the same limit, and
    /// one part can be two elements deep.
    private static let maxDepth = 40

    init(_ latex: String) {
        // A comment goes to the end of its line.
        tokens = latex.replacing(#/(?<escaped>\\[\s\S])|%[^\n]*/#) { $0.output.escaped.map(String.init) ?? "" }
            .matches(of: #/\\(?:operatorname|hspace)\*|\\[A-Za-z]+|\\[\s\S]|\s+|[\s\S]/#).map(\.output)
    }

    mutating func formula() throws(MathLaTeXProblem) -> [MathNode] {
        let row = try row { _ in false }
        return row
    }

    private mutating func skipSpaces() {
        while index < tokens.count, tokens[index].first?.isWhitespace == true { index += 1 }
    }

    private mutating func peek() -> Substring? {
        skipSpaces()
        return index < tokens.count ? tokens[index] : nil
    }

    private mutating func next() -> Substring? {
        defer { index += 1 }
        return peek()
    }

    private mutating func expect(_ token: String) throws(MathLaTeXProblem) {
        guard next() == Substring(token) else { throw .missing(token) }
    }

    private mutating func row(until isEnd: (Substring) -> Bool) throws(MathLaTeXProblem) -> [MathNode] {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw .tooDeep }
        var row: [MathNode] = []
        while let token = peek(), !isEnd(token) {
            index += 1
            switch token {
            case "^", "_": try script(isUpper: token == "^", on: &row)
            case "'":
                // `f''` has one upper part with two marks.
                if case .script(let base, let lower, let upper)? = row.last, upper?.allSatisfy({ $0 == .op("′") }) ?? true {
                    row[row.count - 1] = .script(base: base, lower: lower, upper: (upper ?? []) + [.op("′")])
                } else {
                    row = row.dropLast() + [.script(base: row.suffix(1), lower: nil, upper: [.op("′")])]
                }
            case "{":
                index -= 1
                let group = try argument()
                let isBase = ["^", "_", "'"].contains(peek())
                // `1{,}000` is how LaTeX has a comma in a number.
                if group == [.op(",")] { row.append(.digit(",")) }
                else if isBase { row.append(try base(group)) }
                else { row += group }
            case "\\limits", "\\nolimits", "\\displaystyle", "\\textstyle": break
            case "\\big", "\\Big", "\\bigg", "\\Bigg", "\\bigl", "\\bigr", "\\Bigl", "\\Bigr", "\\biggl", "\\biggr": break
            default: row += try part(token)
            }
        }
        return row
    }

    /// A group with a script on it, such as `{ab}^2`.
    private mutating func base(_ group: [MathNode]) throws(MathLaTeXProblem) -> MathNode {
        let mark = next()
        if mark == "'" { return .script(base: group, lower: nil, upper: [.op("′")]) }
        let isUpper = mark == "^"
        let part = try argument()
        return .script(base: group, lower: isUpper ? nil : part, upper: isUpper ? part : nil)
    }

    private mutating func script(isUpper: Bool, on row: inout [MathNode]) throws(MathLaTeXProblem) {
        let part = try argument()
        if case .script(let base, let lower, let upper)? = row.last, isUpper ? upper == nil : lower == nil {
            row[row.count - 1] = .script(base: base, lower: isUpper ? lower : part, upper: isUpper ? part : upper)
        } else if case .script(let base, let lower, let upper?)? = row.last, isUpper, upper.allSatisfy({ $0 == .op("′") }) {
            row[row.count - 1] = .script(base: base, lower: lower, upper: upper + part) // f'^2
        } else {
            if case .script? = row.last { throw .misplaced(isUpper ? "^" : "_") }
            let base = Array(row.suffix(1))
            row.removeLast(base.count)
            row.append(.script(base: base, lower: isUpper ? nil : part, upper: isUpper ? part : nil))
        }
    }

    /// What a command is used on: a group, or the one thing after it.
    private mutating func argument() throws(MathLaTeXProblem) -> [MathNode] {
        guard let token = next() else { throw .incomplete }
        guard token == "{" else { return try part(token) }
        let row = try row { $0 == "}" }
        try expect("}")
        return row
    }

    /// The plain text of a group, such as the words of `\text{…}`.
    private mutating func text() throws(MathLaTeXProblem) -> String {
        try expect("{")
        var text = ""
        var open = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            switch token {
            case "}" where open == 0: return text
            case "{": open += 1
            case "}": open -= 1
            case "\\backslash", "\\textbackslash":
                text += "\\"
                if index < tokens.count, tokens[index] == " " { index += 1 }
            case "~": text += " "
            default:
                if token.first?.isWhitespace == true { text += " " }
                else if token.count == 2, token.first == "\\", token.last?.isASCIILetter == false { text.append(token.last!) }
                else if token.first == "\\" { throw .unknownCommand(String(token)) }
                else { text += token }
            }
        }
        throw .missing("}")
    }

    private mutating func bracket() throws(MathLaTeXProblem) -> String {
        guard let token = next() else { throw .incomplete }
        if token == "." { return "" }
        let bracket = token.first == "\\" ? MathSymbols.operators[String(token.dropFirst())].map { String($0) } : String(token)
        guard let bracket, MathSymbols.bracketKind(bracket) != nil else { throw .misplaced(String(token)) }
        return bracket
    }

    private mutating func part(_ token: Substring) throws(MathLaTeXProblem) -> [MathNode] {
        guard token.first == "\\", token.count > 1 else {
            let character = token.first!
            if character.isASCII, character.isNumber || character == "." { return [.digit(character)] }
            if MathSymbols.isLetter(String(character)) { return [.letter(String(character))] }
            if character == "~" { return [.space("0.25em")] }
            if "}&^_#$\\".contains(character) { throw .misplaced(String(character)) }
            return [.op(MathSymbols.typed[character] ?? character)]
        }
        let command = String(token.dropFirst())
        if let letter = MathSymbols.letters[command] { return [.letter(letter)] }
        if let op = MathSymbols.operators[command] { return [.op(op)] }
        if MathSymbols.functions.contains(command) { return [.name(command)] }
        if let mark = MathSymbols.accents[command] { return [.accent(mark, over: try argument())] }
        if let width = MathSymbols.spaces[command] { return [.space(width)] }
        if let alphabet = MathSymbols.alphabets.first(where: { $0.command == command }) {
            var letters: [MathNode] = []
            for character in try text() {
                guard let letter = alphabet.letters[character] else { throw .misplaced(String(character)) }
                letters.append(.letter(letter))
            }
            return letters
        }
        switch command {
        case "frac", "dfrac", "tfrac", "cfrac":
            let top = try argument()
            return [.fraction(top: top, bottom: try argument())]
        case "sqrt":
            guard peek() == "[" else { return [.root(try argument(), degree: nil)] }
            index += 1
            let degree = try row { $0 == "]" }
            try expect("]")
            return [.root(try argument(), degree: degree)]
        case "text", "textrm", "mbox": return [.words(try text())]
        case "mathrm", "operatorname", "operatorname*": return [.name(try text())]
        case "hspace", "hspace*":
            let width = try text()
            guard MathSymbols.isWidth(width) else { throw .misplaced(width) }
            return [.space(width)]
        case "left":
            let open = try bracket()
            let body = try row { $0 == "\\right" }
            try expect("\\right")
            return [.fence(open: open, body, close: try bracket())]
        case "begin": return [try table()]
        case "right", "end": throw .misplaced(String(token))
        default: throw .unknownCommand(String(token))
        }
    }

    private mutating func table() throws(MathLaTeXProblem) -> MathNode {
        let name = try text()
        guard let kind = MathSymbols.tables.first(where: { $0.name == name }) else { throw .unknownEnvironment(name) }
        var rows: [[[MathNode]]] = [[]]
        cells: while true {
            rows[rows.count - 1].append(try row { $0 == "&" || $0 == "\\\\" || $0 == "\\end" })
            switch next() {
            case "&": continue
            case "\\\\":
                // The last row can have a `\\` too.
                if peek() == "\\end" { index += 1; break cells }
                rows.append([])
            case "\\end": break cells
            default: throw .missing("\\end{\(name)}")
            }
        }
        guard try text() == name else { throw .missing("\\end{\(name)}") }
        let columns = rows.map(\.count).max() ?? 1
        let cells = rows.flatMap { $0 + Array(repeating: [], count: columns - $0.count) }
        return .table(open: kind.open, columns: columns, cells: cells, close: kind.close)
    }
}
