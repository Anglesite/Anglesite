import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// Which file a merge gives, and where it asks. `ours` is the person who publishes second.
@Suite("SharedFileMerge")
struct SharedFileMergeTests {
    private static func merge(_ path: String, _ base: String, _ ours: String, _ theirs: String) -> SharedTextMerge {
        let merge = SharedFileMerge.merge(path: path, base: base, ours: ours, theirs: theirs)
        expectStable(merge, path, theirs)
        return merge
    }

    /// A merge from ``SharedTextMerge/openBase`` asks the questions again that had no answer, and no others.
    private static func expectStable(_ merge: SharedTextMerge, _ path: String, _ theirs: String) {
        if merge.questions.isEmpty {
            #expect(merge.openBase == theirs)
            return
        }
        let joined = merge.text { _ in .ours }
        let again = SharedFileMerge.merge(path: path, base: merge.openBase, ours: joined, theirs: theirs)
        // A part that one person deleted and the other changed and moved can settle as the changed one.
        func texts(_ merge: SharedTextMerge) -> [[String?]] { merge.questions.filter { $0.theirs != nil }.map { [$0.ours, $0.theirs] } }
        #expect(texts(again) == texts(merge) && again.questions.count <= merge.questions.count, """
            base: \(merge.openBase)
            ours: \(joined)
            theirs: \(theirs)
            """)
        #expect(again.text { _ in .ours } == joined)
    }

    /// Checks a merge that needs no question, and that it is the same when the two people change places.
    private static func expectMerged(
        _ path: String, _ base: String, _ ours: String, _ theirs: String, _ expected: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(merge(path, base, ours, theirs).mergedText == expected, sourceLocation: sourceLocation)
        #expect(merge(path, base, theirs, ours).questions.isEmpty, sourceLocation: sourceLocation)
    }

    // MARK: Posts and pages

    private static let post = """
    ---
    title: "Ride day"
    pubDate: 2026-05-01
    tags:
      - rides
    # Shown in lists.
    description: "Come along."
    ---

    ## Where

    We meet at the park.

    Bring water.

    - Helmet
    - Lights

    """

    @Test("two people change two paragraphs next to each other")
    func neighborParagraphs() {
        let ours = Self.post.replacingOccurrences(of: "at the park", with: "at the library")
        let theirs = Self.post.replacingOccurrences(of: "Bring water.", with: "Bring water and a snack.")
        Self.expectMerged("src/content/blog/a.md", Self.post, ours, theirs,
                          ours.replacingOccurrences(of: "Bring water.", with: "Bring water and a snack."))
    }

    @Test("two people change two fields next to each other, and one adds a field")
    func neighborFields() {
        let ours = Self.post.replacingOccurrences(of: "Ride day", with: "Big ride day")
        let theirs = Self.post.replacingOccurrences(of: "pubDate: 2026-05-01", with: "pubDate: 2026-05-02\ndraft: true")
        Self.expectMerged("src/content/blog/a.md", Self.post, ours, theirs,
                          theirs.replacingOccurrences(of: "Ride day", with: "Big ride day"))
    }

    @Test("both add an item to a list and a paragraph at the end")
    func bothAdd() {
        let ours = Self.post.replacingOccurrences(of: "- Lights\n", with: "- Lights\n- Gloves\n\nSee you!\n")
        let theirs = Self.post.replacingOccurrences(of: "- Lights\n", with: "- Lights\n- Pump\n")
        #expect(Self.merge("a.md", Self.post, ours, theirs).mergedText
            == Self.post.replacingOccurrences(of: "- Lights\n", with: "- Lights\n- Pump\n- Gloves\n\nSee you!\n"))
    }

    @Test("while a question waits, a teammate's paragraph that this person deletes doesn't come back")
    func openBase() throws {
        let ours = Self.post.replacingOccurrences(of: "at the park", with: "at the library")
        let theirs = Self.post.replacingOccurrences(of: "at the park", with: "at the station")
            .replacingOccurrences(of: "Bring water.", with: "Bring water.\n\nBring a friend.")
        let merge = Self.merge("a.md", Self.post, ours, theirs)
        let joined = merge.text { _ in .ours }
        #expect(joined.contains("Bring a friend."))
        let edited = joined.replacingOccurrences(of: "\n\nBring a friend.", with: "")
        let again = Self.merge("a.md", merge.openBase, edited, theirs)
        #expect(again.questions.count == 1)
        #expect(!again.text { _ in .ours }.contains("Bring a friend."))
        // An answer that is typed in the page settles it.
        let settled = joined.replacingOccurrences(of: "at the library", with: "at the station")
        #expect(Self.merge("a.md", merge.openBase, settled, theirs).questions.isEmpty)
    }

    @Test("the same paragraph is one question, and each answer gives a whole file")
    func sameParagraph() throws {
        let ours = Self.post.replacingOccurrences(of: "at the park", with: "at the library")
        let theirs = Self.post.replacingOccurrences(of: "at the park", with: "at the station")
            .replacingOccurrences(of: "- Helmet\n", with: "")
        let merge = Self.merge("a.md", Self.post, ours, theirs)
        #expect(merge.mergedText == nil)
        let question = try #require(merge.questions.first)
        #expect(merge.questions.count == 1)
        #expect(question.base == "We meet at the park.")
        #expect(question.ours == "We meet at the library.")
        #expect(question.theirs == "We meet at the station.")
        #expect(question.place.isEmpty && question.canKeepBoth)
        #expect(merge.text { _ in .theirs } == theirs)
        #expect(merge.text { _ in .ours } == ours.replacingOccurrences(of: "- Helmet\n", with: ""))
        #expect(merge.text { _ in .both }
            == theirs.replacingOccurrences(of: "at the station.", with: "at the station.\n\nWe meet at the library."))
    }

    @Test("the same field is one question with its name, and holds one value")
    func sameField() throws {
        let ours = Self.post.replacingOccurrences(of: "  - rides", with: "  - rides\n  - kids")
        let theirs = Self.post.replacingOccurrences(of: "  - rides", with: "  - spring")
        let merge = Self.merge("a.md", Self.post, ours, theirs)
        #expect(merge.questions.map(\.place) == [["tags"]])
        #expect(merge.questions.map(\.canKeepBoth) == [false])
        #expect(merge.text { _ in .ours } == ours)
        #expect(merge.text { _ in .both } == theirs)
    }

    @Test("a paragraph that one deleted and the other changed stays, with a question")
    func deletedAndChanged() {
        let ours = Self.post.replacingOccurrences(of: "We meet at the park.\n\n", with: "")
        let theirs = Self.post.replacingOccurrences(of: "at the park", with: "at the library")
        let merge = Self.merge("a.md", Self.post, ours, theirs)
        #expect(merge.questions.count == 1)
        #expect(merge.questions.first?.ours == nil)
        #expect(merge.text { _ in .ours } == ours)
        #expect(merge.text { _ in .theirs } == theirs)
    }

    @Test("a paragraph that one moved and the other changed is changed at its new place")
    func movedAndChanged() {
        let ours = Self.post.replacingOccurrences(of: "Bring water.\n\n", with: "")
            .replacingOccurrences(of: "## Where", with: "Bring water.\n\n## Where")
        let theirs = Self.post.replacingOccurrences(of: "Bring water.", with: "Bring water and a snack.")
        Self.expectMerged("a.md", Self.post, ours, theirs, ours.replacingOccurrences(of: "Bring water.", with: "Bring water and a snack."))
    }

    @Test("code, and text that only looks like a list or a heading, stay whole")
    func markdownBlocks() {
        let text = """
        import Card from "../Card.astro"
        import {
          One,
        } from "./parts"

        # Title
        Text in
        2019. That was

        ```sh
        # not a heading

        - not an item
        ```

        1. One
           more

           still one
        2) Two
        ***
        > Quote
        """
        guard case .group(_, let nodes, _, _) = MergeReader.markdown(text).content else { return }
        #expect(nodes.map(\.text) == [
            "import Card from \"../Card.astro\"", "import {\n  One,\n} from \"./parts\"", "# Title", "Text in\n2019. That was",
            "```sh\n# not a heading\n\n- not an item\n```", "1. One\n   more\n\n   still one", "2) Two", "***", "> Quote",
        ])
        #expect(nodes.filter { $0.kind == .listItem }.count == 2)
    }

    // MARK: Astro pages

    private static let page = """
    ---
    import BaseLayout from "../layouts/BaseLayout.astro";
    import Card from "../components/Card.astro";
    ---

    <BaseLayout title="About" description="Us">
      <h1>About</h1>
      <section class="intro">
        <p>We are <em>small</em>.</p>
        <p>It's {year} now.</p>
      </section>
      <Card title="One" />
      {items.length > 0 && <ul>{items.map((item) => <li>{item}'s</li>)}</ul>}
    </BaseLayout>

    <style>
      h1 { color: var(--color-primary); margin: 0 }
      .intro { padding: 1rem; }
    </style>

    """

    @Test("two people add a block each, and both imports stay")
    func addedBlocks() {
        let ours = Self.page
            .replacingOccurrences(of: "import Card from \"../components/Card.astro\";", with: "import Card from \"../components/Card.astro\";\nimport Map from \"../components/Map.astro\";")
            .replacingOccurrences(of: "  <Card title=\"One\" />", with: "  <Card title=\"One\" />\n  <Map />")
        let theirs = Self.page
            .replacingOccurrences(of: "import Card from \"../components/Card.astro\";", with: "import Card from \"../components/Card.astro\";\nimport Hours from \"../components/Hours.astro\";")
            .replacingOccurrences(of: "  <Card title=\"One\" />", with: "  <Card title=\"One\" />\n  <Hours />")
        let expected = theirs
            .replacingOccurrences(of: "Hours.astro\";", with: "Hours.astro\";\nimport Map from \"../components/Map.astro\";")
            .replacingOccurrences(of: "  <Hours />", with: "  <Hours />\n  <Map />")
        Self.expectMerged("src/pages/about.astro", Self.page, ours, theirs, expected)
    }

    @Test("changes inside one section, in a start tag and in the style go together")
    func insideElements() {
        let ours = Self.page.replacingOccurrences(of: "<em>small</em>", with: "<em>tiny</em>")
            .replacingOccurrences(of: "margin: 0 }", with: "margin: 1rem }")
        let theirs = Self.page.replacingOccurrences(of: "{year} now", with: "already {year}")
            .replacingOccurrences(of: "title=\"About\"", with: "title=\"About us\"")
            .replacingOccurrences(of: "h1 { color: var(--color-primary)", with: "h1 { color: red")
        let expected = theirs.replacingOccurrences(of: "<em>small</em>", with: "<em>tiny</em>")
            .replacingOccurrences(of: "margin: 0 }", with: "margin: 1rem }")
        Self.expectMerged("src/pages/about.astro", Self.page, ours, theirs, expected)
    }

    @Test("an import that one person removed comes back when the other one's new block uses it", arguments: [
        ("a.astro", "---\nimport Card from \"./Card.astro\";\n---\n\n<Card />\n\n<p>End of it.</p>\n"),
        ("a.mdx", "---\ntitle: A\n---\n\nimport Card from \"./Card.astro\";\n\n<Card />\n\nEnd of it.\n"),
    ])
    func importComesBack(path: String, base: String) {
        let ours = base.replacingOccurrences(of: "import Card from \"./Card.astro\";\n", with: "").replacingOccurrences(of: "<Card />\n\n", with: "")
        let theirs = base + "\n<Card title=\"Two\" />\n"
        let text = Self.merge(path, base, ours, theirs).mergedText ?? ""
        #expect(text.components(separatedBy: "import Card from").count == 2, "\(text)")
        #expect(text.components(separatedBy: "<Card").count == 2)
        #expect(!text.contains("<Card />"))
    }

    @Test("when both add a block that ends the same way, each keeps its end tag", arguments: [
        ("a.md", "<details>\n<summary>Refunds</summary>\n\nIn thirty days.\n\n</details>", "<details>\n<summary>Parking</summary>\n\nBehind the shop.\n\n</details>"),
        ("a.mdx", "<Note title=\"a\">\n\nOne.\n\n</Note>", "<Note title=\"b\">\n\nTwo.\n\n</Note>"),
        ("a.md", "***\n\nOne more.", "Before it.\n\n***"),
    ])
    func equalEnds(path: String, mine: String, yours: String) {
        let base = "Intro text.\n"
        #expect(Self.merge(path, base, base + "\n" + mine + "\n", base + "\n" + yours + "\n").mergedText
            == base + "\n" + yours + "\n\n" + mine + "\n")
        // The same block from both is there once.
        #expect(Self.merge(path, base, base + "\n" + mine + "\n", "New.\n\n" + base + "\n" + mine + "\n").mergedText
            == "New.\n\n" + base + "\n" + mine + "\n")
    }

    @Test("a comment that both add above their own setting stays with each")
    func equalComments() {
        #expect(Self.merge(".env.schema", "A=\n", "A=\n# @public\nB=\n", "A=\n# @public\nC=\n").mergedText
            == "A=\n# @public\nC=\n# @public\nB=\n")
    }

    @Test("an element with empty lines in it is changed and deleted as one")
    func elementWithEmptyLines() {
        let card = "<Card title=\"One\">\n\nText of it.\n\n<Card>\n\nInner.\n\n</Card>\n\n</Card>"
        let base = "Before.\n\n\(card)\n\nAfter.\n"
        let merge = Self.merge("a.mdx", base, "Before.\n\nAfter.\n", base.replacingOccurrences(of: "One", with: "Two"))
        #expect(merge.questions.map(\.theirs) == [card.replacingOccurrences(of: "One", with: "Two")])
        #expect(merge.text { _ in .theirs } == base.replacingOccurrences(of: "One", with: "Two"))
        #expect(merge.text { _ in .ours } == "Before.\n\nAfter.\n")
        Self.expectMerged("a.mdx", base, base.replacingOccurrences(of: "One", with: "Two"), base.replacingOccurrences(of: "Inner", with: "In"),
                          base.replacingOccurrences(of: "One", with: "Two").replacingOccurrences(of: "Inner", with: "In"))
    }

    @Test("a page never imports one name twice", arguments: ["a.astro", "a.mdx"])
    func importsOfOneName(path: String) {
        func file(_ imports: String...) -> String {
            let lines = imports.map { "import \($0).astro\";\n" }.joined()
            return path == "a.astro" ? "---\n\(lines)---\n\n<L />\n" : "\(lines)\n<L />\n"
        }
        let base = file("L from \"./Base", "M from \"./M")
        let ours = file("L from \"./Wide", "M from \"./M")
        #expect(Self.merge(path, base, ours, file("L from \"./Base", "Map from \"./Map", "M from \"./M")).mergedText
            .map { Set($0.split(separator: "\n")) } == Set(file("Map from \"./Map", "L from \"./Wide", "M from \"./M").split(separator: "\n")))
        let merge = Self.merge(path, base, ours, file("L from \"./Slim", "M from \"./M"))
        #expect(merge.questions.map(\.canKeepBoth) == [false])
        #expect(merge.text { _ in .ours } == ours)
        // Each removes another one.
        #expect(Self.merge(path, base, file("L from \"./Base"), file("M from \"./M")).questions.isEmpty)
        // Both add the same component at different places.
        let both = Self.merge(path, base, file("N from \"./N", "L from \"./Base", "M from \"./M"), file("L from \"./Base", "M from \"./M", "N from \"./N"))
        #expect(both.mergedText?.components(separatedBy: "import N").count == 2)
        #expect(MergeImports.names(in: "import A, { a as b, type C } from \"./from/x.ts\"") == ["A", "b", "C"])
        #expect(MergeImports.names(in: "import * as D from './x'") == ["D"])
        #expect(MergeImports.names(in: "import \"./from.css\"").isEmpty)
    }

    @Test("when one person empties the part between the lines, the other one's new lines stay whole", arguments: [
        ("a.md", "---\na: 1\n---\n\nText.\n", "---\na: 1\nb: 2\n---\n\nText.\n", "---\n---\n\nText.\n", "---\nb: 2\n---\n\nText.\n"),
        ("a.astro", "---\nimport A from \"./A.astro\";\n---\n\n<A />\n",
         "---\nimport A from \"./A.astro\";\nimport B from \"./B.astro\";\n---\n\n<A />\n<B />\n", "---\n---\n\n<p>A</p>\n",
         "---\nimport B from \"./B.astro\";\n---\n\n<p>A</p>\n<B />\n"),
    ])
    func emptiedFront(path: String, base: String, ours: String, theirs: String, expected: String) {
        Self.expectMerged(path, base, ours, theirs, expected)
    }

    @Test("a page with a mistake in it is merged by lines")
    func brokenPage() {
        let base = "<div>\n  <p>One</p>\n\n  <p>Two</p>\n\n  <p>Three</p>\n"
        Self.expectMerged("a.html", base, base.replacingOccurrences(of: "One", with: "1"), base.replacingOccurrences(of: "Three", with: "3"),
                          base.replacingOccurrences(of: "One", with: "1").replacingOccurrences(of: "Three", with: "3"))
    }

    // MARK: Colors and settings

    @Test("two colors of one palette go together, and one color is a question with its name")
    func colors() {
        let base = """
        /* Light; "a" */
        :root { --color-primary: #2563eb; --color-accent: #f59e0b }
        @media (prefers-color-scheme: dark) {
          :root {
            --color-primary: #60a5fa;
            --image: url(data:image/png;base64,AA==)
          }
        }
        a:hover { color: red; }

        """
        let ours = base.replacingOccurrences(of: "#2563eb", with: "#111111").replacingOccurrences(of: "AA==", with: "BB==")
        let theirs = base.replacingOccurrences(of: "#f59e0b }", with: "#222222; --radius: 0 }").replacingOccurrences(of: "#60a5fa", with: "#333333")
        Self.expectMerged("src/styles/global.css", base, ours, theirs,
                          theirs.replacingOccurrences(of: "#2563eb", with: "#111111").replacingOccurrences(of: "AA==", with: "BB=="))

        let merge = Self.merge("src/styles/global.css", base, ours.replacingOccurrences(of: "#60a5fa", with: "#444444"), theirs)
        #expect(merge.questions.map(\.place) == [["@media (prefers-color-scheme: dark)", ":root", "--color-primary"]])
        #expect(merge.questions.first?.theirs == "--color-primary: #333333")
        #expect(merge.text { _ in .theirs }.contains("--color-primary: #333333;\n    --image"))
    }

    @Test("both add a declaration to a rule that ends with a semicolon")
    func addedDeclarations() {
        let base = "h1 {\n  color: red;\n}\n"
        #expect(Self.merge("a.css", base, "h1 {\n  color: red;\n  margin: 0;\n}\n", "h1 {\n  color: red;\n  padding: 0;\n}\n").mergedText
            == "h1 {\n  color: red;\n  padding: 0;\n  margin: 0;\n}\n")
    }

    @Test("of two rules with one name, each change goes into its own")
    func repeatedRules() {
        let base = "@media print {\n  a { color: red; margin: 0; }\n}\n"
        let ours = "@media print {\n  a { color: red; }\n}\n" + base
        Self.expectMerged("a.css", base, ours, base.replacingOccurrences(of: "red", with: "blue"),
                          "@media print {\n  a { color: red; }\n}\n" + base.replacingOccurrences(of: "red", with: "blue"))
    }

    @Test("a JSON value that became another kind of value is a question", arguments: ["{\"x\": {}}", "{}"])
    func jsonKinds(base: String) throws {
        let merge = Self.merge("a.json", base, "{\"x\": [\"a\"]}", "{\"x\": {\"b\": 1}}")
        #expect(merge.questions.map(\.place) == [["x"]])
        for choice in SharedTextMerge.Choice.allCases {
            #expect(throws: Never.self) { try JSONSerialization.jsonObject(with: Data(merge.text { _ in choice }.utf8)) }
        }
        let whole = Self.merge("a.json", base, "[1]", "{\"y\": 1}")
        #expect(whole.questions.map(\.place) == [[]])
        #expect(whole.text { _ in .both } == "{\"y\": 1}")
    }

    @Test("JSON goes together value by value and stays JSON")
    func json() throws {
        let base = "{\n  \"name\": \"Us\",\n  \"hours\": {},\n  \"links\": [\n    { \"url\": \"https://a.example\", \"label\": \"First\" }\n  ]\n}\n"
        let ours = "{\n  \"name\": \"Us\",\n  \"hours\": {\n    \"mon\": \"9-5\"\n  },\n  \"links\": [\n    { \"url\": \"https://a.example\", \"label\": \"First\" },\n    { \"url\": \"https://b.example\", \"label\": \"Second\" }\n  ]\n}\n"
        let theirs = "{\n  \"name\": \"All of us\",\n  \"hours\": {\n    \"tue\": \"9-5\"\n  },\n  \"links\": [\n    { \"url\": \"https://a.example\", \"label\": \"The first\" },\n    { \"url\": \"https://c.example\", \"label\": \"Third\" }\n  ],\n  \"phone\": \"\"\n}\n"
        let text = try #require(Self.merge("src/data/profile.json", base, ours, theirs).mergedText)
        let value = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(value["name"] as? String == "All of us")
        #expect(value["hours"] as? [String: String] == ["mon": "9-5", "tue": "9-5"])
        #expect((value["links"] as? [[String: String]])?.map { $0["label"] } == ["The first", "Third", "Second"])
        #expect(value["phone"] as? String == "")
    }

    @Test(".site-config: each setting on its own, hosts together, and the newest app version")
    func siteConfig() {
        let base = "ANGLESITE_VERSION=1.9.0\nSITE_NAME=Us\nSCRIPT_ALLOW=a.example,b.example\n# Note\nDOMAIN=a.example\n"
        let ours = "ANGLESITE_VERSION=1.10.0\nSITE_NAME=All\nSCRIPT_ALLOW=b.example,c.example\n# Note\nDOMAIN=a.example\n"
        let theirs = "ANGLESITE_VERSION=1.9.1\nSITE_NAME=Us\nSCRIPT_ALLOW=a.example,b.example,d.example\n# Note\nDOMAIN=b.example\nX=1\n"
        Self.expectMerged(".site-config", base, ours, theirs,
                          "ANGLESITE_VERSION=1.10.0\nSITE_NAME=All\nSCRIPT_ALLOW=b.example,d.example,c.example\n# Note\nDOMAIN=b.example\nX=1\n")
        let merge = Self.merge(".site-config", base, base.replacingOccurrences(of: "=Us", with: "=A"), base.replacingOccurrences(of: "=Us", with: "=B"))
        #expect(merge.questions.map(\.place) == [["SITE_NAME"]])
        #expect(Self.merge(".site-config", "SITE_NAME=Us\n", "SITE_NAME=Us\nSCRIPT_ALLOW=a.example\n", "SITE_NAME=Us\nSCRIPT_ALLOW=b.example\n").mergedText
            == "SITE_NAME=Us\nSCRIPT_ALLOW=b.example,a.example\n")
    }

    @Test("lines of code that touch are one question; others go together")
    func code() {
        let base = "const a = 1;\nconst b = 2;\n\nconst c = 3;\n"
        Self.expectMerged("a.ts", base, base.replacingOccurrences(of: "1", with: "10"), base.replacingOccurrences(of: "3", with: "30"),
                          "const a = 10;\nconst b = 2;\n\nconst c = 30;\n")
        let merge = Self.merge("a.ts", base, base.replacingOccurrences(of: "1", with: "10"), base.replacingOccurrences(of: "2", with: "20"))
        #expect(merge.questions.map(\.ours) == ["const a = 10;\nconst b = 2;"])
        #expect(merge.questions.map(\.theirs) == ["const a = 1;\nconst b = 20;"])
        #expect(merge.text { _ in .ours } == base.replacingOccurrences(of: "1", with: "10"))
    }

    // MARK: Whole files

    @Test("a file that one person changed is theirs, byte for byte")
    func oneSided() {
        func merged(_ base: String?, _ ours: String?, _ theirs: String?, path: String = "a.md") -> String {
            switch SharedFileMerge.merge(
                path: path, base: base.map { Data($0.utf8) }, ours: ours.map { Data($0.utf8) }, theirs: theirs.map { Data($0.utf8) },
                appOwnedPaths: ["scripts/csp.ts"]) {
            case .contents(let data): String(decoding: data, as: UTF8.self)
            case .deleted: "deleted"
            case .parts(let merge): "\(merge.questions.count) questions"
            case .wholeFile: "whole file"
            case .appOwned: "app"
            }
        }
        #expect(merged("a\r\n", "a\r\n", "b\r\n") == "b\r\n")
        #expect(merged("a\r\n", "b\r\n", "a\r\n") == "b\r\n")
        #expect(merged("a", "a", nil) == "deleted")
        #expect(merged(nil, "b", nil) == "b")
        #expect(merged("a", "b", nil) == "whole file")
        #expect(merged("a", nil, "b") == "whole file")
        #expect(merged(nil, "a", "b") == "whole file")
        #expect(merged("a\0", "b\0", "c\0", path: "a.png") == "whole file")
        #expect(merged("a", "b", "c") == "1 questions")
        #expect(merged("a\n\nb\n", "a\r\n\r\nB\r\n", "A\n\nb\n") == "A\n\nB\n")
        #expect(merged("a\n", "a\r\n", "b\n") == "b\n")
        #expect(merged("1", "2", "3", path: "package-lock.json") == "app")
        #expect(merged("1", "2", "3", path: "scripts/csp.ts") == "app")
        #expect(merged("1", "1", "3", path: "scripts/csp.ts") == "3")
    }

    // MARK: Every kind of file

    @Test("every text of the template is read and written again without a change, and no kind falls back to lines")
    func templateRoundTrip() throws {
        let root = try templateRoot()
        var counts: [String: Int] = [:]
        for folder in ["src", "public", "data", "packs", "looks", "integrations", "emdash/src"] {
            let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                if file.lastPathComponent == "node_modules" { files?.skipDescendants() }
                let kind = file.pathExtension
                guard ["md", "mdx", "astro", "html", "svg", "json", "css"].contains(kind),
                      let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let node: MergeNode? = switch kind {
                case "md", "mdx": MergeReader.markdown(text)
                case "astro": MergeReader.astro(text)
                case "json": MergeReader.json(text)
                case "css": MergeReader.styleSheet(text)
                default: MergeReader.markup(text)
                }
                #expect(node != nil, "\(file.path)")
                #expect(node?.text ?? text == text, "\(file.path)")
                counts[kind, default: 0] += 1
            }
        }
        #expect(["md", "astro", "svg", "json", "css"].allSatisfy { counts[$0, default: 0] > 3 }, "\(counts)")
    }

    /// Makes random changes for two people and checks what must always hold.
    @Test("with any changes, nobody's new text is lost, and one person's changes alone stay as they are", arguments: 0..<40)
    func randomChanges(seed: Int) {
        var random = SplitMix(state: UInt64(seed))
        let samples = [("a.md", Self.post), ("a.astro", Self.page), ("a.ts", "const a = 1;\nconst b = 2;\n\nconst c = 3;\nconst d = 4;\n")]
        let (path, base) = samples[seed % samples.count]
        func changed(_ name: String) -> (text: String, added: [String]) {
            var lines = base.components(separatedBy: "\n")
            var added: [String] = []
            for number in 0..<Int.random(in: 1...4, using: &random) {
                // Inside the page's text, so that the file stays one that can be read.
                let inText = lines.indices.filter { index in
                    let line = lines[index].trimmingCharacters(in: .whitespaces)
                    return ["We ", "Bring", "- ", "<p>", "const", "<Card", "title:"].contains { line.hasPrefix($0) }
                }
                guard let index = inText.randomElement(using: &random) else { break }
                let word = "\(name)\(number)"
                switch Int.random(in: 0..<3, using: &random) {
                case 0:
                    lines.remove(at: index)
                case 1:
                    lines[index] = lines[index].replacingOccurrences(of: #"[A-Za-z0-9]+(\.?"?;?(</p>|/>)?)$"#, with: "\(word)$1", options: .regularExpression)
                    added.append(word)
                default:
                    let indent = String(lines[index].prefix { $0 == " " })
                    lines.insert(contentsOf: path == "a.md" ? [indent + "- \(word)"] : path == "a.ts" ? ["let \(word);"] : ["\(indent)<p>\(word)</p>"], at: index)
                    added.append(word)
                }
            }
            let text = lines.joined(separator: "\n")
            return (text, added.filter(text.contains))
        }
        let ours = changed("mine"), theirs = changed("yours")
        #expect(Self.merge(path, base, ours.text, base).mergedText == ours.text)
        #expect(Self.merge(path, base, base, theirs.text).mergedText == theirs.text)
        #expect(Self.merge(path, base, ours.text, ours.text).mergedText == ours.text)

        let merge = Self.merge(path, base, ours.text, theirs.text)
        let all = merge.text { _ in .ours } + merge.text { _ in .theirs }
        for word in ours.added + theirs.added { #expect(all.contains(word), "\(word) is lost in:\n\(all)") }
        #expect(Self.merge(path, base, theirs.text, ours.text).questions.count == merge.questions.count)
        // Merging the result with either version again changes nothing.
        let result = merge.text { _ in .theirs }
        #expect(Self.merge(path, theirs.text, result, theirs.text).mergedText == result)
    }

    /// Two people change, move, delete and add whole paragraphs or colors.
    @Test("a part that nobody changed or deleted is there once, whatever the answers are", arguments: 0..<100)
    func movedParts(seed: Int) {
        var random = SplitMix(state: UInt64(seed))
        let isStyle = seed % 2 == 0
        let start = (0..<8).map { isStyle ? "--c\($0): \($0)px" : "Part \($0) of this page has words." }
        func file(_ parts: [String]) -> String {
            isStyle ? ":root {\n" + parts.map { "  \($0);\n" }.joined() + "}\n" : parts.joined(separator: "\n\n") + "\n"
        }
        func changed(_ name: String) -> [String] {
            var parts = start
            for number in 0..<Int.random(in: 1...4, using: &random) {
                let index = Int.random(in: parts.indices, using: &random), other = Int.random(in: parts.indices, using: &random)
                switch Int.random(in: 0..<4, using: &random) {
                case 0: parts.remove(at: index)
                case 1: parts[index] += isStyle ? " \(name)" : " And \(name)."
                case 2: parts.insert(parts.remove(at: index), at: min(other, parts.count))
                default: parts.insert(isStyle ? "--\(name)\(number): 1px" : "\(name) wrote this \(number).", at: index)
                }
            }
            return parts
        }
        let ours = changed("mine"), theirs = changed("yours")
        let path = isStyle ? "a.css" : "a.md"
        let merge = Self.merge(path, file(start), file(ours), file(theirs))
        // A new text in the place of an old one that the other person changed is an answer to a question.
        let asked = merge.questions.flatMap { [$0.ours, $0.theirs] }
        let kept = start.filter { ours.contains($0) && theirs.contains($0) }
            + (ours + theirs).filter { ($0.hasPrefix("mine") || $0.hasPrefix("yours")) && !$0.contains("And") && !asked.contains($0) }
        for choice in SharedTextMerge.Choice.allCases {
            let text = merge.text { _ in choice }
            for part in kept {
                let count = text.components(separatedBy: isStyle ? "  \(part);\n" : part).count - 1
                #expect(count == 1, "\(part) is there \(count) times in:\n\(text)")
            }
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }
}
