import AnglesiteCore
import AppKit
import SwiftUI

/// Insert ▸ Equation… (menu-bar spec §2.4): the owner builds a formula with keys and buttons, or types it in
/// LaTeX, and the page gets MathML.
@MainActor @Observable
final class EquationSheetModel {
    private(set) var editor: MathEditor
    private let original: MathFormula
    /// Whether the sheet adds a formula, and doesn't change one.
    var isNew: Bool { original.row.isEmpty }
    /// What is in the LaTeX field. It can be something that isn't LaTeX yet.
    private(set) var latex: String
    private(set) var latexProblem: String?
    /// What is in the MathML field.
    private(set) var mathML: String
    private(set) var mathMLProblem: String?
    /// Called once, with the new `<math>` element, or with `nil` for Cancel and when nothing changed.
    @ObservationIgnored private var onFinish: ((String?) -> Void)?

    /// - Parameters:
    ///   - formula: The formula to change, or one with no parts for a new one.
    ///   - onFinish: Gets the new `<math>` element, or `nil` when the page stays as it is.
    init(_ formula: MathFormula, onFinish: @escaping (String?) -> Void) {
        editor = MathEditor(formula)
        original = formula
        latex = formula.latex ?? ""
        mathML = formula.mathML
        self.onFinish = onFinish
    }

    // MARK: - Changes

    /// Makes a change with a key or a button, and shows it in the two fields.
    @discardableResult
    private func edit(isAnnounced: Bool = true, _ change: (inout MathEditor) -> Bool) -> Bool {
        let before = editor
        let isChanged = change(&editor)
        guard editor != before else { return isChanged }
        if editor.formula != before.formula {
            (latex, latexProblem) = (editor.formula.latex ?? "", nil)
            (mathML, mathMLProblem) = (editor.formula.mathML, nil)
        }
        if isAnnounced { AccessibilityNotification.Announcement(announcement(after: before)).post() }
        return isChanged
    }

    @discardableResult func move(_ move: MathEditor.Move) -> Bool { edit { $0.move(move) } }
    func click(path: [Int], isAfter: Bool) { edit { $0.click(path: path, isAfter: isAfter); return true } }
    func insert(_ structure: MathEditor.Structure) { edit { $0.insert(structure) } }
    func changeTable(_ change: MathEditor.TableChange) { edit { $0.changeTable(change) } }
    func delete(isForward: Bool = false) { edit { $0.delete(isForward: isForward) } }
    func undo() { edit { $0.undo(); return true } }
    func redo() { edit { $0.redo(); return true } }

    /// Puts in what was typed. Returns `false` when none of it has a use in a formula.
    func type(_ text: String) -> Bool {
        edit { editor in text.reduce(false) { editor.type($1) || $0 } }
    }

    /// Puts in a copied formula. Returns `false` when what was copied isn't one.
    func paste(html: String?, text: String) -> Bool {
        do {
            let pasted = try MathFormula.pasted(html: html, text: text)
            return edit { $0.insert(pasted.row) }
        } catch {
            latexProblem = Self.text(for: error)
            return false
        }
    }

    func typeLatex(_ text: String) {
        guard text != latex else { return }
        latex = text
        do {
            editor.replace(with: try MathFormula(latex: text, isBlock: editor.formula.isBlock))
            latexProblem = nil
            (mathML, mathMLProblem) = (editor.formula.mathML, nil)
        } catch {
            latexProblem = Self.text(for: error)
        }
    }

    func typeMathML(_ text: String) {
        guard text != mathML else { return }
        mathML = text
        guard let formula = MathFormula(typedMathML: text) else {
            mathMLProblem = String(localized: "This isn’t one complete <math> element with only MathML in it.")
            return
        }
        mathMLProblem = nil
        editor.replaceAll(with: formula)
        (latex, latexProblem) = (formula.latex ?? "", nil)
    }

    var isBlock: Bool {
        get { editor.formula.isBlock }
        set { edit(isAnnounced: false) { $0.setIsBlock(newValue); return true } }
    }

    /// What a screen reader says in place of the formula.
    var label: String {
        get { editor.formula.label }
        set { if newValue != label { edit(isAnnounced: false) { $0.setLabel(newValue); return true } } }
    }

    // MARK: - The end

    /// Whether the formula can go in the page.
    var isComplete: Bool {
        !editor.formula.row.isEmpty && editor.formula.emptyPlaces == 0 && latexProblem == nil && mathMLProblem == nil
    }

    /// Insert or Update. Returns `false` while something is missing.
    @discardableResult
    func finish() -> Bool {
        guard isComplete else { return false }
        // With no change, the page keeps the source as its author wrote it.
        end(with: editor.formula == original ? nil : editor.formula.mathML)
        return true
    }

    func cancel() { end(with: nil) }

    private func end(with result: String?) {
        // Return can come from the formula and from the default button.
        let onFinish = onFinish
        self.onFinish = nil
        onFinish?(result)
    }

    // MARK: - Words

    /// Where the caret is, and what is left to fill in.
    var caretText: String {
        let empty = editor.formula.emptyPlaces
        let place = editor.place.map(Self.text(for:)) ?? String(localized: "In the equation", comment: "Equation sheet: where the caret is, when it isn't in a part such as a fraction.")
        return empty == 0 ? place : String(localized: "\(place). Places to fill in: \(empty)", comment: "Equation sheet: where the caret is, such as “Top of the fraction”, and how many places are still empty.")
    }

    /// What VoiceOver says after a key: the part before the caret, and the place when it is another one.
    private func announcement(after before: MathEditor) -> String {
        let part = editor.partBeforeCaret.map(Self.text(for:)) ?? String(localized: "Empty", comment: "Equation sheet, VoiceOver: nothing is before the caret.")
        return editor.place == before.place && editor.caret.path == before.caret.path ? part : "\(caretText). \(part)"
    }

    static func text(for place: MathPlace) -> String {
        switch place {
        case .top: String(localized: "Top of the fraction")
        case .bottom: String(localized: "Bottom of the fraction")
        case .root: String(localized: "Inside the root")
        case .degree: String(localized: "Degree of the root")
        case .base: String(localized: "Base", comment: "Equation sheet: the part that has a power or an index on it, such as the x of x².")
        case .index: String(localized: "Index", comment: "Equation sheet: the small part below and after a letter, such as the 1 of x₁.")
        case .power: String(localized: "Power", comment: "Equation sheet: the small part above and after a letter, such as the 2 of x².")
        case .lowerLimit: String(localized: "Lower limit")
        case .upperLimit: String(localized: "Upper limit")
        case .accent: String(localized: "Below the accent")
        case .brackets: String(localized: "Inside the brackets")
        case .cell(let row, let column): String(localized: "Row \(row + 1), column \(column + 1)")
        }
    }

    static func text(for part: MathNode) -> String {
        switch part {
        case .letter(let text), .name(let text), .words(let text): text
        case .digit(let digit): String(digit)
        case .op(let op): String(op)
        case .space: String(localized: "Space", comment: "Equation sheet, VoiceOver: a space in the equation.")
        case .fraction: String(localized: "Fraction")
        case .root: String(localized: "Root", comment: "Equation sheet: a square root or another root.")
        case .script(let base, _, _): base.map(text(for:)).joined(separator: " ")
        case .accent(_, let body): body.map(text(for:)).joined(separator: " ")
        case .fence: String(localized: "Brackets")
        case .table: String(localized: "Matrix")
        case .sealed: String(localized: "A part that can’t be changed here")
        }
    }

    static func text(for problem: MathLaTeXProblem) -> String {
        switch problem {
        case .unknownCommand(let name): String(localized: "Anglesite doesn’t know \(name).", comment: "Equation sheet: the value is a LaTeX command, such as \\foo.")
        case .unknownEnvironment(let name): String(localized: "Anglesite doesn’t know the environment \(name).", comment: "Equation sheet: the value is the name in LaTeX's \\begin{…}.")
        case .missing(let what): String(localized: "Something is missing: \(what)", comment: "Equation sheet: the value is a mark that LaTeX needs, such as }.")
        case .incomplete: String(localized: "The LaTeX isn’t complete yet.")
        case .misplaced(let what): String(localized: "\(what) can’t be here.", comment: "Equation sheet: the value is a mark in the LaTeX, such as &.")
        case .tooDeep: String(localized: "This has too many parts inside each other.")
        }
    }
}

struct EquationSheet: View {
    @Bindable var model: EquationSheetModel
    @State private var showsMathML = false

    private static let symbols: [Character] = Array("×÷±⋅≤≥≠≈→∞πθαβγλμσΔΣΩ∂∇∈∪∩∀∃ℝ°")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            tools
            EquationCanvas(model: model)
                .frame(minHeight: 130, maxHeight: .infinity)
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
            HStack {
                Text(model.caretText)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true) // the equation says it
                Spacer()
                Button("Undo", systemImage: "arrow.uturn.backward", action: model.undo)
                    .disabled(!model.editor.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward", action: model.redo)
                    .disabled(!model.editor.canRedo)
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            fields
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                Button(model.isNew ? LocalizedStringKey("Insert") : LocalizedStringKey("Update")) { model.finish() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.isComplete)
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 600, minHeight: 440)
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(MathEditor.Structure.allCases, id: \.self) { structure in
                    Button { model.insert(structure) } label: { Self.icon(of: structure) }
                        .help(Self.name(of: structure))
                        .accessibilityLabel(Self.name(of: structure))
                }
                Menu("Rows and Columns", systemImage: "tablecells") {
                    Button("Add a Row") { model.changeTable(.addRow) }
                    Button("Add a Column") { model.changeTable(.addColumn) }
                    Divider()
                    Button("Remove the Row") { model.changeTable(.removeRow) }
                    Button("Remove the Column") { model.changeTable(.removeColumn) }
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .disabled(!model.editor.isInTable)
                .help("Rows and Columns")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 30), spacing: 4)], spacing: 4) {
                ForEach(Self.symbols, id: \.self) { symbol in
                    Button { _ = model.type(String(symbol)) } label: {
                        Text(verbatim: String(symbol)).frame(maxWidth: .infinity)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Symbols")
        }
    }

    private var fields: some View {
        Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 8) {
            GridRow {
                Text("LaTeX")
                VStack(alignment: .leading, spacing: 4) {
                    TextField(
                        "LaTeX", text: Binding(get: { model.latex }, set: model.typeLatex),
                        prompt: model.editor.formula.hasSealedPart ? Text("LaTeX can’t say all of this equation") : Text(verbatim: "\\frac{a}{b}"))
                        .labelsHidden()
                        .font(.body.monospaced())
                        .autocorrectionDisabled()
                        .disabled(model.editor.formula.hasSealedPart)
                    problem(model.latexProblem)
                }
            }
            GridRow {
                Text("Position")
                Picker("Position", selection: $model.isBlock) {
                    Text("On its own line").tag(true)
                    Text("In the line of text").tag(false)
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
            }
            GridRow {
                Text("Description")
                TextField("Description", text: $model.label, prompt: Text("Optional"))
                    .labelsHidden()
                    .help("What a screen reader says in place of the equation. With no description, it reads the equation itself.")
            }
            GridRow {
                DisclosureGroup("MathML", isExpanded: $showsMathML) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: Binding(get: { model.mathML }, set: model.typeMathML))
                            .font(.callout.monospaced())
                            .autocorrectionDisabled()
                            .frame(height: 90)
                            .accessibilityLabel("MathML")
                        problem(model.mathMLProblem)
                    }
                }
                .gridCellColumns(2)
            }
        }
    }

    @ViewBuilder
    private func problem(_ text: String?) -> some View {
        if let text { StatusLabel(text, tone: .danger).font(.callout) }
    }

    private static func name(of structure: MathEditor.Structure) -> String {
        switch structure {
        case .fraction: String(localized: "Fraction")
        case .power: String(localized: "Power", comment: "Equation sheet: the small part above and after a letter, such as the 2 of x².")
        case .index: String(localized: "Index", comment: "Equation sheet: the small part below and after a letter, such as the 1 of x₁.")
        case .squareRoot: String(localized: "Square Root")
        case .root: String(localized: "Root with a Degree")
        case .sum: String(localized: "Sum", comment: "Equation sheet: the sign ∑ with its limits.")
        case .integral: String(localized: "Integral")
        case .parentheses: String(localized: "Brackets")
        case .matrix: String(localized: "Matrix")
        case .cases: String(localized: "Cases", comment: "Equation sheet: a large brace with a choice in each row, as in the definition of a function.")
        case .words: String(localized: "Words", comment: "Equation sheet: ordinary words in the equation, such as “if”.")
        }
    }

    @ViewBuilder
    private static func icon(of structure: MathEditor.Structure) -> some View {
        switch structure {
        case .fraction: text("a⁄b")
        case .power: text("xᵃ")
        case .index: text("xₐ")
        case .squareRoot: Image(systemName: "x.squareroot")
        case .root: text("ⁿ√x")
        case .sum: text("∑")
        case .integral: text("∫")
        case .parentheses: text("( )")
        case .matrix: text("[⁝⁝]")
        case .cases: text("{⁝")
        case .words: text("Abc")
        }
    }

    private static func text(_ text: String) -> some View {
        Text(verbatim: text).frame(minWidth: 18)
    }
}

/// Shows the sheet on the page's window.
@MainActor
enum EquationSheetPresenter {
    /// Asks for a formula.
    /// - Parameters:
    ///   - source: The `<math>` element to change, or `nil` for a new one.
    ///   - isBlock: Whether a new one starts on a line of its own.
    ///   - window: The window that the sheet is for.
    /// - Returns: The new `<math>` element, or `nil` when the owner cancels.
    static func ask(_ source: String?, isBlock: Bool, over window: NSWindow) async -> String? {
        guard let formula = source.map(MathFormula.init(editing:)) ?? MathFormula(row: [], isBlock: isBlock) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "This equation can’t be changed here")
            alert.informativeText = String(localized: "Its MathML has a comment or something else that Anglesite would lose. You can change it in the page’s code, or delete it and add a new one.")
            _ = await alert.beginSheetModal(for: window)
            return nil
        }
        var sheet: NSWindow?
        let result = await withCheckedContinuation { continuation in
            let model = EquationSheetModel(formula) { continuation.resume(returning: $0) }
            let new = NSWindow(contentViewController: NSHostingController(rootView: EquationSheet(model: model)))
            new.styleMask.insert(.resizable)
            new.title = String(localized: "Equation")
            sheet = new
            window.beginSheet(new)
        }
        if let sheet { window.endSheet(sheet) }
        return result
    }
}
