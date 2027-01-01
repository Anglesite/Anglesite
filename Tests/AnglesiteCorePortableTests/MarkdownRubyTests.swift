import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Readings in a post")
struct MarkdownRubyTests {
    /// `[` and `]` are the ends of the selection, or `|` is the caret.
    private func ruby(_ marked: String, isWholeFile: Bool = false) -> (MarkdownRuby?, String) {
        let text = marked.replacingOccurrences(of: "⟦", with: "").replacingOccurrences(of: "⟧", with: "")
        let whole = marked as NSString
        let start = whole.range(of: "⟦").location
        let end = whole.range(of: "⟧").location - 1
        return (MarkdownRuby(in: text as NSString, selection: NSRange(location: start, length: end - start), isWholeFile: isWholeFile), text)
    }

    private func changed(_ marked: String, _ readings: [(String, String)]?) -> String? {
        let (ruby, text) = ruby(marked)
        guard let edit = ruby?.edit(readings?.map { RubyReading(text: $0.0, value: $0.1) }) else { return nil }
        #expect(edit.caret <= edit.range.location + (edit.replacement as NSString).length)
        return (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    @Test("a new reading, and one for each character")
    func new() throws {
        let found = try #require(ruby("昨日、⟦東京⟧に行った。").0)
        #expect(found.text == "東京" && found.readings.isEmpty && found.characters == ["東", "京"])
        #expect(changed("昨日、⟦東京⟧に行った。", [("東京", "とうきょう")]) == "昨日、<ruby>東京<rt>とうきょう</rt></ruby>に行った。")
        #expect(changed("昨日、⟦東京 ⟧に", [("東", "とう"), ("京", "きょう")]) == "昨日、<ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby> に")
        #expect(changed("⟦取り⟧", [("取", "と"), ("り", "")]) == "<ruby>取<rt>と</rt>り<rt></rt></ruby>")
        #expect(changed("⟦東京⟧", [("大阪", "おおさか")]) == nil)
        #expect(changed("⟦東京⟧", nil) == nil)
    }

    /// Checked with the site's own Markdown: each result shows the same bold words as before.
    @Test("the marks of a format go inside, where they stay marks", arguments: [
        ("**⟦東京⟧**です", "<ruby>**東京**<rt>よ</rt></ruby>です"),
        ("⟦**東京**⟧です", "<ruby>**東京**<rt>よ</rt></ruby>です"),
        ("**⟦東京⟧都**です", "<ruby>**東京**<rt>よ</rt></ruby>**都**です"),
        ("は**大⟦東京⟧**です", "は**大**<ruby>**東京**<rt>よ</rt></ruby>です"),
        ("**大⟦東京⟧都**です", "**大<ruby>東京<rt>よ</rt></ruby>都**です"),
        ("**大*⟦東京⟧***です", "**大**<ruby>***東京***<rt>よ</rt></ruby>です"),
        ("***⟦東京⟧**都*です", "<ruby>***東京***<rt>よ</rt></ruby>*都*です"),
        ("**_⟦東京⟧_**。", "<ruby>**_東京_**<rt>よ</rt></ruby>。"),
        // These are no marks, so they stay where they are.
        ("**大_⟦東京⟧_**です", "**大_<ruby>東京<rt>よ</rt></ruby>_**です"),
        ("**_⟦東京⟧_**です", "<ruby>**_東京_**<rt>よ</rt></ruby>です"),
        ("2*3 **⟦東京⟧**です", "2*3 <ruby>**東京**<rt>よ</rt></ruby>です"),
        ("**大**⟦東京⟧**都**", "**大**<ruby>東京<rt>よ</rt></ruby>**都**"),
        ("~~⟦東京⟧~~です", "<ruby>~~東京~~<rt>よ</rt></ruby>です"),
        ("[⟦東京⟧の話](/a)", "[<ruby>東京<rt>よ</rt></ruby>の話](/a)"),
        ("* ⟦東京⟧", "* <ruby>東京<rt>よ</rt></ruby>"),
    ])
    func formats(marked: String, expected: String) throws {
        #expect(changed(marked, [("東京", "よ")]) == expected)
        // And off again, as it was.
        let ruby = try #require(MarkdownRuby(in: expected as NSString, selection: (expected as NSString).range(of: "東京"), isWholeFile: false))
        let edit = try #require(ruby.edit(nil))
        let plain = marked.replacingOccurrences(of: "⟦", with: "").replacingOccurrences(of: "⟧", with: "")
        #expect((expected as NSString).replacingCharacters(in: edit.range, with: edit.replacement) == plain)
    }

    @Test("each character keeps the format")
    func formatOnEach() {
        #expect(changed("**⟦東京⟧**", [("東", "とう"), ("京", "きょう")]) == "<ruby>**東**<rt>とう</rt>**京**<rt>きょう</rt></ruby>")
        #expect(changed("<ruby>**東**<rt>とう</rt>**⟦京⟧**<rt>きょう</rt></ruby>", [("東京", "とうきょう")]) == "<ruby>**東京**<rt>とうきょう</rt></ruby>")
    }

    @Test("a change keeps the brackets and the other marks")
    func existing() throws {
        let text = "a <ruby>漢<rp>（</rp><rt>か⟦⟧ん</rt><rp>）</rp>字<rp>[</rp><rt>じ</rt><rp>]</rp></ruby> b"
        let found = try #require(ruby(text).0)
        #expect(found.readings == [.init(text: "漢", value: "かん"), .init(text: "字", value: "じ")])
        #expect(changed(text, [("漢", "カン"), ("字", "ジ")]) == "a <ruby>漢<rp>（</rp><rt>カン</rt><rp>）</rp>字<rp>[</rp><rt>ジ</rt><rp>]</rp></ruby> b")
        #expect(changed(text, [("漢字", "kanji")]) == "a <ruby>漢字<rp>（</rp><rt>kanji</rt><rp>）</rp></ruby> b")
        #expect(changed(text, nil) == "a 漢字 b")

        let mixed = "<ruby>**東**京⟦⟧<rt>とうきょう</rt></ruby>"
        #expect(ruby(mixed).0?.characters == ["東京"])
        #expect(changed(mixed, [("東京", "x")]) == "<ruby>**東**京<rt>x</rt></ruby>")
        #expect(changed(mixed, nil) == "**東**京")
    }

    @Test("a reading is text, also with a star or a tag in it")
    func escapes() throws {
        let text = try #require(changed("⟦東京⟧", [("東京", #"a*b_c <d> & \e"#)]))
        #expect(text == #"<ruby>東京<rt>a\*b\_c &lt;d&gt; &amp; \\e</rt></ruby>"#)
        #expect(MarkdownRuby(in: text as NSString, selection: NSRange(location: 7, length: 0), isWholeFile: false)?.readings.first?.value == #"a*b_c <d> & \e"#)
    }

    @Test("there is no place for a reading", arguments: [
        "東京⟦⟧", "⟦ ⟧東京", "⟦東\n京⟧", "`⟦東京⟧`", "```\n⟦東京⟧\n```", "[a](/⟦東京⟧)", "![⟦東京⟧](/a.png)", "<a title=\"⟦東京⟧\">", "⟦東**京**⟧",
        "⟦東`京`⟧", "<ruby>⟦東⟧<rt>a</rt><rt>b</rt></ruby>", "<ruby><rb>⟦東⟧</rb><rt>a</rt></ruby>", "<ruby>⟦東⟧<rt>&eacute;</rt></ruby>",
    ])
    func refuses(marked: String) {
        #expect(ruby(marked).0 == nil)
    }

    @Test("not in the frontmatter of a file")
    func frontmatter() {
        #expect(ruby("---\ntitle: ⟦東京⟧\n---\n東京", isWholeFile: true).0 == nil)
        #expect(ruby("---\ntitle: a\n---\n⟦東京⟧", isWholeFile: true).0 != nil)
    }

    @Test("text for places without HTML has each reading in brackets", arguments: [
        ("<ruby>東京<rt>とうきょう</rt></ruby>は", "東京(とうきょう)は"),
        ("<ruby>**東**<rt>とう</rt>**京**<rt>きょう</rt></ruby>は", "**東****京**(とうきょう)は"),
        ("<ruby>漢<rp>（</rp><rt>かん</rt><rp>）</rp>字<rp>（</rp><rt>じ</rt><rp>）</rp></ruby>", "漢字（かんじ）"),
        ("<ruby>取<rt>と</rt>り<rt></rt></ruby>", "取り(とり)"),
        ("<ruby>食<rt>た</rt>べる</ruby>", "食べる(たべる)"),
        ("`<ruby>a<rt>b</rt></ruby>` <ruby>x</ruby>", "`<ruby>a<rt>b</rt></ruby>` x"),
    ])
    func brackets(text: String, expected: String) {
        #expect(MarkdownRuby.withBrackets(text) == expected)
    }

    @Test("a post's plain text and its text for followers have the readings in brackets")
    func elsewhere() throws {
        #expect(SiteContentChunker.plainText(markdown: "# A\n\n<ruby>東京<rt>とうきょう</rt></ruby>は*大きい*。") == "A\n\n東京(とうきょう)は大きい。")
        #expect(SiteContentChunker.plainText(astro: "<p><ruby>東京<rt>とうきょう</rt></ruby>は大きい。</p>") == "東京(とうきょう)は大きい。")
    }
}
