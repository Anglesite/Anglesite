import Foundation
import Testing
@testable import AnglesiteCore

/// Insert ▸ Equation… in a post. `|` is the caret, and two of them are the selection.
struct MarkdownFormulaTests {
    private static let x = "<math><mi>x</mi></math>"

    private func find(_ marked: String, isWholeFile: Bool = false) -> (MarkdownFormula?, NSString) {
        let parts = marked.components(separatedBy: "|")
        let start = parts[0].utf16.count
        let selection = NSRange(location: start, length: parts.count > 2 ? parts[1].utf16.count : 0)
        let text = parts.joined() as NSString
        return (MarkdownFormula(in: text, selection: selection, isWholeFile: isWholeFile), text)
    }

    /// The text after the change, with the caret in it.
    private func result(_ marked: String, _ mathML: String, isWholeFile: Bool = false) -> String? {
        let (formula, text) = find(marked, isWholeFile: isWholeFile)
        guard let edit = formula?.edit(mathML) else { return nil }
        let new = text.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        return new.replacingCharacters(in: NSRange(location: edit.caret, length: 0), with: "|")
    }

    @Test("a new one goes in the line at the caret, or in a paragraph of its own", arguments: [
        ("So | is.", "So \(x)| is."), ("So |y| is.", "So \(x)| is."), ("- |", "- \(x)|"), ("", "\(x)|"),
        ("One\n|\nTwo", "One\n\n\(x)|\n\nTwo"), ("One\n\n|/eq|", "One\n\n\(x)|"), ("One\n|/eq|\n", "One\n\n\(x)|\n"),
        // A text right under a line across the page is another paragraph, but the line has to stay one.
        ("---|\nTwo", "---\n\(x)|\n\nTwo"), ("2 * 3 |", "2 * 3 \(x)|"), ("`a` |", "`a` \(x)|"),
    ])
    func insertion(marked: String, expected: String) {
        #expect(result(marked, Self.x) == expected)
        #expect(find(marked).0?.source == nil)
    }

    @Test("there is no place in code, in a tag, in an address or in the frontmatter, and none over two lines", arguments: [
        "`a| b`", "```\n|\n```", "```|", "<a href=\"|\">", "[a](b|c)", "![a|](b)", "<!-- | -->", "|One\nT|wo",
    ])
    func noPlace(marked: String) {
        #expect(find(marked).0 == nil)
    }

    @Test func frontmatter() {
        #expect(find("---\ntitle: A|\n---\n", isWholeFile: true).0 == nil)
        #expect(find("|---\ntitle: A\n---\n", isWholeFile: true).0 == nil)
        #expect(result("---\ntitle: A\n---\n|", Self.x, isWholeFile: true) == "---\ntitle: A\n---\n\(Self.x)|")
    }

    @Test("the one at the caret or in the selection is changed, also over some lines", arguments: [
        "So <math><mi>|y</mi></math> is.", "So |<math><mi>y</mi></math>| is.", "So <math>\n  <mi>y</mi>|\n</math> is.",
    ])
    func change(marked: String) {
        #expect(result(marked, Self.x) == "So \(Self.x)| is.")
        #expect(find(marked).0?.source?.contains("<mi>y</mi>") == true)
    }

    @Test("a caret beside a formula adds another, and a selection that is more than a formula has no place")
    func beside() {
        #expect(result("\(Self.x)|", "<math><mi>y</mi></math>") == "\(Self.x)<math><mi>y</mi></math>|")
        #expect(find("a |b \(Self.x)|").0 == nil)
        #expect(find("`\(Self.x)|`").0 == nil)
    }

    @Test("Markdown's marks are character references, and come back as they were")
    func marks() throws {
        let formula = try MathFormula(latex: "a_1 * [b]", isBlock: false)
        let post = try #require(find("").0).edit(formula.mathML + "\n").replacement
        #expect(!post.contains { "*_[]`~|\\\n".contains($0) })
        let found = try #require(MarkdownFormula(in: post as NSString, selection: NSRange(location: 10, length: 0), isWholeFile: false))
        #expect(MathFormula(mathML: try #require(found.source))?.latex == formula.latex)
        // An owner can write a mark with a `\` too.
        #expect(find(#"<math><mo>\*</mo>|</math>"#).0?.source == "<math><mo>&#42;</mo></math>")
    }

    private static let power = #"<math><semantics><mrow><msub><mi>x</mi><mn>1</mn></msub><mo>&#42;</mo><mi>y</mi></mrow><annotation encoding="application/x-tex">x&#95;1 &#42; y</annotation></semantics></math>"#

    @Test("followers and other networks get its LaTeX once", arguments: [
        ("So \(power), *yes*.", #"So $x\_1\*y$, *yes*."#, "So $x_1*y$, yes."),
        ("`\(x)` and \(x)", "`\(x)` and $x$", "\(x) and $x$"),
        ("<math><mmultiscripts><mi>C</mi><mprescripts/><mn>6</mn></mmultiscripts></math>", "$C 6$", "$C 6$"),
        (#"<math><semantics><menclose notation="box"><mi>x</mi></menclose><annotation encoding="application/x-tex">\boxed&#123;x&#125;</annotation></semantics></math>"#, #"$\\boxed\{x\}$"#, #"$\boxed{x}$"#),
    ])
    func words(markdown: String, forMarkdown: String, plain: String) {
        #expect(MarkdownFormula.withLaTeX(markdown) == forMarkdown)
        #expect(SiteContentChunker.plainText(markdown: markdown) == plain)
    }

    @Test func followersSeeTheLaTeX() throws {
        let page = try #require(URL(string: "https://example.com/a/"))
        let markdown = MarkdownFormula.withLaTeX("So \(Self.power) and [\(Self.power)](/b).")
        #expect(FediverseText.html(fromMarkdown: markdown, page: page)
            == #"<p>So $x_1*y$ and <a href="https://example.com/b">$x_1*y$</a>.</p>"#)
        #expect(FediverseText.html(fromMarkdown: MarkdownFormula.withLaTeX("<math><mi>a</mi><mo>&lt;</mo><mi>b</mi></math>"), page: page) == "<p>$a&lt;b$</p>")
    }

    @Test func textOfAPage() {
        let page = "---\nconst a = 1;\n---\n<p>So {a} \(Self.power.replacing("&#42;", with: "*")) is.</p>"
        #expect(SiteContentChunker.plainText(astro: page) == "So $x_1*y$ is.")
    }
}
