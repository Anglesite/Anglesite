import Foundation
import Testing
@testable import AnglesiteCore

/// Takes the text out of a page and puts a translation back (#2947). The markup around it must stay
/// the same, whatever the translation says.
@Suite("The text of a page")
struct PageTextTests {
    private func astro(_ body: String) -> PageText { PageText(contents: "---\n---\n\(body)", file: "src/pages/a.astro") }
    private func markdown(_ body: String, file: String = "a.md") -> PageText { PageText(contents: body, file: file) }
    private func texts(_ page: PageText) -> [String] { page.passages.map(\.text) }

    /// The page with each passage in capitals, which shows what a translation can change.
    private func inCapitals(_ page: PageText) -> String? { page.file(page.passages.map { $0.text.uppercased() }) }

    // MARK: Astro

    @Test("an Astro page keeps its code, components and attributes")
    func astroPage() throws {
        let contents = """
            ---
            import BaseLayout from "../layouts/BaseLayout.astro";
            const open = true;
            ---

            <BaseLayout
              title="About us"
              description={"Say \\"hi\\""}
            >
              <!-- a note -->
              <h1 class="big">About us</h1>
              <p>
                We bake bread.
                Read <a href="/menu/" title="Our menu">the <em>whole</em> menu</a> first.
              </p>
              <p><a class="button" href="/order/">Order now</a></p>
              <img src="/a.jpg" alt="A loaf" />
              <Card title="Fresh &amp; warm" variant="primary" label="left"><p>Every day</p></Card>
              {open && <p>Open</p>}
              <script>const words = "Not for a reader";</script>
              <style>h1 { color: red; }</style>
            </BaseLayout>

            """
        let page = PageText(contents: contents, file: "src/pages/about.astro")
        #expect(texts(page) == [
            "About us", "Say \"hi\"", "About us", "Our menu", "We bake bread. Read ⟦1 the ⟦2 whole⟧ menu⟧ first.", "Order now",
            "A loaf", "Fresh & warm", "Every day",
        ])
        #expect(page.leavesTextInCode)
        #expect(inCapitals(page) == """
            ---
            import BaseLayout from "../layouts/BaseLayout.astro";
            const open = true;
            ---

            <BaseLayout
              title="ABOUT US"
              description='SAY "HI"'
            >
              <!-- a note -->
              <h1 class="big">ABOUT US</h1>
              <p> WE BAKE BREAD. READ <a href="/menu/" title="OUR MENU">THE <em>WHOLE</em> MENU</a> FIRST. </p>
              <p><a class="button" href="/order/">ORDER NOW</a></p>
              <img src="/a.jpg" alt="A LOAF" />
              <Card title="FRESH & WARM" variant="primary" label="left"><p>EVERY DAY</p></Card>
              {open && <p>Open</p>}
              <script>const words = "Not for a reader";</script>
              <style>h1 { color: red; }</style>
            </BaseLayout>

            """)
    }

    @Test("a page with the same words again is the same file, apart from line breaks in a text", arguments: [
        "<p>One<br />two</p>\n<ul><li>A b <ul><li>c d</li></ul></li></ul>",
        "<a href=\"/x/\"><h2>Card</h2><p>Words</p></a>",
        "<p>Call {phone} or <code>npm i</code> now</p>",
        "<p translate=\"no\">Anglesite GmbH <b>x</b></p><p>1 < 2 and more</p>",
        "<Fragment><p>It's {\" \"}<b>new</b></p></Fragment>\n<>x y</>",
        "<p>{items.map((item) => <li>{item.name} isn't }</li>)}</p><p>After</p>",
        "<p>{say(`a } b`)}{/* } */}After</p>",
        "<pre>Keep\n  this</pre><textarea>And this</textarea><svg><title>Logo</title></svg>",
        "<p>a &copy; b&nbsp;c &euro;</p>",
    ])
    func sameWords(body: String) throws {
        let page = astro(body)
        let result = try #require(page.file(texts(page)))
        #expect(result == "---\n---\n" + body.replacing("1 < 2", with: "1 &lt; 2").replacing("{\" \"}", with: " ")
            .replacing("&nbsp;", with: "\u{00A0}").replacing("It's  ", with: "It's ") )
    }

    @Test("text that isn't for a reader, or has no words, is no passage")
    func nothingToTranslate() {
        #expect(texts(astro("<p>42</p><p>{name}</p><p>https://example.com/a</p><p><code>npm</code></p><Tab id=\"Big one\" />")) == [])
        #expect(texts(astro("<p translate=\"no\">Anglesite <span>x</span></p><p>Yes</p>")) == ["Yes"])
        #expect(!astro("<p>{name}</p>").leavesTextInCode)
        #expect(PageText(contents: "---\nconst a = [\"Two words\"];\n---\n<p>x</p>", file: "a.astro").leavesTextInCode)
    }

    @Test("a translation can't add markup or code to an Astro page")
    func escapes() throws {
        let page = astro("<p>Hello</p>")
        #expect(page.file(["<script>{x}</script> & é"]) == "---\n---\n<p>&lt;script&gt;&#123;x&#125;&lt;/script&gt; &amp; é</p>")
        let image = astro("<img alt=\"Hello\" />")
        #expect(image.file(["a \"b\" & {c}"]) == "---\n---\n<img alt=\"a &quot;b&quot; &amp; {c}\" />")
    }

    // MARK: Markdown

    @Test("a Markdown page keeps its structure, links and code")
    func markdownPage() throws {
        let contents = """
            ---
            layout: ../layouts/BaseLayout.astro
            title: "About us"
            tags: [bread, cake]
            ---

            # About *us* #

            We bake **good** bread,
            and [cake](/cake/ "Our cake") too.\\
            Next line.

            - One `npm i`
              - [ ] Two
            1. Three

            > A quote
            > in two lines

            | Day | Open |
            |-----|:----:|
            | Mon | 8 \\| 9 am |

            ```js
            const text = "stays";
            ```

                indented code

            ![A loaf](/loaf.jpg)

            <div class="note">
              <p>Raw HTML</p>
            </div>

            See [the menu][m], [m] and https://example.com/x. A note[^1].

            ---

            [m]: /menu/ "Menu"
            [^1]: Small print

            """
        let page = PageText(contents: contents, file: "src/pages/about.md")
        #expect(texts(page) == [
            "About us", "About ⟦1 us⟧", "We bake ⟦1 good⟧ bread, and ⟦2 cake⟧ too.", "Next line.", "One", "Two", "Three",
            "A quote in two lines", "Day", "Open", "Mon", "8 | 9 am", "A loaf", "Raw HTML",
            "See ⟦1 the menu⟧, ⟦2 m⟧ and ⟦3⟧. A note⟦4⟧.", "Small print",
        ])
        #expect(inCapitals(page) == """
            ---
            layout: ../layouts/BaseLayout.astro
            title: "ABOUT US"
            tags: [bread, cake]
            ---

            # ABOUT *US* #

            WE BAKE **GOOD** BREAD, AND [CAKE](/cake/ "Our cake") TOO.\\
            NEXT LINE.

            - ONE `npm i`
              - [ ] TWO
            1. THREE

            > A QUOTE IN TWO LINES

            | DAY | OPEN |
            |-----|:----:|
            | MON | 8 \\| 9 AM |

            ```js
            const text = "stays";
            ```

                indented code

            ![A LOAF](/loaf.jpg)

            <div class="note">
              <p>RAW HTML</p>
            </div>

            SEE [THE MENU][m], [M][m] AND https://example.com/x. A NOTE[^1].

            ---

            [m]: /menu/ "Menu"
            [^1]: SMALL PRINT

            """)
    }

    @Test("marks that go with nothing are text, and stay as the author wrote them", arguments: [
        "5 * 3 and snake_case_name", "**Not closed and [no link]", "A * b_c_d ` e", "Fish & chips, 1 < 2", "\\*Stars\\* and \\[x\\]",
        "Term\n===\n\nText", "***Both*** and ~~gone~~", "<span class=\"x\">In</span> a *line*", "a <b@c.de> or <https://x.y> z",
        "* * *\n\nText", "A\n\n1) b\n\n   more of b\n\n\tstill b",
    ])
    func plainMarks(body: String) throws {
        let page = markdown(body)
        #expect(page.file(texts(page)) == body)
    }

    @Test("a translation can't start a block or add a link in Markdown")
    func markdownEscapes() {
        #expect(markdown("Hello").file(["# a [b](c) *d* <e> `f`"]) == "\\# a \\[b\\](c) \\*d\\* \\<e> \\`f\\`")
        #expect(markdown("&amp;lt; is &lt;").file(["&lt; ist <"]) == "\\&lt; ist \\<")
        #expect(markdown("Hello").file(["1. Eins"]) == "1\\. Eins")
        #expect(markdown("Hello").file(["- Eins"]) == "\\- Eins")
        #expect(markdown("| Hello |\n|---|").file(["a|b"]) == "| a\\|b |\n|---|")
        #expect(markdown("Hello", file: "a.mdx").file(["{a}"]) == "&#123;a&#125;")
    }

    @Test("MDX keeps its imports, components and expressions")
    func mdx() {
        let page = markdown("import A from \"./A.astro\";\n\n<Callout title=\"Look here\">\n\nSome {name} *text*\n\n</Callout>\n", file: "a.mdx")
        #expect(texts(page) == ["Look here", "Some ⟦1⟧ ⟦2 text⟧"])
        #expect(inCapitals(page) == "import A from \"./A.astro\";\n\n<Callout title=\"LOOK HERE\">\n\nSOME {name} *TEXT*\n\n</Callout>\n")
    }

    private static let template = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/Template")

    /// The template's pages, and the long Markdown files of this repository.
    private static let realPages: [String] = ["src/pages", "integrations", "packs"].flatMap { folder in
        ((try? FileManager.default.subpathsOfDirectory(atPath: template.appendingPathComponent(folder).path)) ?? [])
            .map { "\(folder)/\($0)" }
    }.filter { PageText.canRead(file: $0) && !$0.contains("node_modules") } + ["../../CONTRIBUTING.md", "../../README.md", "../../AGENTS.md"]

    @Test("real pages with the same words again keep everything but spaces", arguments: realPages)
    func realPage(file: String) throws {
        let contents = try String(contentsOf: Self.template.appendingPathComponent(file), encoding: .utf8)
        let page = PageText(contents: contents, file: file)
        let result = try #require(page.file(texts(page)))
        // The same characters in the order of the file. Spaces, quotes and escapes can be written in another way.
        func characters(_ text: String) -> String {
            decodeHTMLEntities(text.replacing("{\" \"}", with: "")).filter { !$0.isWhitespace && !"\\\"'>{}".contains($0) }
        }
        #expect(characters(result) == characters(contents))
    }

    // MARK: Marks

    private let menu = "<p>Read <a href=\"/menu/\">our <b>whole</b> menu</a> with {phone}.</p>"

    @Test("a translation can move its marks, and can't lose one or have it two times")
    func marks() throws {
        let page = astro(menu)
        let passage = try #require(page.passages.first)
        #expect(passage.text == "Read ⟦1 our ⟦2 whole⟧ menu⟧ with ⟦3⟧.")
        #expect(page.file(["Mit ⟦3⟧: ⟦1 unser ⟦2 ganzes⟧ Menü⟧ lesen."])
            == "---\n---\n<p>Mit {phone}: <a href=\"/menu/\">unser <b>ganzes</b> Menü</a> lesen.</p>")
        for wrong in [
            "Lesen", "⟦1 a ⟦2 b⟧⟧", "⟦1 a⟧ ⟦2 b⟧ ⟦2 c⟧ ⟦3⟧", "⟦1⟧ ⟦2 b⟧ ⟦3⟧ a", "⟦1 a ⟦2 b⟧ ⟦3⟧", "⟦1 a⟧ ⟦2 b⟧ ⟦3⟧⟧", "⟦1 ⟧ a ⟦2 b⟧ ⟦3⟧",
            "⟦x a⟧", "⟦1 a⟧ ⟦2 b⟧ ⟦3⟧ ⟦4⟧",
        ] {
            #expect(!passage.accepts(wrong), "\(wrong)")
            #expect(page.file([wrong]) == nil, "\(wrong)")
        }
        #expect(!astro("<p>Hello</p>").passages[0].accepts("  "))
    }

    @Test("a translator that keeps links in place keeps the marks")
    func attributedText() throws {
        let passage = astro(menu).passages[0]
        let source = passage.attributed
        #expect(String(source.characters) == "Read our whole menu with {phone}.")
        #expect(passage.text(from: source) == passage.text)
        #expect(source.runs.compactMap { $0.link?.absoluteString } == ["mark:1", "mark:2", "mark:1", "keep:3"])

        func run(_ text: String, _ mark: Int?) -> AttributedString {
            var run = AttributedString(text)
            run.link = mark.flatMap { URL(string: "mark:\($0)") }
            return run
        }
        let german = run("Mit ", nil) + run("{phone} ", 3) + run("lesen: ", nil) + run(" unser ", 1) + run("ganzes ", 2) + run("Menü", 1)
        #expect(passage.text(from: german) == "Mit ⟦3⟧lesen:  ⟦1 unser ⟦2 ganzes⟧ Menü⟧")
        #expect(passage.text(from: run("Alles ohne Link", nil)) == nil)
        #expect(passage.text(from: run("a", 1) + run(" x ", nil) + run("b", 1) + run("c", 2) + run("d", 3)) == nil)
        #expect(passage.text(from: run("a", 9)) == nil)
    }

    @Test("the words between marks can be translated apart")
    func words() {
        let passage = astro(menu).passages[0]
        #expect(passage.words == ["Read ", "our ", "whole", " menu", " with "])
        #expect(passage.text(fromWords: ["Lies", "unser", "ganzes", "Menü", "mit"]) == "Lies ⟦1 unser ⟦2 ganzes⟧ Menü⟧ mit ⟦3⟧.")
        #expect(passage.text(fromWords: ["Lies"]) == "Lies ⟦1 our ⟦2 whole⟧ menu⟧ with ⟦3⟧.")
    }

    @Test("a changed number is found", arguments: [
        ("Only $1,000 until 5:30", "Nur 1.000 $ bis 5:30", true), ("Call 555-0100", "Tel. 555-0100", true),
        ("Call 555-0100", "Tel. 555-0101", false), ("No number", "1 Zahl", false), ("⟦1 a⟧ 5", "⟦1 b⟧ 5", true),
    ])
    func numbers(source: String, translation: String, isSame: Bool) {
        let passage = PageText.Passage(text: source, spans: [], encoding: .html(hasExpressions: false))
        #expect(passage.hasNumbers(of: translation) == isSame)
    }
}
