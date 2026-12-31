// Tests/AnglesiteCoreTests/PageTitleEditorTests.swift
import Testing
@testable import AnglesiteCore

@Suite("PageTitleEditor")
struct PageTitleEditorTests {
    private func ok(_ r: Result<String, PageTitleEditor.RewriteError>) -> String {
        guard case let .success(s) = r else { Issue.record("expected success, got \(r)"); return "" }
        return s
    }

    @Test("markdown: replaces an existing frontmatter title")
    func mdReplace() {
        let src = "---\ntitle: \"Old\"\npubDate: 2026-01-01\n---\n\nBody\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "md", newTitle: "New"))
        #expect(out == "---\ntitle: \"New\"\npubDate: 2026-01-01\n---\n\nBody\n")
    }

    @Test("markdown: inserts title when frontmatter has none")
    func mdInsert() {
        let src = "---\npubDate: 2026-01-01\n---\n\nBody\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "mdx", newTitle: "New"))
        #expect(out == "---\ntitle: \"New\"\npubDate: 2026-01-01\n---\n\nBody\n")
    }

    @Test("markdown: synthesizes a frontmatter block when absent")
    func mdSynthesize() {
        let src = "Just body, no frontmatter.\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "markdown", newTitle: "New"))
        #expect(out == "---\ntitle: \"New\"\n---\n\nJust body, no frontmatter.\n")
    }

    @Test("astro: replaces a double-quoted title attribute, preserving the rest")
    func astroDouble() {
        let src = "---\nimport BaseLayout from \"../layouts/BaseLayout.astro\";\n---\n\n<BaseLayout title=\"Old Home\" description=\"d\">\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "astro", newTitle: "New Home"))
        #expect(out.contains("title=\"New Home\""))
        #expect(out.contains("description=\"d\""))
        #expect(!out.contains("Old Home"))
    }

    @Test("astro: replaces a single-quoted title attribute")
    func astroSingle() {
        let src = "<BaseLayout title='Old' />"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "astro", newTitle: "New"))
        #expect(out.contains("title='New'"))
    }

    @Test("html: replaces a title attribute")
    func htmlAttr() {
        let src = "<x title=\"Old\">"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "html", newTitle: "New"))
        #expect(out == "<x title=\"New\">")
    }

    @Test("astro: no title attribute → noEditableLocation")
    func astroNoAttr() {
        let r = PageTitleEditor.rewrite(contents: "<BaseLayout description=\"d\" />", fileExtension: "astro", newTitle: "New")
        #expect(r == .failure(.noEditableLocation))
    }

    @Test("empty or whitespace title → emptyTitle for any type")
    func empty() {
        #expect(PageTitleEditor.rewrite(contents: "---\ntitle: \"x\"\n---\n", fileExtension: "md", newTitle: "  ") == .failure(.emptyTitle))
        #expect(PageTitleEditor.rewrite(contents: "<a title=\"x\">", fileExtension: "astro", newTitle: "") == .failure(.emptyTitle))
    }

    @Test("markdown: YAML-escapes quotes and backslashes")
    func mdEscape() {
        let out = ok(PageTitleEditor.rewrite(contents: "---\ntitle: \"x\"\n---\n", fileExtension: "md", newTitle: "a\"b\\c"))
        #expect(out.contains("title: \"a\\\"b\\\\c\""))
    }

    @Test("astro: the title has no entities, because a component would show them")
    func astroEscape() {
        func title(_ new: String, in src: String = "<Layout title=\"x\">") -> String {
            ok(PageTitleEditor.rewrite(contents: src, fileExtension: "astro", newTitle: new))
        }
        #expect(title("Tom & Co <b>") == "<Layout title=\"Tom & Co <b>\">")
        #expect(title("Tom & \"Jerry\"") == "<Layout title='Tom & \"Jerry\"'>")
        #expect(title("Joe's \"Best\" Blog") == #"<Layout title={"Joe's \"Best\" Blog"}>"#)
        #expect(title("New", in: #"<Layout title={ "Joe's \"Best\" Blog" } lang="en">"#) == "<Layout title=\"New\" lang=\"en\">")
        #expect(title("Joe's", in: "<Layout title='x'>") == "<Layout title=\"Joe's\">")
    }

    @Test("html: escapes the title value, preserving quote style")
    func htmlEscape() {
        let out = ok(PageTitleEditor.rewrite(contents: "<a title=\"x\">", fileExtension: "html", newTitle: "Tom & \"Jerry\" <b>"))
        // Double-quoted delimiter: escape &, <, and the " delimiter; ' may stay literal.
        #expect(out == "<a title=\"Tom &amp; &quot;Jerry&quot; &lt;b&gt;\">")
    }

    @Test("a title that is another value of a script stays", arguments: ["title={post.title}", "title={`Hi`}", "title={\"a\" + b}"])
    func astroExpression(_ attribute: String) {
        #expect(PageTitleEditor.rewrite(contents: "<L \(attribute) />", fileExtension: "astro", newTitle: "New") == .failure(.noEditableLocation))
    }

    // MARK: - Round-trip tests (Fix 1: Frontmatter.unquote decodes YAML escapes)

    @Test("round-trip: markdown with quotes and backslashes survives write→parse")
    func roundTripMarkdownEscapes() {
        let originalTitle = "a\"b\\c&more"
        let src = "---\ntitle: \"old\"\n---\nbody\n"
        let rewritten = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "md", newTitle: originalTitle))
        // Frontmatter.parse should now decode the YAML escapes and return the original title.
        let parsed = Frontmatter.parse(rewritten)
        #expect(parsed["title"] == .string(originalTitle))
    }

    @Test("round-trip: title with only backslash survives write→parse")
    func roundTripBackslash() {
        let originalTitle = "a\\b"
        let src = "---\ntitle: \"x\"\n---\n"
        let rewritten = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "md", newTitle: originalTitle))
        let parsed = Frontmatter.parse(rewritten)
        #expect(parsed["title"] == .string(originalTitle))
    }

    // MARK: - Missing coverage: mdoc extension and unknown extension

    @Test("mdoc: replaces frontmatter title (mdoc is a markdown-family extension)")
    func mdocReplace() {
        let src = "---\ntitle: \"Old\"\n---\nBody\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "mdoc", newTitle: "New"))
        #expect(out.contains("title: \"New\""))
    }

    @Test("unknown extension → noEditableLocation")
    func unknownExtension() {
        let r = PageTitleEditor.rewrite(contents: "---\ntitle: \"x\"\n---\n", fileExtension: "txt", newTitle: "New")
        #expect(r == .failure(.noEditableLocation))
    }

    // MARK: - CRLF line endings

    @Test("markdown CRLF: updates the title in place, no duplicate block, CRLF preserved")
    func mdCRLF() {
        let src = "---\r\ntitle: \"Old\"\r\npubDate: 2026-01-01\r\n---\r\n\r\nBody\r\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "md", newTitle: "New"))
        // Title updated, parses back, and exactly one frontmatter block (no duplicate prepend).
        #expect(Frontmatter.parse(out)["title"] == .string("New"))
        #expect(out.components(separatedBy: "---").count == 3)
        // Line endings preserved (no bare LF introduced).
        #expect(!out.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(out.contains("pubDate: 2026-01-01"))
    }

    // MARK: - lineKey matches top-level keys only

    @Test("markdown: a `title:` substring inside another field's value is not mistaken for the key")
    func mdTitleSubstringInValue() {
        let src = "---\ndescription: \"has a title: suffix\"\ntitle: \"Old\"\n---\n\nBody\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "md", newTitle: "New"))
        #expect(Frontmatter.parse(out)["title"] == .string("New"))
        // The description value is untouched.
        #expect(out.contains("description: \"has a title: suffix\""))
    }

    // MARK: - Characterization: fence and key edges shared with `Frontmatter`

    @Test("markdown: unterminated fence → treated as no frontmatter, fresh block prepended")
    func mdUnterminatedFence() {
        let src = "---\ntitle: \"Old\"\nno closing fence\n"
        let out = ok(PageTitleEditor.rewrite(contents: src, fileExtension: "md", newTitle: "New"))
        #expect(out == "---\ntitle: \"New\"\n---\n\n" + src)
    }

    @Test("markdown: empty frontmatter block gains a title line")
    func mdEmptyBlock() {
        let out = ok(PageTitleEditor.rewrite(contents: "---\n---\nBody\n", fileExtension: "md", newTitle: "New"))
        #expect(out == "---\ntitle: \"New\"\n---\nBody\n")
    }

    @Test("markdown: newline inside the new title is escaped, keeping the file parseable")
    func mdNewlineInTitle() {
        let out = ok(PageTitleEditor.rewrite(
            contents: "---\ntitle: \"x\"\n---\nBody\n", fileExtension: "md", newTitle: "line1\nline2"))
        #expect(out.contains("title: \"line1\\nline2\""))
        #expect(Frontmatter.parse(out)["title"] == .string("line1\nline2"))
    }

    @Test("markdown: `title :` and `\"title\":` are the title, so the edit replaces that line (#2811)")
    func mdOtherKeyForms() {
        // A second `title:` line would stop the site's build: YAML allows each key once.
        for line in ["title : \"Old\"", "\"title\": Old", "'title' : Old"] {
            let out = ok(PageTitleEditor.rewrite(
                contents: "---\n\(line)\ntags: []\n---\nBody\n", fileExtension: "md", newTitle: "New"))
            #expect(out == "---\ntitle: \"New\"\ntags: []\n---\nBody\n")
        }
    }
}
