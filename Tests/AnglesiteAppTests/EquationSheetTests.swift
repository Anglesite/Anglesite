import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteAppCore

@Suite("The Equation sheet")
@MainActor
struct EquationSheetTests {
    /// What the sheet gave at its end. An empty list while it is open.
    private final class Results {
        var all: [String?] = []
    }

    private func sheet(_ latex: String = "", results: Results = Results()) throws -> EquationSheetModel {
        EquationSheetModel(try MathFormula(latex: latex, isBlock: false)) { results.all.append($0) }
    }

    @Test("a formula that was typed goes to the page one time, as MathML")
    func typeAndInsert() throws {
        let results = Results()
        let model = try sheet(results: results)
        #expect(model.isNew && !model.isComplete)
        #expect(!model.finish())
        #expect(model.type("x^"))
        #expect(model.latex == "x^{}" && !model.isComplete)
        #expect(model.caretText == "Power. Places to fill in: 1")
        #expect(model.type("2"))
        #expect(model.latex == "x^2" && model.mathML.contains("<msup><mi>x</mi><mn>2</mn></msup>"))
        #expect(model.finish())
        model.finish()
        model.cancel()
        #expect(results.all == [model.mathML])
    }

    @Test("Cancel gives nothing")
    func cancel() throws {
        let results = Results()
        let model = try sheet("x", results: results)
        #expect(!model.isNew)
        model.cancel()
        #expect(results.all == [nil])
        // Update with no change doesn't write the author's source again.
        let same = Results()
        #expect(try sheet("x", results: same).finish())
        #expect(same.all == [nil])
    }

    @Test("the LaTeX field changes the formula, and keeps what was typed while it isn't LaTeX yet")
    func latexField() throws {
        let model = try sheet("x")
        model.typeLatex("\\frac{a}{b")
        #expect(model.latexProblem != nil && !model.isComplete)
        #expect(model.latex == "\\frac{a}{b" && model.editor.formula.latex == "x")
        model.typeLatex("\\frac{a}{b}")
        #expect(model.latexProblem == nil && model.isComplete)
        #expect(model.mathML.contains("<mfrac>"))
        model.typeLatex("\\foo")
        #expect(model.latexProblem?.contains("\\foo") == true)
        // A key in the formula makes the field say what the formula is.
        model.move(.end)
        #expect(model.type("+"))
        #expect(model.latex == "\\frac{a}{b}+" && model.latexProblem == nil)
    }

    @Test("the MathML field takes only MathML, with its position and its description")
    func mathMLField() throws {
        let model = try sheet("x")
        model.typeMathML("<math><mtext><img src=x></mtext></math>")
        #expect(model.mathMLProblem != nil && !model.isComplete)
        model.typeMathML("<math display=\"block\" aria-label=\"y\"><mi>y</mi></math>")
        #expect(model.mathMLProblem == nil && model.latex == "y" && model.isBlock && model.label == "y")
        model.isBlock = false
        model.label = ""
        #expect(model.mathML == "<math><semantics><mrow><mi>y</mi></mrow><annotation encoding=\"application/x-tex\">y</annotation></semantics></math>")
        model.undo()
        #expect(model.label == "y")
    }

    @Test("a paste puts a formula in at the caret, and says what isn't right in other text")
    func paste() throws {
        let model = try sheet("x")
        #expect(model.paste(html: nil, text: "$+1$"))
        #expect(model.latex == "x+1")
        #expect(!model.paste(html: nil, text: "a & b"))
        #expect(model.latexProblem != nil)
    }

    @Test("each place and each problem has words")
    func words() {
        let places: [MathPlace] = [.top, .bottom, .root, .degree, .base, .index, .power, .lowerLimit, .upperLimit, .accent, .brackets, .cell(row: 0, column: 1)]
        #expect(Set(places.map(EquationSheetModel.text(for:))).count == places.count)
        #expect(EquationSheetModel.text(for: .cell(row: 0, column: 1)).contains("2"))
        let problems: [MathLaTeXProblem] = [.unknownCommand("\\a"), .unknownEnvironment("a"), .missing("}"), .incomplete, .misplaced("&"), .tooDeep]
        #expect(Set(problems.map(EquationSheetModel.text(for:))).count == problems.count)
    }
}
