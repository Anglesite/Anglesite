import Foundation

/// A formula with a caret in it: what the Equation sheet does for a key, a click or a button.
///
/// The sheet draws ``markup`` and the caret, and has no rules of its own about formulas.
public struct MathEditor: Equatable, Sendable {
    /// Where the next part goes.
    public struct Caret: Equatable, Sendable {
        /// The place that the caret is in: the index of a part, then the index of one of its
        /// ``MathNode/places``, and so on. Empty for the formula itself.
        public var path: [Int]
        /// How many parts of that place are before the caret.
        public var offset: Int
        /// Whether what is typed goes in the words before the caret.
        public var isInWords = false

        /// Creates a caret.
        public init(path: [Int] = [], offset: Int) {
            self.path = path
            self.offset = offset
        }
    }

    /// A part with places to fill in, from a button of the sheet.
    public enum Structure: String, CaseIterable, Sendable {
        case fraction, power, index, squareRoot, root, sum, integral, parentheses, matrix, cases, words
    }

    /// A move of the caret, by the key that makes it.
    public enum Move: Sendable {
        case left, right, up, down, start, end
        /// Tab and Shift-Tab: the next or the last place that is still empty.
        case nextEmpty, previousEmpty
    }

    /// A change of a table with the caret in it.
    public enum TableChange: CaseIterable, Sendable {
        case addRow, addColumn, removeRow, removeColumn
    }

    private struct Step: Equatable, Sendable {
        var formula: MathFormula
        var caret: Caret
    }

    public private(set) var formula: MathFormula
    public private(set) var caret: Caret
    private var undone: [Step] = []
    private var done: [Step] = []

    /// Starts with the caret after the last part.
    public init(_ formula: MathFormula) {
        self.formula = formula
        caret = Caret(offset: formula.row.count)
    }

    /// The formula for the sheet's drawing: MathML with the path of each part in a `data-path`.
    public var markup: String { formula.editorMarkup }

    public var canUndo: Bool { !done.isEmpty }
    public var canRedo: Bool { !undone.isEmpty }

    /// The place that the caret is in. `nil` for the formula itself.
    public var place: MathPlace? {
        guard let (parent, index) = parent else { return nil }
        return parent.placeKinds[index]
    }

    /// The part before the caret, for VoiceOver.
    public var partBeforeCaret: MathNode? { caret.offset > 0 ? row[caret.offset - 1] : nil }

    /// Whether the caret is in a cell, at any depth, so that the table can change.
    public var isInTable: Bool { table != nil }

    private var row: [MathNode] {
        get { formula.row[at: caret.path[...]] }
        set { formula.row[at: caret.path[...]] = newValue }
    }

    /// The part that the caret is in, and the index of its place.
    private var parent: (node: MathNode, place: Int)? {
        guard let place = caret.path.last else { return nil }
        let path = caret.path.dropLast(2)
        return (formula.row[at: path][caret.path[path.count]], place)
    }

    // MARK: - The caret

    /// Moves the caret.
    /// - Returns: `false` when there is nowhere to go, so that the key can do something else.
    @discardableResult
    public mutating func move(_ move: Move) -> Bool {
        let before = caret
        caret.isInWords = false
        switch move {
        case .left: left()
        case .right: right()
        case .up: vertical(-1)
        case .down: vertical(1)
        case .start: caret = Caret(offset: 0)
        case .end: caret = Caret(offset: formula.row.count)
        case .nextEmpty, .previousEmpty: goToEmpty(isNext: move == .nextEmpty)
        }
        return caret != before
    }

    /// Puts the caret where the owner clicked.
    /// - Parameters:
    ///   - path: The `data-path` that was clicked.
    ///   - isAfter: Whether the click was on the second half of it.
    public mutating func click(path: [Int], isAfter: Bool) {
        var clicked: Caret
        if path.count.isMultiple(of: 2) {
            guard let row = formula.row.place(at: path[...]) else { return }
            clicked = Caret(path: path, offset: isAfter ? row.count : 0)
        } else {
            guard let row = formula.row.place(at: path.dropLast()), row.indices.contains(path[path.count - 1]) else { return }
            clicked = Caret(path: Array(path.dropLast()), offset: path[path.count - 1] + (isAfter ? 1 : 0))
            if isAfter, case .words = row[path[path.count - 1]] { clicked.isInWords = true }
        }
        caret = clicked
    }

    private mutating func right() {
        guard caret.offset < row.count else { return leave(1) }
        if row[caret.offset].places.isEmpty {
            caret.offset += 1
        } else {
            caret = Caret(path: caret.path + [caret.offset, 0], offset: 0)
        }
    }

    private mutating func left() {
        guard caret.offset > 0 else { return leave(-1) }
        if let last = row[caret.offset - 1].places.last {
            caret = Caret(path: caret.path + [caret.offset - 1, row[caret.offset - 1].places.count - 1], offset: last.count)
        } else {
            caret.offset -= 1
        }
    }

    /// Goes to the next (1) or the last (-1) place of the same part, or out of it on that side.
    private mutating func leave(_ step: Int) {
        guard let (node, place) = parent else { return }
        let outer = Array(caret.path.dropLast(2)), index = caret.path[outer.count]
        if node.places.indices.contains(place + step) {
            caret = Caret(path: outer + [index, place + step], offset: step > 0 ? 0 : node.places[place + step].count)
        } else {
            caret = Caret(path: outer, offset: index + (step > 0 ? 1 : 0))
        }
    }

    /// Up and down go to the place above or below in the closest part that has one: the other side of a
    /// fraction, the power of a letter, the next row of a table.
    private mutating func vertical(_ step: Int) {
        var path = caret.path
        while let place = path.last {
            let outer = Array(path.dropLast(2)), index = path[outer.count]
            let node = formula.row[at: outer[...]][index]
            let next: Int? = switch node {
            case .table(_, let columns, _, _): place + step * columns
            default:
                node.placesFromTheTop.firstIndex(of: place).flatMap { at in
                    node.placesFromTheTop.indices.contains(at + step) ? node.placesFromTheTop[at + step] : nil
                }
            }
            if let next, node.places.indices.contains(next) {
                caret = Caret(path: outer + [index, next], offset: node.places[next].count)
                return
            }
            path = outer
        }
    }

    private mutating func goToEmpty(isNext: Bool) {
        func empty(in row: [MathNode], at path: [Int]) -> [[Int]] {
            row.enumerated().flatMap { index, node in
                node.places.enumerated().flatMap { place, inside in
                    let path = path + [index, place]
                    return inside.isEmpty ? [path] : empty(in: inside, at: path)
                }
            }
        }
        let places = empty(in: formula.row, at: []).filter { $0 != caret.path }
        // The path to the part after the caret, which is before all that is in that part.
        let here = caret.path + [caret.offset]
        let next = isNext
            ? places.first { here.lexicographicallyPrecedes($0) } ?? places.first
            : places.last { $0.lexicographicallyPrecedes(here) } ?? places.last
        if let next { caret = Caret(path: next, offset: 0) }
    }

    // MARK: - Changes

    /// Makes a change that Undo takes back in one step. One that leaves all as it was, or that puts more
    /// parts in parts than a page can hold, isn't made.
    private mutating func change(_ change: (inout MathEditor) -> Void) -> Bool {
        var changed = self
        change(&changed)
        guard changed.formula.row.elementDepth <= MathFormula.maxElementDepth else { return false }
        guard changed.formula != formula else {
            let moved = changed.caret != caret
            caret = changed.caret
            return moved
        }
        changed.done = done + [Step(formula: formula, caret: caret)]
        changed.undone = []
        self = changed
        return true
    }

    public mutating func undo() {
        guard let step = done.popLast() else { return }
        undone.append(Step(formula: formula, caret: caret))
        (formula, caret) = (step.formula, step.caret)
    }

    public mutating func redo() {
        guard let step = undone.popLast() else { return }
        done.append(Step(formula: formula, caret: caret))
        (formula, caret) = (step.formula, step.caret)
    }

    /// Takes a formula that was written in another way, such as in the LaTeX field. The attributes of the
    /// one that is there stay.
    public mutating func replace(with new: MathFormula) {
        _ = change {
            $0.formula.row = new.row
            $0.caret = Caret(offset: new.row.count)
        }
    }

    /// Takes a formula that was written as MathML, with its attributes and its position.
    public mutating func replaceAll(with new: MathFormula) {
        _ = change {
            $0.formula = new
            $0.caret = Caret(offset: new.row.count)
        }
    }

    /// Puts the formula in the line of text or on a line of its own.
    public mutating func setIsBlock(_ isBlock: Bool) {
        _ = change { $0.formula.isBlock = isBlock }
    }

    /// Sets what a screen reader says in place of the formula. An empty text takes it off, and the reader
    /// reads the formula itself.
    public mutating func setLabel(_ label: String) {
        _ = change { $0.formula.label = label }
    }

    /// Puts parts in at the caret, such as those of a formula that was pasted.
    @discardableResult
    public mutating func insert(_ parts: [MathNode]) -> Bool {
        change { $0.put(parts) }
    }

    private mutating func put(_ parts: [MathNode]) {
        caret.isInWords = false
        row.insert(contentsOf: parts, at: caret.offset)
        caret.offset += parts.count
    }

    /// Puts in a part with empty places, and goes to the first one.
    /// - Parameter count: How many parts before the caret go in its first place.
    private mutating func put(_ node: MathNode, taking count: Int = 0) {
        caret.isInWords = false
        let start = caret.offset - count
        var node = node
        if count > 0 { node.setPlace(0, to: Array(row[start..<caret.offset])) }
        row.replaceSubrange(start..<caret.offset, with: [node])
        caret = node.places.firstIndex(where: \.isEmpty)
            .map { Caret(path: caret.path + [start, $0], offset: 0) } ?? Caret(path: caret.path, offset: start + 1)
    }

    /// Adds the part of a button.
    @discardableResult
    public mutating func insert(_ structure: Structure) -> Bool {
        change { editor in
            switch structure {
            case .fraction: editor.put(.fraction(top: [], bottom: []), taking: editor.partsOfTop)
            case .power: editor.script(isUpper: true)
            case .index: editor.script(isUpper: false)
            case .squareRoot: editor.put(.root([], degree: nil))
            case .root: editor.put(.root([], degree: []))
            case .sum: editor.put(.script(base: [.op("∑")], lower: [], upper: []))
            case .integral: editor.put(.script(base: [.op("∫")], lower: [], upper: []))
            case .parentheses: editor.put(.fence(open: "(", [], close: ")"))
            case .matrix: editor.put(.table(open: "(", columns: 2, cells: [[], [], [], []], close: ")"))
            case .cases: editor.put(.table(open: "{", columns: 2, cells: [[], [], [], []], close: ""))
            case .words: editor.caret.isInWords = true
            }
        }
    }

    /// Puts in what the owner typed.
    /// - Returns: `false` for a character that has no use in a formula.
    @discardableResult
    public mutating func type(_ character: Character) -> Bool {
        if caret.isInWords {
            return !character.isNewline && change { editor in
                if case .words(let words)? = editor.partBeforeCaret {
                    editor.row[editor.caret.offset - 1] = .words(words + String(character))
                } else {
                    editor.put([.words(String(character))])
                    editor.caret.isInWords = true
                }
            }
        }
        switch character {
        case "0"..."9", ".": return insert([.digit(character)])
        case "/": return insert(.fraction)
        case "^": return insert(.power)
        case "_": return insert(.index)
        case "√": return insert(.squareRoot)
        case "∑": return insert(.sum)
        case "∫": return insert(.integral)
        case " ": return move(.right)
        case "(", "[", "{", "|":
            if character == "|", let fence = fenceToEnd(with: "|") { return end(fence) }
            let open = String(character)
            return change { $0.put(.fence(open: open, [], close: MathSymbols.brackets[open] ?? "")) }
        case ")", "]", "}":
            guard let fence = fenceToEnd(with: nil) else { return insert([.op(character)]) }
            return change { editor in
                editor.formula.row.setBracket(String(character), at: fence[...])
                _ = editor.end(fence)
            }
        default: break
        }
        if let digit = MathSymbols.raisedDigits[character] { return change { $0.raise(.digit(digit)) } }
        if character == "'" || character == "′" { return change { $0.raise(.op("′")) } }
        if character.isLetter || MathSymbols.isLetter(String(character)) {
            return change { editor in
                editor.put([.letter(String(character))])
                editor.nameFunction()
            }
        }
        guard character != "\\", let op = Self.typed[character] ?? (MathSymbols.isOperator(character) ? character : nil) else { return false }
        if case .op(let before)? = partBeforeCaret, let both = Self.pairs[String([before, op])] {
            return change { $0.row[$0.caret.offset - 1] = .op(both) }
        }
        return insert([.op(op)])
    }

    /// What the keyboard's marks are in a formula.
    private static let typed: [Character: Character] = ["-": "\u{2212}", "*": "⋅"]
    /// Two marks that are typed for one that the keyboard doesn't have.
    private static let pairs: [String: Character] = [
        "<=": "≤", ">=": "≥", "!=": "≠", "=>": "⇒", "\u{2212}>": "→", "<\u{2212}": "←", "+\u{2212}": "±", "~=": "≈",
    ]

    /// The path of the brackets that the caret is right in, for the key that closes them.
    private func fenceToEnd(with close: String?) -> [Int]? {
        guard let parent, case .fence(_, _, let has) = parent.node, close == nil || has == close, caret.offset == row.count else { return nil }
        return Array(caret.path.dropLast())
    }

    private mutating func end(_ part: [Int]) -> Bool {
        caret = Caret(path: Array(part.dropLast()), offset: part[part.count - 1] + 1)
        return true
    }

    /// `sin` is a function, in upright letters, and not three variables. It can begin in the middle of other
    /// letters, as in `xsin`.
    private mutating func nameFunction() {
        var letters = "", start = caret.offset
        while start > 0, letters.count < 7 {
            switch row[start - 1] {
            case .letter(let letter): letters = letter + letters
            case .name(let name) where MathSymbols.functions.contains(name): letters = name + letters
            default: return
            }
            start -= 1
            guard letters.count > 2 || letters == "ln", MathSymbols.functions.contains(letters), letters != "hom" else { continue }
            row.replaceSubrange(start..<caret.offset, with: [.name(letters)])
            caret.offset = start + 1
        }
    }

    /// How many parts before the caret go on top of a new fraction: back to the last operator, so that
    /// `2x/3` is all of `2x` over 3.
    private var partsOfTop: Int {
        row[..<caret.offset].reversed().prefix { node in
            switch node {
            case .op, .space, .words: false
            case .script(let base, _, _): !(base.count == 1 && base[0].hasLimits)
            default: true
            }
        }.count
    }

    /// Adds an index or a power to what is before the caret.
    private mutating func script(isUpper: Bool) {
        // At the end of an index, `^` is for the same letter: `x_1^2`.
        if let (node, place) = parent, place > 0, caret.offset == row.count, case .script(let base, let lower, let upper) = node, (isUpper ? upper : lower) == nil {
            let outer = Array(caret.path.dropLast(2)), index = caret.path[outer.count]
            formula.row[at: outer[...]][index] = .script(base: base, lower: lower ?? [], upper: upper ?? [])
            caret = Caret(path: outer + [index, isUpper ? 2 : 1], offset: 0)
            return
        }
        guard let before = partBeforeCaret else { return put(emptyScript(isUpper)) }
        if case .script(let base, let lower, let upper) = before, (isUpper ? upper : lower) == nil {
            row[caret.offset - 1] = .script(base: base, lower: lower ?? [], upper: upper ?? [])
            caret = Caret(path: caret.path + [caret.offset - 1, isUpper ? 2 : 1], offset: 0)
            return
        }
        let count: Int = switch before {
        case .digit: row[..<caret.offset].reversed().prefix { [$0].isNumber }.count
        case .op: before.hasLimits ? 1 : 0
        case .space: 0
        default: 1
        }
        put(emptyScript(isUpper), taking: count)
    }

    /// Puts a part in the power of what is before the caret, and stays after it.
    private mutating func raise(_ part: MathNode) {
        if case .script(let base, let lower, let upper?)? = partBeforeCaret {
            row[caret.offset - 1] = .script(base: base, lower: lower, upper: upper + [part])
            return
        }
        script(isUpper: true)
        // With nothing to raise it on, the caret is in the empty base.
        if place == .base { leave(1) }
        put([part])
        leave(1)
    }

    private func emptyScript(_ isUpper: Bool) -> MathNode {
        .script(base: [], lower: isUpper ? nil : [], upper: isUpper ? [] : nil)
    }

    /// Backspace, or Delete with `isForward`. It goes into a part with something in it, so that no key takes
    /// a whole fraction away. At the start of a place, the part goes and what was in it stays.
    @discardableResult
    public mutating func delete(isForward: Bool = false) -> Bool {
        change { editor in
            if isForward {
                guard editor.caret.offset < editor.row.count else { return }
                if editor.row[editor.caret.offset].places.contains(where: { !$0.isEmpty }) { return editor.right() }
                editor.row.remove(at: editor.caret.offset)
                return editor.caret.isInWords = false
            }
            guard let node = editor.partBeforeCaret else { return editor.dissolve() }
            if node.places.contains(where: { !$0.isEmpty }) { return editor.left() }
            editor.row.remove(at: editor.caret.offset - 1)
            editor.caret.offset -= 1
            let wasInWords = editor.caret.isInWords
            editor.caret.isInWords = false
            switch node {
            case .words(let words) where words.count > 1:
                editor.put([.words(String(words.dropLast()))])
                editor.caret.isInWords = true
            case .words: editor.caret.isInWords = wasInWords
            case .name(let name) where name.allSatisfy { MathSymbols.isLetter(String($0)) }:
                editor.put(name.dropLast().map { .letter(String($0)) })
            default: break
            }
        }
    }

    private mutating func dissolve() {
        guard let (node, place) = parent else { return caret.isInWords = false }
        let outer = Array(caret.path.dropLast(2)), index = caret.path[outer.count]
        formula.row[at: outer[...]].replaceSubrange(index...index, with: node.places.flatMap(\.self))
        caret = Caret(path: outer, offset: index + node.places[..<place].reduce(0) { $0 + $1.count })
    }

    // MARK: - Tables

    /// The path of the closest table that the caret is in, and the cell.
    private var table: (path: [Int], cell: Int)? {
        var path = caret.path
        while let cell = path.popLast() {
            let index = path.removeLast()
            if case .table = formula.row[at: path[...]][index] { return (path + [index], cell) }
        }
        return nil
    }

    /// Adds a row or a column after the one with the caret, or takes that one away. The last one stays.
    @discardableResult
    public mutating func changeTable(_ change: TableChange) -> Bool {
        guard let (path, cell) = table, let index = path.last,
              case .table(let open, let columns, var cells, let close) = formula.row[at: path.dropLast()][index] else { return false }
        let rows = cells.count / columns, row = cell / columns, column = cell % columns
        var newColumns = columns, newCell = cell
        switch change {
        case .addRow:
            cells.insert(contentsOf: Array(repeating: [], count: columns), at: (row + 1) * columns)
            newCell = (row + 1) * columns
        case .addColumn:
            for row in (0..<rows).reversed() { cells.insert([], at: row * columns + column + 1) }
            newColumns += 1
            newCell = row * newColumns + column + 1
        case .removeRow:
            guard rows > 1 else { return false }
            cells.removeSubrange(row * columns..<(row + 1) * columns)
            newCell = min(row, rows - 2) * columns + column
        case .removeColumn:
            guard columns > 1 else { return false }
            for row in (0..<rows).reversed() { cells.remove(at: row * columns + column) }
            newColumns -= 1
            newCell = row * newColumns + min(column, newColumns - 1)
        }
        return self.change {
            $0.formula.row[at: path.dropLast()][index] = .table(open: open, columns: newColumns, cells: cells, close: close)
            $0.caret = Caret(path: path + [newCell], offset: cells[newCell].count)
        }
    }
}

/// A place in a part, for a sentence that says where the caret is.
public enum MathPlace: Equatable, Sendable {
    case top, bottom, root, degree, base, index, power, lowerLimit, upperLimit, accent, brackets
    case cell(row: Int, column: Int)
}

extension MathNode {
    /// What each of the ``places`` is.
    public var placeKinds: [MathPlace] {
        switch self {
        case .letter, .name, .digit, .op, .words, .space, .sealed: []
        case .fraction: [.top, .bottom]
        case .root(_, let degree): degree == nil ? [.root] : [.degree, .root]
        case .script(let base, let lower, let upper):
            [.base] + (lower == nil ? [] : [base.count == 1 && base[0].hasLimits ? .lowerLimit : .index])
                + (upper == nil ? [] : [base.count == 1 && base[0].hasLimits ? .upperLimit : .power])
        case .accent: [.accent]
        case .fence: [.brackets]
        case .table(_, let columns, let cells, _):
            cells.indices.map { .cell(row: $0 / max(columns, 1), column: $0 % max(columns, 1)) }
        }
    }

    /// The places that are above each other, from the top.
    fileprivate var placesFromTheTop: [Int] {
        switch self {
        case .fraction: [0, 1]
        case .root(_, _?): [0, 1]
        case .script(_, let lower, let upper):
            (upper == nil ? [] : [lower == nil ? 1 : 2]) + [0] + (lower == nil ? [] : [1])
        default: []
        }
    }

    fileprivate mutating func setPlace(_ index: Int, to row: [MathNode]) {
        var places = places
        places[index] = row
        switch self {
        case .letter, .name, .digit, .op, .words, .space, .sealed: break
        case .fraction: self = .fraction(top: places[0], bottom: places[1])
        case .root(_, let degree): self = .root(places[degree == nil ? 0 : 1], degree: degree == nil ? nil : places[0])
        case .script(_, let lower, let upper):
            self = .script(base: places[0], lower: lower == nil ? nil : places[1], upper: upper == nil ? nil : places[places.count - 1])
        case .accent(let mark, _): self = .accent(mark, over: places[0])
        case .fence(let open, _, let close): self = .fence(open: open, places[0], close: close)
        case .table(let open, let columns, _, let close): self = .table(open: open, columns: columns, cells: places, close: close)
        }
    }
}

extension [MathNode] {
    /// The place at `path` (``MathEditor/Caret/path``), or `nil` when there is none.
    fileprivate func place(at path: ArraySlice<Int>) -> [MathNode]? {
        guard let index = path.first else { return self }
        guard path.count > 1, indices.contains(index), self[index].places.indices.contains(path[path.startIndex + 1]) else { return nil }
        return self[index].places[path[path.startIndex + 1]].place(at: path.dropFirst(2))
    }

    fileprivate subscript(at path: ArraySlice<Int>) -> [MathNode] {
        get { place(at: path) ?? [] }
        set {
            guard let index = path.first else { return self = newValue }
            let place = path[path.startIndex + 1]
            var row = self[index].places[place]
            row[at: path.dropFirst(2)] = newValue
            self[index].setPlace(place, to: row)
        }
    }

    /// Gives the brackets at `path` another mark at the end, as in `[0, 1)`.
    fileprivate mutating func setBracket(_ close: String, at path: ArraySlice<Int>) {
        guard let index = path.last, case .fence(let open, let inside, _) = self[at: path.dropLast()][index] else { return }
        self[at: path.dropLast()][index] = .fence(open: open, inside, close: close)
    }
}
