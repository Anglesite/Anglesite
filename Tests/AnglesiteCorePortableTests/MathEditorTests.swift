import Testing
@testable import AnglesiteCore

/// The keys and the buttons of the Equation sheet. Each test types as an owner does, and reads the formula
/// as LaTeX.
struct MathEditorTests {
    private func editor(_ latex: String = "") throws -> MathEditor {
        MathEditor(try MathFormula(latex: latex, isBlock: false))
    }

    /// Types `keys`. `→ ← ↑ ↓ ⇥ ⌫` are keys too.
    private func typing(_ keys: String, in start: String = "") throws -> MathEditor {
        var editor = try editor(start)
        for key in keys {
            switch key {
            case "→": editor.move(.right)
            case "←": editor.move(.left)
            case "↑": editor.move(.up)
            case "↓": editor.move(.down)
            case "⇥": editor.move(.nextEmpty)
            case "⌫": editor.delete()
            default: editor.type(key)
            }
        }
        return editor
    }

    @Test(arguments: [
        ("x^2+1", "x^{2+1}"), ("x^2 +1", "x^2+1"), ("x_1^2", "x_1^2"), ("x^2_1", "x_1^2"), ("10^2", "10^2"),
        ("2x/3", "\\frac{2x}{3}"), ("1+2x/3 +1", "1+\\frac{2x}{3}+1"), ("/a↓b", "\\frac{a}{b}"), ("/a⇥b", "\\frac{a}{b}"),
        ("(a+b)/2", "\\frac{\\left(a+b\\right)}{2}"), ("|x|+1", "\\left|x\\right|+1"), ("[0,1)", "\\left[0,1\\right)"), ("a)", "a)"),
        ("a-b*c", "a-b\\cdot c"), ("a<=b", "a\\le b"), ("x->0", "x\\to 0"), ("f'", "f'"),
        ("sinx", "\\sin x"), ("arcsinx", "\\arcsin x"), ("sinh", "\\sinh"), ("xcos", "x\\cos"), ("x²+1", "x^2+1"), ("π", "\\pi"),
        ("x^2⌫", "x^{}"), ("x^2⌫⌫", "x"), ("x/2←⌫", "x2"), ("f''+1", "f''+1"), ("sin⌫", "si"), ("√x+1", "\\sqrt{x+1}"), ("∑n→m→x", "\\sum_n^mx"), ("12⌫", "1"), ("a+⌫b", "ab"),
    ]) func typed(keys: String, latex: String) throws {
        let editor = try typing(keys)
        #expect(try MathFormula(latex: latex, isBlock: false).row == editor.formula.row, "\(keys) gives \(editor.formula.latex ?? "no LaTeX")")
    }

    @Test func wordsTakeWhatIsTypedUntilAnotherKey() throws {
        var editor = try editor("x")
        editor.insert(.words)
        for character in " if y > 0" { editor.type(character) }
        #expect(editor.formula.row == [.letter("x"), .words(" if y > 0")])
        editor.delete()
        #expect(editor.formula.row == [.letter("x"), .words(" if y > ")])
        editor.move(.right)
        editor.type("y")
        #expect(editor.formula.row == [.letter("x"), .words(" if y > "), .letter("y")])
    }

    @Test func theCaretGoesThroughEachPlace() throws {
        var editor = try editor("\\sqrt[3]{\\frac{a}{b}}+x_1")
        editor.move(.start)
        var places: [MathPlace?] = []
        while editor.move(.right) { places.append(editor.place) }
        #expect(places == [.degree, .degree, .root, .top, .top, .bottom, .bottom, .root, nil, nil, .base, .base, .index, .index, nil])
        let forward = places.count
        var back = 0
        while editor.move(.left) { back += 1 }
        #expect(back == forward)
        #expect(editor.caret == .init(offset: 0))
    }

    @Test func aKeyTakesNoWholeFractionAway() throws {
        var editor = try editor("\\frac{a}{b}")
        editor.delete()
        #expect(editor.formula == (try self.editor("\\frac{a}{b}")).formula)
        #expect(editor.place == .bottom)
        editor.move(.start)
        editor.delete(isForward: true)
        #expect(editor.place == .top)
        editor.delete(isForward: true)
        #expect(editor.formula.latex == "\\frac{}{b}")
    }

    @Test func aSealedPartMovesAndGoesAsOneThing() throws {
        let source = "<math><mi>x</mi><menclose notation=\"box\"><mi>y</mi></menclose></math>"
        var editor = MathEditor(try #require(MathFormula(mathML: source)))
        editor.move(.left)
        #expect(editor.caret.offset == 1)
        editor.type("+")
        #expect(editor.formula.mathML.contains("<mo>+</mo><menclose notation=\"box\"><mi>y</mi></menclose>"))
        editor.delete(isForward: true)
        #expect(editor.formula.latex == "x+")
    }

    @Test func undoAndRedo() throws {
        var editor = try typing("x^2")
        editor.undo()
        #expect(editor.formula.latex == "x^{}" && editor.caret.path == [0, 1])
        editor.undo()
        editor.undo()
        #expect(editor.formula.row.isEmpty && !editor.canUndo)
        editor.redo()
        #expect(editor.formula.latex == "x" && editor.canRedo)
        editor.type("y")
        #expect(!editor.canRedo)
        editor.replace(with: editor.formula)
        editor.setIsBlock(false)
        editor.undo()
        #expect(editor.formula.latex == "x") // what changes nothing is no step
    }

    @Test func rowsAndColumns() throws {
        var editor = try editor("\\begin{pmatrix}a&b\\\\c&d\\end{pmatrix}")
        #expect(!editor.isInTable)
        let didChange = editor.changeTable(.addRow)
        #expect(!didChange)
        editor.move(.start)
        editor.move(.right)
        #expect(editor.place == .cell(row: 0, column: 0))
        editor.changeTable(.addColumn)
        #expect(editor.formula.latex == "\\begin{pmatrix}a &  & b \\\\ c &  & d\\end{pmatrix}")
        #expect(editor.place == .cell(row: 0, column: 1))
        editor.changeTable(.addRow)
        editor.type("e")
        editor.changeTable(.removeColumn)
        editor.move(.up)
        editor.changeTable(.removeRow)
        editor.changeTable(.removeRow)
        let tookLastRow = editor.changeTable(.removeRow)
        #expect(!tookLastRow)
        #expect(editor.formula.latex == "\\begin{pmatrix} & d\\end{pmatrix}")
    }

    @Test func upAndDownGoToTheClosestPlace() throws {
        var editor = try editor("\\frac{a}{x_1^2}")
        editor.click(path: [0, 1, 0, 1], isAfter: true)
        #expect(editor.place == .index)
        editor.move(.up)
        #expect(editor.place == .base)
        editor.move(.up)
        #expect(editor.place == .power)
        editor.move(.up)
        #expect(editor.place == .top)
        let moved = editor.move(.up)
        #expect(!moved)
    }

    @Test func aClickFindsThePart() throws {
        var editor = try editor("a+\\frac{b}{c}")
        editor.click(path: [2, 1, 0], isAfter: false)
        #expect(editor.caret == .init(path: [2, 1], offset: 0))
        editor.click(path: [1], isAfter: true)
        #expect(editor.caret == .init(offset: 2))
        let caret = editor.caret
        for path in [[9], [2, 5, 0], [2, 1, 7], [0, 0]] { editor.click(path: path, isAfter: true) }
        #expect(editor.caret == caret) // an old drawing
    }

    @Test func theDrawingHasThePathOfEachPart() throws {
        let editor = try typing("x^")
        #expect(editor.markup == "<math><mrow data-path=\"\"><msup data-path=\"0\"><mrow data-path=\"0.0\"><mi data-path=\"0.0.0\">x</mi></mrow><mrow data-path=\"0.1\"><mi class=\"empty\">\u{25A1}</mi></mrow></msup></mrow></math>")
        #expect(editor.formula.emptyPlaces == 1)
    }

    @Test func partsInPartsHaveALimit() throws {
        var editor = try editor()
        while editor.insert(.squareRoot) {}
        #expect(MathFormula(mathML: editor.formula.mathML) != nil)
        #expect(editor.place == .root)
    }

    @Test func theLabelIsText() throws {
        var formula = try #require(MathFormula(mathML: "<math id=a aria-label='5 &lt; \"x\" {y}'><mi>x</mi></math>"))
        #expect(formula.label == "5 < \"x\" {y}")
        formula.label = " a \"b\" {c} & d "
        #expect(formula.attributes == ["id=a", "aria-label=\"a &quot;b&quot; &#123;c&#125; &amp; d\""])
        #expect(MathFormula(mathML: formula.mathML)?.label == "a \"b\" {c} & d")
        formula.label = ""
        #expect(formula.attributes == ["id=a"])
    }
}
