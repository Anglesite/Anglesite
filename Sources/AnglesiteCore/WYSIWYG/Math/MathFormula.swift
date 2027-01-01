import Foundation

/// A formula on a page: what the Equation sheet changes, and what the page keeps as MathML.
///
/// The MathML is the original. ``init(mathML:)`` reads it and ``mathML`` writes it. LaTeX is a second way
/// to type the same formula (``MathNode`` has no part that only one of the two can hold, other than
/// ``MathNode/sealed(_:)``), so the LaTeX in the file is a copy for other programs, and never read back
/// in place of the MathML.
public struct MathFormula: Equatable, Sendable {
    /// The parts of the formula, in order.
    public var row: [MathNode]
    /// Whether the formula is on a line of its own (`display="block"`) or in a line of text.
    public var isBlock: Bool
    /// The other attributes of the `<math>` element, as the file has them, such as an `id` or a class.
    public var attributes: [String]

    /// Creates a formula.
    /// - Parameters:
    ///   - row: The parts of the formula.
    ///   - isBlock: Whether it is on a line of its own.
    ///   - attributes: Other attributes of the `<math>` element, each as it is in the source.
    public init(row: [MathNode], isBlock: Bool, attributes: [String] = []) {
        self.row = row
        self.isBlock = isBlock
        self.attributes = attributes
    }

    /// Whether a part of the formula is one that the editor keeps as it is.
    public var hasSealedPart: Bool { row.hasSealedPart }

    /// How many places still wait for something, such as the bottom of a new fraction.
    public var emptyPlaces: Int { row.emptyPlaces }
}

/// One part of a formula. It is a tree: the top of a fraction is a list of parts again.
public indirect enum MathNode: Equatable, Sendable {
    /// A variable, in italics: one letter.
    case letter(String)
    /// An upright name: a function such as `sin`, or a unit such as `kg`.
    case name(String)
    /// One digit of a number, or the mark in it: `.` or `,`.
    case digit(Character)
    /// An operator, a bracket or another mark.
    case op(Character)
    /// Ordinary words in the formula.
    case words(String)
    /// A space, by its width in CSS, such as `1em`.
    case space(String)
    case fraction(top: [MathNode], bottom: [MathNode])
    /// A root. `degree` is `nil` for a square root.
    case root([MathNode], degree: [MathNode]?)
    /// A base with a lower part, an upper part or both: an index, a power, the limits of a sum.
    case script(base: [MathNode], lower: [MathNode]?, upper: [MathNode]?)
    /// A mark over a part, such as an arrow or a bar.
    case accent(Character, over: [MathNode])
    /// A pair of brackets that grow with what is in them. An empty string is a side with no bracket.
    case fence(open: String, [MathNode], close: String)
    /// Cells in rows, in brackets or not. `cells` has them row by row.
    case table(open: String, columns: Int, cells: [[MathNode]], close: String)
    /// MathML that the editor doesn't know, as it is in the source. It can be moved and deleted, and
    /// never changes.
    case sealed(String)

    /// The places in this part that hold parts again, from left to right and from top to bottom.
    public var places: [[MathNode]] {
        switch self {
        case .letter, .name, .digit, .op, .words, .space, .sealed: []
        case .fraction(let top, let bottom): [top, bottom]
        case .root(let body, let degree): [degree, body].compactMap(\.self)
        case .script(let base, let lower, let upper): [base, lower, upper].compactMap(\.self)
        case .accent(_, let body), .fence(_, let body, _): [body]
        case .table(_, _, let cells, _): cells
        }
    }
}

extension [MathNode] {
    /// Whether any part, at any depth, is a ``MathNode/sealed(_:)`` one.
    var hasSealedPart: Bool {
        contains { node in
            if case .sealed = node { return true }
            return node.places.contains(where: \.hasSealedPart)
        }
    }

    /// How many elements are in each other where it is deepest, as the MathML has them.
    var elementDepth: Int {
        lazy.map { node in
            let around = switch node {
            case .table: 4 // the brackets, the table, the row and the cell
            case .fence: 1
            default: 2 // the element and the `<mrow>` of its place
            }
            return around + (node.places.lazy.map(\.elementDepth).max() ?? 0)
        }.max() ?? 0
    }

    var emptyPlaces: Int {
        reduce(0) { total, node in
            node.places.reduce(total) { $0 + ($1.isEmpty ? 1 : $1.emptyPlaces) }
        }
    }
}

/// What MathML and LaTeX call the same thing.
enum MathSymbols {
    /// The LaTeX name of each letter that isn't on the keyboard.
    static let letters: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π",
        "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "ϕ",
        "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
        "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "infty": "∞", "partial": "∂", "ell": "ℓ",
        "hbar": "ℏ", "emptyset": "∅", "aleph": "ℵ", "Re": "ℜ", "Im": "ℑ", "imath": "ı", "jmath": "ȷ",
    ]

    /// The LaTeX name of each operator. Where two names give the same one, `preferredNames` says which is
    /// written.
    static let operators: [String: Character] = [
        "pm": "±", "mp": "∓", "times": "×", "div": "÷", "cdot": "⋅", "ast": "∗", "star": "⋆", "circ": "∘", "bullet": "∙",
        "oplus": "⊕", "otimes": "⊗", "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠", "ll": "≪", "gg": "≫",
        "approx": "≈", "equiv": "≡", "cong": "≅", "sim": "∼", "simeq": "≃", "propto": "∝", "perp": "⊥", "parallel": "∥",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "gets": "←", "leftrightarrow": "↔", "uparrow": "↑", "downarrow": "↓",
        "Rightarrow": "⇒", "implies": "⟹", "Leftarrow": "⇐", "Leftrightarrow": "⇔", "iff": "⟺", "mapsto": "↦",
        "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "supset": "⊃", "subseteq": "⊆", "supseteq": "⊇", "cup": "∪", "cap": "∩",
        "setminus": "∖", "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨", "neg": "¬", "lnot": "¬", "forall": "∀", "exists": "∃",
        "therefore": "∴", "because": "∵", "nabla": "∇", "angle": "∠", "triangle": "△", "prime": "′",
        "sum": "∑", "prod": "∏", "coprod": "∐", "bigcup": "⋃", "bigcap": "⋂", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "mid": "∣", "colon": ":", "backslash": "\\",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "lbrace": "{", "rbrace": "}",
        "lvert": "|", "rvert": "|", "vert": "|", "Vert": "‖", "lVert": "‖", "rVert": "‖",
        "{": "{", "}": "}", "|": "‖", "%": "%", "&": "&", "#": "#", "$": "$", "_": "_",
    ]

    private static let preferredNames: Set = [
        "le", "ge", "ne", "to", "leftarrow", "wedge", "vee", "neg", "ldots", "|", "{", "}", "epsilon",
    ]

    /// The LaTeX name of a letter or an operator, with no backslash.
    static let names: [String: String] = {
        var names: [String: String] = [:]
        for (name, symbol) in letters { names[symbol] = name }
        for (name, symbol) in operators.sorted(by: { $0.key < $1.key }) where name != "colon" && !name.hasSuffix("vert") {
            if names[String(symbol)] == nil || preferredNames.contains(name) { names[String(symbol)] = name }
        }
        return names
    }()

    /// The names of functions that LaTeX has a command for.
    static let functions: Set = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "lg", "exp",
        "lim", "limsup", "liminf", "max", "min", "sup", "inf", "det", "gcd", "dim", "ker", "deg", "arg", "hom", "Pr",
    ]

    /// Functions that LaTeX has no command for, but writes with `\operatorname*`, because they have limits.
    static let functionsWithLimits: Set = ["argmax", "argmin", "arg max", "arg min", "ess sup", "ess inf", "colim"]

    /// What has its limits below and above it, on a line of its own.
    static let withLimits = functionsWithLimits.union([
        "∑", "∏", "∐", "⋃", "⋂", "lim", "limsup", "liminf", "max", "min", "sup", "inf", "det", "gcd", "Pr",
    ])

    /// The mark of each accent command.
    static let accents: [String: Character] = [
        "hat": "^", "bar": "¯", "overline": "‾", "vec": "→", "dot": "˙", "ddot": "¨", "tilde": "~",
    ]

    /// The widths of the space commands.
    static let spaces: [String: String] = [",": "0.17em", ":": "0.22em", ";": "0.28em", "!": "-0.17em", " ": "0.25em", "quad": "1em", "qquad": "2em"]

    /// Each bracket that opens, and the one that closes it.
    static let brackets: [String: String] = [
        "(": ")", "[": "]", "{": "}", "|": "|", "‖": "‖", "⟨": "⟩", "⌊": "⌋", "⌈": "⌉",
    ]

    enum BracketKind { case opens, closes, both }

    static func bracketKind(_ bracket: String) -> BracketKind? {
        if let partner = brackets[bracket] { return partner == bracket ? .both : .opens }
        return brackets.values.contains(bracket) ? .closes : nil
    }

    /// Marks that the keyboard has, and the one that a formula uses in their place, as LaTeX does.
    static let typed: [Character: Character] = ["-": "\u{2212}", "*": "∗", "'": "′"]

    /// Whether the character is a variable, and not an operator.
    static func isLetter(_ character: String) -> Bool {
        letterSymbols.contains(character) || character.first?.isLetter == true
    }
    private static let letterSymbols = Set(letters.values)

    /// Whether the character can be an operator. LaTeX says something else with the last four.
    static func isOperator(_ character: Character) -> Bool {
        !isLetter(String(character)) && !character.isNumber && !character.isWhitespace && !"^~.@".contains(character)
    }

    /// Small digits that have a character of their own, which a paste from a text often has.
    static let raisedDigits: [Character: Character] = [
        "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
    ]

    /// Whether `width` is a number with a unit that a space can have.
    static func isWidth(_ width: String) -> Bool {
        width.wholeMatch(of: #/-?(?:\d+\.?\d*|\.\d+)(?:em|ex|rem|ch|px|pt)/#) != nil
    }

    /// The brackets of each kind of table.
    static let tables: [(name: String, open: String, close: String)] = [
        ("matrix", "", ""), ("pmatrix", "(", ")"), ("bmatrix", "[", "]"), ("Bmatrix", "{", "}"), ("vmatrix", "|", "|"),
        ("Vmatrix", "‖", "‖"), ("cases", "{", ""),
    ]

    /// Styled letters, which MathML Core has as characters of their own: `ℝ` for `\mathbb{R}`.
    static let alphabets: [(command: String, letters: [Character: String])] = [
        ("mathbb", alphabet(upper: 0x1D538, lower: 0x1D552, holes: ["C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ"])),
        ("mathbf", alphabet(upper: 0x1D400, lower: 0x1D41A, holes: [:])),
        ("mathcal", alphabet(upper: 0x1D49C, lower: nil, holes: [
            "B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ", "M": "ℳ", "R": "ℛ",
        ])),
    ]

    /// Unicode has 26 letters in a row for each style, but leaves out those that it had before.
    private static func alphabet(upper: UInt32, lower: UInt32?, holes: [Character: String]) -> [Character: String] {
        var letters: [Character: String] = [:]
        for (first, start) in [(UInt32(65), upper), (UInt32(97), lower)] {
            guard let start else { continue }
            for index in UInt32(0)..<26 {
                guard let plain = Unicode.Scalar(first + index), let styled = Unicode.Scalar(start + index) else { continue }
                letters[Character(plain)] = holes[Character(plain)] ?? String(Character(styled))
            }
        }
        return letters
    }
}
