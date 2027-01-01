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
        let row = try reader.formula()
        // Deeper than this, and the formula couldn't be read from the page again.
        guard row.elementDepth <= Self.maxElementDepth else { throw .tooDeep }
        self.init(row: row, isBlock: isBlock)
    }

    /// What ``init(mathML:)`` can read, without the elements that are around each formula.
    static let maxElementDepth = 40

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
        var previous: MathNode?
        return row.reduce(into: "") { latex, node in
            var next = Self.latex(node)
            // `5{0}^2`, because the power of `50^2` is on both digits.
            if case .script(let base, _, _) = node, base.isNumber, case .digit? = previous { next = group(base) + next.dropFirst(Self.latex(base).count) }
            // `\pi r`, because `\pir` is another command.
            if next.first?.isASCIILetter == true, latex.contains(#/\\[A-Za-z]+$/#) { latex += " " }
            latex += next
            previous = node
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

    /// An upright name. `\mathrm` reads letters as one; anything else in a name needs `\operatorname`.
    private static func name(_ name: String) -> String {
        if MathSymbols.functions.contains(name) { return "\\\(name)" }
        if MathSymbols.functionsWithLimits.contains(name) { return "\\operatorname*{\(name.replacing(" ", with: "\\,"))}" }
        return name.allSatisfy(\.isLetter) ? "\\mathrm{\(name)}" : "\\operatorname{\(words(name).replacing(" ", with: "\\,"))}"
    }

    private static func words(_ words: String) -> String {
        words.reduce(into: "") { $0 += "{}%$#_&".contains($1) ? "\\\($1)" : textSymbols[$1].map { "\\\($0) " } ?? String($1) }
    }
    /// What LaTeX calls the marks that mean something else in its text.
    private static let textSymbols: [Character: String] = ["\\": "textbackslash", "^": "textasciicircum", "~": "textasciitilde"]

    private static func latex(_ node: MathNode) -> String {
        switch node {
        case .letter(let letter): return symbol(letter)
        case .name(let name): return Self.name(name)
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
            var isShort = base.count == 1 || base.isNumber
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

extension [MathNode] {
    /// Whether this is digits and nothing else.
    var isNumber: Bool {
        !isEmpty && allSatisfy { if case .digit = $0 { true } else { false } }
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
    /// Each level is a level of the call stack too, and a thread of the Mac has only 512 KB for that.
    private static let maxDepth = 40

    init(_ latex: String) {
        // A comment goes to the end of its line. Swift has the two characters of a Windows line end as one.
        tokens = latex.replacing("\r\n", with: "\n").replacing("\r", with: "\n").replacing(#/(?<escaped>\\[\s\S])|%[^\n]*/#) { $0.output.escaped.map(String.init) ?? "" }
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
            case "^", "_": try script(isUpper: token == "^", argument(), on: &row)
            case "'":
                // `f''` has one upper part with two marks.
                if case .script(let base, let lower, let upper)? = row.last, upper?.allSatisfy({ $0 == .op("′") }) ?? true {
                    row[row.count - 1] = .script(base: base, lower: lower, upper: (upper ?? []) + [.op("′")])
                } else {
                    row.append(.script(base: takeBase(from: &row), lower: nil, upper: [.op("′")]))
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
            default:
                if let first = token.first.flatMap({ MathSymbols.raisedDigits[$0] }) {
                    var digits = [MathNode.digit(first)]
                    while let digit = peek()?.first.flatMap({ MathSymbols.raisedDigits[$0] }) {
                        digits.append(.digit(digit))
                        index += 1
                    }
                    try script(isUpper: true, digits, on: &row)
                } else {
                    row += try part(token)
                }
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

    /// The part that an index or a power is on: the last one, or all of a number.
    private func takeBase(from row: inout [MathNode]) -> [MathNode] {
        let digits = row.reversed().prefix { if case .digit = $0 { true } else { false } }.count
        let base = Array(row.suffix(max(digits, 1)))
        row.removeLast(base.count)
        return base
    }

    private func script(isUpper: Bool, _ part: [MathNode], on row: inout [MathNode]) throws(MathLaTeXProblem) {
        if case .script(let base, let lower, let upper)? = row.last, isUpper ? upper == nil : lower == nil {
            row[row.count - 1] = .script(base: base, lower: isUpper ? lower : part, upper: isUpper ? part : upper)
        } else if case .script(let base, let lower, let upper?)? = row.last, isUpper, upper.allSatisfy({ $0 == .op("′") }) {
            row[row.count - 1] = .script(base: base, lower: lower, upper: upper + part) // f'^2
        } else {
            if case .script? = row.last { throw .misplaced(isUpper ? "^" : "_") }
            let base = takeBase(from: &row)
            row.append(.script(base: base, lower: isUpper ? nil : part, upper: isUpper ? part : nil))
        }
    }

    /// What a command is used on: a group, or the one thing after it.
    private mutating func argument() throws(MathLaTeXProblem) -> [MathNode] {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw .tooDeep }
        guard let token = next() else { throw .incomplete }
        guard token == "{" else { return try part(token) }
        let row = try row { $0 == "}" }
        try expect("}")
        return row
    }

    /// The plain text of a group, such as the words of `\text{…}`. `keepsSpaces` is `false` for a name, where
    /// LaTeX shows only the spaces that are commands.
    private mutating func text(keepsSpaces: Bool = true) throws(MathLaTeXProblem) -> String {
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
            case "\\backslash", "\\textbackslash", "\\textasciicircum", "\\textasciitilde":
                text += token == "\\textasciicircum" ? "^" : token == "\\textasciitilde" ? "~" : "\\"
                if index < tokens.count, tokens[index] == " " { index += 1 }
            case "~", "\\ ", "\\,", "\\:", "\\;": text += " "
            case "\\!": break
            case "\\{", "\\}", "\\%", "\\$", "\\#", "\\_", "\\&": text.append(token.last!)
            case "_", "^", "&", "$", "#": throw .misplaced(String(token))
            default:
                if token.first?.isWhitespace == true { text += keepsSpaces ? " " : "" }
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

    /// What `token` starts. Each command with parts in it has a function of its own, so that a level of parts
    /// in parts takes little of the call stack.
    private mutating func part(_ token: Substring) throws(MathLaTeXProblem) -> [MathNode] {
        if let symbol = try symbol(token) { return symbol }
        switch token {
        case "\\frac", "\\dfrac", "\\tfrac", "\\cfrac": return try fraction()
        case "\\sqrt": return try root()
        case "\\mathrm": return Self.upright(try argument())
        case "\\left": return try fence()
        case "\\begin": return try table()
        default: return try accent(token)
        }
    }

    private mutating func fraction() throws(MathLaTeXProblem) -> [MathNode] {
        let top = try argument()
        return [.fraction(top: top, bottom: try argument())]
    }

    private mutating func root() throws(MathLaTeXProblem) -> [MathNode] {
        guard peek() == "[" else { return [.root(try argument(), degree: nil)] }
        index += 1
        let degree = try row { $0 == "]" }
        try expect("]")
        return [.root(try argument(), degree: degree)]
    }

    private mutating func fence() throws(MathLaTeXProblem) -> [MathNode] {
        let open = try bracket()
        let body = try row { $0 == "\\right" }
        try expect("\\right")
        return [.fence(open: open, body, close: try bracket())]
    }

    private mutating func accent(_ token: Substring) throws(MathLaTeXProblem) -> [MathNode] {
        guard let mark = MathSymbols.accents[String(token.dropFirst())] else { throw .unknownCommand(String(token)) }
        return [.accent(mark, over: try argument())]
    }

    /// The symbol, the space or the text that `token` is, or `nil` for a command with parts in it.
    private mutating func symbol(_ token: Substring) throws(MathLaTeXProblem) -> [MathNode]? {
        guard token.first == "\\", token.count > 1 else {
            let character = token.first!
            if character.isASCII, character.isNumber || character == "." { return [.digit(character)] }
            if MathSymbols.isLetter(String(character)) { return [.letter(String(character))] }
            if character == "~" { return [.space("0.25em")] }
            if "}&_#$\\".contains(character) || !MathSymbols.isOperator(character) { throw .misplaced(String(character)) }
            return [.op(MathSymbols.typed[character] ?? character)]
        }
        let command = String(token.dropFirst())
        if let letter = MathSymbols.letters[command] { return [.letter(letter)] }
        if let op = MathSymbols.operators[command] { return [.op(op)] }
        if MathSymbols.functions.contains(command) { return [.name(command)] }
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
        case "text", "textrm", "mbox": return [.words(try text())]
        case "operatorname": return [.name(try text(keepsSpaces: false))]
        case "operatorname*":
            let name = try text(keepsSpaces: false)
            guard MathSymbols.functionsWithLimits.contains(name) else { throw .unknownCommand("\\operatorname*{\(name)}") }
            return [.name(name)]
        case "hspace", "hspace*":
            let width = try text()
            guard MathSymbols.isWidth(width) else { throw .misplaced(width) }
            return [.space(width)]
        case "right", "end": throw .misplaced(String(token))
        default: return nil
        }
    }

    /// `row` with its letters as upright names: `H` and `O` of `\mathrm{H_2O}`.
    private static func upright(_ row: [MathNode]) -> [MathNode] {
        row.reduce(into: []) { upright, node in
            switch node {
            case .letter(let letter):
                if case .name(let name)? = upright.last { upright[upright.count - 1] = .name(name + letter) } else { upright.append(.name(letter)) }
            case .script(let base, let lower, let upper):
                upright.append(.script(base: Self.upright(base), lower: lower.map(Self.upright), upper: upper.map(Self.upright)))
            default: upright.append(node)
            }
        }
    }

    /// Goes past the space after a row, as in `\\[4pt]`.
    private mutating func skipRowGap() {
        guard peek() == "[", let end = tokens[index...].firstIndex(of: "]") else { return }
        let gap = tokens[(index + 1)..<end].joined().trimmingCharacters(in: .whitespaces)
        if MathSymbols.isWidth(gap) { index = end + 1 }
    }

    private mutating func table() throws(MathLaTeXProblem) -> [MathNode] {
        let name = try text()
        guard let kind = MathSymbols.tables.first(where: { $0.name == name }) else { throw .unknownEnvironment(name) }
        var rows: [[[MathNode]]] = [[]]
        cells: while true {
            rows[rows.count - 1].append(try row { $0 == "&" || $0 == "\\\\" || $0 == "\\end" })
            switch next() {
            case "&": continue
            case "\\\\":
                skipRowGap()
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
        return [.table(open: kind.open, columns: columns, cells: cells, close: kind.close)]
    }
}
