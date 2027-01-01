// A formula in MathML and in LaTeX: what is read from each comes back the same.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Formulas in MathML and LaTeX")
struct MathFormulaTests {
    private func latex(_ text: String) throws -> MathFormula { try MathFormula(latex: text, isBlock: false) }

    /// The MathML without what is around it and without the LaTeX copy.
    private func body(_ formula: MathFormula) -> String {
        let source = formula.mathML.replacing(#/<\/?(?:math|semantics)[^>]*>|<annotation.*<\/annotation>/#, with: "")
        return String(source.dropFirst("<mrow>".count).dropLast("</mrow>".count))
    }

    @Test("LaTeX comes back as it was typed, and its MathML reads as the same formula", arguments: [
        #"x=\frac{-b\pm\sqrt{b^2-4ac}}{2a}"#,
        #"\sum_{n=1}^{\infty}\frac{1}{n^2}=\frac{\pi^2}{6}"#,
        #"\int_0^1x^2\,dx"#,
        #"\begin{pmatrix}1 & 0 \\ 0 & 1\end{pmatrix}"#,
        #"f(x)=\begin{cases}x & x>0 \\ 0 & \text{if not}\end{cases}"#,
        #"\text{hydration}=\frac{\text{water}}{\text{flour}}\times100\%"#,
        #"\sqrt[3]{27}=3.14"#,
        #"\left(a+b\right)^2=a^2+2ab+b^2"#,
        #"\hat{x}+\vec{v}\cdot\bar{y}"#,
        #"\lim_{x\to0}\frac{\sin x}{x}=1"#,
        #"\alpha\beta x\in\mathbb{R}"#,
        #"{x^2}^3"#,
        #"e^{i\pi}+1=0"#,
        #"\left\{a\right\}"#,
        #"\left.y\right|"#,
        #"(a)+(b)"#,
        #"1{,}000"#,
        #"f'=0"#,
        #"a*b_1''+\prime"#,
        #"5\,\mathrm{kg}\cdot\mathrm{m}"#,
        #"\left\langle\psi\right\rangle"#,
        #"\text{50\% of \{it\}}"#,
        #"\hspace{1.5em}x\quad y"#,
        #"\frac{}{2}"#,
        #"A\backslash B"#,
        #"\mathbf{v}\in\mathcal{L}"#,
        #"\left\lfloor x\right\rfloor"#,
        #"\sqrt[{\left[2\right]}]{x}"#,
        "(a+b)^2",
        "(a+b)^2=c",
        #"\frac{(x+1)^2}{2}"#,
        "(a,b)",
        "|x|",
        "|x|^2",
        #"\frac{|x|}{\left|x\right|}"#,
        #"\sqrt{\left(a,b\right)}"#,
        #"\left|\psi\right\rangle"#,
        #"\left\langle\phi|\psi\right\rangle"#,
        #"x\in\left]0,1\right["#,
        #"\left[0,1\right)\cup[2,3)"#,
        #"\left(a]\right)"#,
        "10^2+3.14_1",
        "5{0}^2",
        #"\mathrm{H}_2\mathrm{O}"#,
        #"\operatorname*{arg\,max}_x"#,
        #"\operatorname{log10}"#,
    ])
    func roundTrip(_ text: String) throws {
        let formula = try latex(text)
        #expect(formula.latex == text)
        let read = try #require(MathFormula(mathML: formula.mathML))
        #expect(read == formula)
        #expect(read.mathML == formula.mathML)
    }

    @Test("A formula is written as one line, with its LaTeX beside it")
    func saved() throws {
        #expect(try MathFormula(latex: #"\frac{w}{f}"#, isBlock: false).mathML == """
            <math><semantics><mrow><mfrac><mi>w</mi><mi>f</mi></mfrac></mrow><annotation encoding="application/x-tex">\
            \\frac&#123;w&#125;&#123;f&#125;</annotation></semantics></math>
            """)
        #expect(try MathFormula(latex: "x<2", isBlock: true).mathML == """
            <math display="block"><semantics><mrow><mi>x</mi><mo>&lt;</mo><mn>2</mn></mrow><annotation encoding="application/x-tex">\
            x&lt;2</annotation></semantics></math>
            """)
    }

    @Test("Each part is the element that MathML has for it", arguments: [
        ("-1", "<mo>\u{2212}</mo><mn>1</mn>"),
        ("3.14", "<mn>3.14</mn>"),
        (#"\sin x"#, #"<mi>sin</mi><mo>&#x2061;</mo><mspace width="0.17em"></mspace><mi>x</mi>"#),
        (#"\sin(x)"#, "<mi>sin</mi><mo>&#x2061;</mo><mo>(</mo><mi>x</mi><mo>)</mo>"),
        (#"\max=2"#, "<mi>max</mi><mo>=</mo><mn>2</mn>"),
        (#"\mathrm{m}"#, #"<mi mathvariant="normal">m</mi>"#),
        (#"\text{ or }"#, "<mtext>&nbsp;or&nbsp;</mtext>"),
        (#"\sum_i"#, "<munder><mo>∑</mo><mi>i</mi></munder>"),
        (#"\int_0^1"#, "<msubsup><mo>∫</mo><mn>0</mn><mn>1</mn></msubsup>"),
        ("10^2", "<msup><mn>10</mn><mn>2</mn></msup>"),
        (#"\operatorname*{argmax}_x"#, "<munder><mi>argmax</mi><mi>x</mi></munder>"),
        (#"\frac{\left(a\right)}{(a)}"#, "<mfrac><mrow><mrow><mo>(</mo><mi>a</mi><mo>)</mo></mrow></mrow><mrow><mo>(</mo><mi>a</mi><mo>)</mo></mrow></mfrac>"),
        (#"\begin{matrix}a&b\\c\end{matrix}"#, "<mtable><mtr><mtd><mi>a</mi></mtd><mtd><mi>b</mi></mtd></mtr><mtr><mtd><mi>c</mi></mtd><mtd></mtd></mtr></mtable>"),
    ])
    func elements(_ text: String, _ markup: String) throws {
        #expect(body(try latex(text)) == markup)
    }

    @Test("LaTeX that other programs write gives the same formula", arguments: [
        (#"$x^2$"#, "x^2"), (#"\[ x ^ {2} \]"#, "x^2"), ("$$x$$", "x"), ("x % a note\n+1", "x+1"),
        (#"\dfrac12"#, #"\frac{1}{2}"#), (#"\leq\geq\neq"#, #"\le\ge\ne"#), (#"\bigl(a\bigr)"#, "(a)"), ("x_1^2", "x_1^2"), ("x^2_1", "x_1^2"),
        (#"f^{\prime\prime}"#, "f''"), (#"f'^2"#, #"f^{\prime2}"#), (#"\begin{bmatrix}1\\2\\\end{bmatrix}"#, #"\begin{bmatrix}1 \\ 2\end{bmatrix}"#), ("{a+b}", "a+b"),
        ("x % a note\r\n+1", "x+1"), ("x²+y¹⁰", "x^2+y^{10}"), (#"\mathrm{H_2O}"#, #"\mathrm{H}_2\mathrm{O}"#), (#"\operatorname{arg\,max}"#, #"\operatorname*{arg\,max}"#),
        (#"\text{a\;b}"#, #"\text{a b}"#), (#"\begin{matrix}a\\[4pt]b\\ [c]\end{matrix}"#, #"\begin{matrix}a \\ b \\ [c]\end{matrix}"#),
    ])
    func otherLaTeX(_ text: String, _ wanted: String) throws {
        #expect(try latex(text).latex == wanted)
    }

    @Test("LaTeX that isn't right says what is wrong", arguments: [
        (#"\foo"#, .unknownCommand(#"\foo"#)), (#"\frac{1}"#, .incomplete), ("x^", .incomplete), ("{a", .missing("}")),
        (#"\left(a"#, .missing(#"\right"#)), ("a}", .misplaced("}")), ("a&b", .misplaced("&")), ("x^1^2", .misplaced("^")),
        (#"\begin{align}a\end{align}"#, .unknownEnvironment("align")), (#"\begin{matrix}a"#, .missing(#"\end{matrix}"#)),
        (#"\left a\right)"#, .misplaced("a")), (#"\right)"#, .misplaced(#"\right"#)), (#"\"#, .misplaced(#"\"#)),
        (String(repeating: "{", count: 5000), .tooDeep), (String(repeating: #"\sqrt"#, count: 5000), .tooDeep),
        (String(repeating: #"\left("#, count: 5000), .tooDeep), (String(repeating: #"\begin{pmatrix}"#, count: 5000), .tooDeep),
        (String(repeating: #"\begin{pmatrix}"#, count: 30) + "x" + String(repeating: #"\end{pmatrix}"#, count: 30), .tooDeep),
        ("a@b", .misplaced("@")), ("½", .misplaced("½")), (#"\text{a_b}"#, .misplaced("_")), (#"\operatorname*{foo}"#, .unknownCommand(#"\operatorname*{foo}"#)),
    ] as [(String, MathLaTeXProblem)])
    func problems(_ text: String, _ problem: MathLaTeXProblem) {
        #expect(throws: problem) { try latex(text) }
    }

    @Test("What the editor doesn't know stays exactly as it is in the file", arguments: [
        "<mmultiscripts><mi>C</mi><mprescripts/><mn>6</mn><mn>14</mn></mmultiscripts>",
        #"<mi style='color: red' >x</mi>"#,
        #"<mfrac linethickness="0"><mi>n</mi><mi>k</mi></mfrac>"#,
        "<mi>&Hfr;</mi>",
        "<mfrac><mi>a</mi></mfrac>",
        "<menclose notation=circle><mi>x</mi></menclose>",
        "<munder><mi>x</mi><mi>y</mi></munder>",
        "<mo>∂</mo>",
        "<mo>:=</mo>",
        "<mi>{name}</mi>",
        "<mtext>{label}</mtext>",
        "<mrow>loose<mi>x</mi></mrow>",
        "<mtable><mtr><mtd><mi>a</mi></mtd><mtd></mtd></mtr><mtr><mtd></mtd></mtr></mtable>",
    ])
    func sealed(_ part: String) throws {
        let source = "<math><mfrac><mn>1</mn>\(part)</mfrac><mo>=</mo>\(part)</math>"
        var formula = try #require(MathFormula(mathML: source))
        #expect(formula.row.count == 3)
        #expect(formula.row.last == .sealed(part))
        #expect(formula.latex == nil)
        formula.row.removeLast()
        #expect(formula.mathML == "<math><mrow><mfrac><mn>1</mn>\(part)</mfrac><mo>=</mo></mrow></math>")
    }

    @Test("MathML by hand or from another program is read")
    func otherMathML() throws {
        let pretty = """
            <math xmlns="http://www.w3.org/1998/Math/MathML" id="eq1" display="block">
              <mi>sin</mi> <mo>&ApplyFunction;</mo>
              <mrow><mo>(</mo> <mi> &theta; </mi> <mo>)</mo></mrow>
              <mo>-</mo>
              <msqrt><mn>2</mn><mo>&InvisibleTimes;</mo><mi>x</mi></msqrt>
            </math>
            """
        let formula = try #require(MathFormula(mathML: pretty))
        #expect(formula.isBlock)
        #expect(formula.attributes == [#"xmlns="http://www.w3.org/1998/Math/MathML""#, #"id="eq1""#])
        #expect(formula.row == [
            .name("sin"), .fence(open: "(", [.letter("θ")], close: ")"), .op("\u{2212}"),
            .root([.digit("2"), .op("\u{2062}"), .letter("x")], degree: nil),
        ])
        #expect(formula.mathML.hasPrefix(#"<math display="block" xmlns="http://www.w3.org/1998/Math/MathML" id="eq1"><semantics>"#))
    }

    @Test("The deepest formula that can be typed can be read again", arguments: [#"\sqrt{"#, #"\left("#, "x^{", #"\begin{pmatrix}"#])
    func deepest(_ start: String) throws {
        let end = [#"\left("#: #"\right)"#, #"\begin{pmatrix}"#: #"\end{pmatrix}"#][start] ?? "}"
        var deepest: MathFormula?
        for count in 1...60 {
            guard let formula = try? latex(String(repeating: start, count: count) + "x" + String(repeating: end, count: count)) else { break }
            deepest = formula
        }
        let formula = try #require(deepest)
        #expect(MathFormula(mathML: formula.mathML) == formula)
    }

    @Test("A description of the formula that it was goes with the old formula, but the author's own label stays")
    func descriptions() throws {
        let formula = try #require(MathFormula(mathML: #"<math alttext="{x}" aria-label="Area"><mi>x</mi></math>"#))
        #expect(formula.attributes == [#"aria-label="Area""#])
    }

    @Test("The MathML counts, and not an annotation that says something else")
    func annotation() throws {
        let formula = try #require(MathFormula(mathML: """
            <math><semantics><mi>x</mi><annotation encoding="application/x-tex">y</annotation></semantics></math>
            """))
        #expect(formula.latex == "x")
    }

    @Test("A source that isn't one complete formula can't be edited", arguments: [
        "", "x", "<mi>x</mi>", "<math><mi>x</math>", "<math><mi>x</mi>", "<math><mi>x</mi></math> and", "<math><!-- note --><mi>x</mi></math>",
        "<math>x</math>", "<math class=\"a><mi>x</mi></math>", "<math><Part /></math", "<math {...rest}><mi>x</mi></math>",
        "<math>" + String(repeating: "<mrow>", count: 5000) + String(repeating: "</mrow>", count: 5000) + "</math>",
    ])
    func notAFormula(_ source: String) {
        #expect(MathFormula(mathML: source) == nil)
    }

    @Test("Empty places are counted at each depth")
    func emptyPlaces() {
        let formula = MathFormula(row: [.fraction(top: [], bottom: [.root([], degree: nil)]), .script(base: [.letter("x")], lower: nil, upper: [])], isBlock: false)
        #expect(formula.emptyPlaces == 3)
        #expect(MathFormula(mathML: formula.mathML) == formula)
    }

    @Test("Each symbol has one name, and the name gives the symbol back")
    func symbols() throws {
        for (symbol, name) in MathSymbols.names {
            let formula = try latex("\\\(name)")
            #expect(formula.row == [symbol.count == 1 && MathSymbols.isLetter(symbol) ? .letter(symbol) : .op(Character(symbol))])
        }
    }

    @Test func typedMathMLIsOnlyMathML() {
        #expect(MathFormula(typedMathML: "<math xmlns=\"http://www.w3.org/1998/Math/MathML\"><menclose notation=box><mi>x</mi></menclose></math>") != nil)
        for source in [
            "<math><mtext><img src=x></mtext></math>", "<math><mi onclick=\"x()\">x</mi></math>", "<math><mi href=\"/\">x</mi></math>",
            "<math><mi set:html=\"x\"></mi></math>", "<math><mi>x</mi>", "<math><!-- x --><mi>x</mi></math>", "x", "",
        ] { #expect(MathFormula(typedMathML: source) == nil, "\(source)") }
    }

    @Test func aPasteIsMathMLOrLaTeX() throws {
        let html = "<p>So <math><msup><mi>x</mi><mn>2</mn></msup></math> and</p>"
        #expect(try MathFormula.pasted(html: html, text: "x2").latex == "x^2")
        #expect(try MathFormula.pasted(html: "<b>$a_1$</b>", text: "$a_1$").latex == "a_1")
        #expect(try MathFormula.pasted(html: nil, text: " <math display=block><mi>x</mi></math>\n").isBlock)
        #expect(throws: MathLaTeXProblem.unknownCommand("\\foo")) { try MathFormula.pasted(html: nil, text: "\\foo") }
    }

    @Test("a formula of another website is made again from its LaTeX, when it has a part that the sheet can't change")
    func foreignFormulas() throws {
        func math(_ content: String, _ latex: String, _ attributes: String = "") -> String {
            "<math\(attributes)><semantics><mrow>\(content)</mrow><annotation encoding=\"application/x-tex\">\(latex)</annotation></semantics></math>"
        }
        let bracket = #"<mi>f</mi><mo stretchy="false">(</mo><mi>x</mi><mo stretchy="false">)</mo>"#
        let katex = try #require(MathFormula(editing: math(bracket, "f(x)", #" display="block" aria-label="f of x""#)))
        #expect(!katex.hasSealedPart && katex.isBlock && katex.label == "f of x" && katex.latex == "f(x)")
        let wikipedia = math(#"<mstyle displaystyle="true"><mi>x</mi></mstyle>"#, #"&#123;\displaystyle x^{2}&#125;"#)
        #expect(MathFormula(editing: wikipedia)?.latex == "x^2")
        #expect(try MathFormula.pasted(html: "<p>\(wikipedia) \(katex.mathML)</p>", text: "x2").latex == "x^2")
        // The formula itself counts when the sheet can change all of it, or doesn't know the LaTeX.
        #expect(MathFormula(editing: math("<mi>y</mi>", "x"))?.latex == "y")
        #expect(MathFormula(editing: math(bracket, #"\foo"#))?.hasSealedPart == true)
        #expect(MathFormula(editing: "<math>\(bracket)</math>")?.hasSealedPart == true)
    }

    @Test func wordsKeepTheirMarksInLaTeX() throws {
        let formula = MathFormula(row: [.words("~5^a \\ {b}")], isBlock: false)
        #expect(try MathFormula(latex: #require(formula.latex), isBlock: false) == formula)
    }
}
