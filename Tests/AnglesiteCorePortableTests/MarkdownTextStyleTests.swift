import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Copy Style and Paste Style in Markdown")
struct MarkdownTextStyleTests {
    /// `text` with `«` and `»` around what is selected, or `|` at the caret.
    private func read(_ text: String) -> (text: String, selection: NSRange) {
        let marked = text as NSString
        let caret = marked.range(of: "|")
        if caret.length > 0 { return (marked.replacingCharacters(in: caret, with: ""), NSRange(location: caret.location, length: 0)) }
        let start = marked.range(of: "«").location, end = marked.range(of: "»").location - 1
        return (text.filter { $0 != "«" && $0 != "»" }, NSRange(location: start, length: end - start))
    }

    private func paste(_ style: Set<String>, in marked: String, isWholeFile: Bool = false) -> String? {
        let (text, selection) = read(marked)
        guard let edit = MarkdownTextStyle.apply(style, to: selection, in: text as NSString, isWholeFile: isWholeFile) else { return nil }
        let result = NSMutableString(string: text)
        result.replaceCharacters(in: edit.range, with: edit.replacement)
        if edit.selection.length == 0 {
            result.insert("|", at: edit.selection.location)
        } else {
            result.insert("»", at: NSMaxRange(edit.selection))
            result.insert("«", at: edit.selection.location)
        }
        return result as String
    }

    @Test("Paste Style writes the marks", arguments: [
        ("One «two» three", ["strong"], "One **«two»** three"),
        ("One «two» three", ["strong", "em", "s"], nil),
        ("One **«two»** three", [], "One «two» three"),
        ("One **two «three» four** five", [], "One **two** «three» **four** five"),
        ("One **two «three» four** five", ["em"], "One **two** *«three»* **four** five"),
        ("One «two *three* four» five", ["strong"], "One **«two three four»** five"),
        ("«A [link](https://a.b/c_d_e) here»", ["strong"], "**«A [link](https://a.b/c_d_e) here»**"),
        ("«Run `a * b` now»", ["em"], "*«Run `a * b` now»*"),
        ("One« two »three", ["strong"], "One« **two** »three"),
        ("2 \\* 3 «is» 6 * 7", ["strong"], "2 \\* 3 **«is»** 6 * 7"),
        ("A _small_ «word»", ["em"], "A _small_ _«word»_"),
        ("~~«gone»~~", ["s", "strong"], nil),
        ("ca«fé 🎉»!", ["strong"], "ca**«fé 🎉»**!"),
    ] as [(String, [String], String?)])
    func writesMarks(marked: String, style: [String], expected: String?) throws {
        let result = paste(Set(style), in: marked)
        guard let expected else {
            // More than one form is correct: reading it again must give the style.
            let (text, selection) = read(try #require(result))
            #expect(MarkdownTextStyle.formats(at: selection, in: text as NSString, isWholeFile: false) == Set(style))
            return
        }
        #expect(result == expected)
    }

    @Test("a mark is around all of an HTML element or in it, as Ruby Annotation… has it", arguments: [
        ("昨日、<ruby>«東京»<rt>とう</rt></ruby>に", ["strong"], "昨日、<ruby>**«東京»**<rt>とう</rt></ruby>に"),
        ("昨日、«<ruby>東京<rt>とう</rt></ruby>»に", ["strong"], "昨日、«<ruby>**東京**<rt>とう</rt></ruby>»に"),
        ("昨日、<ruby>東«京<rt>と»う</rt></ruby>に", ["em"], "昨日、«<ruby>*東京*<rt>とう</rt></ruby>»に"),
        ("昨日、«<ruby>**東京**<rt>とう</rt></ruby>»に", [], "昨日、«<ruby>東京<rt>とう</rt></ruby>»に"),
        // One part of a text with a reading for each part, or all of it.
        ("昨日、<ruby>東<rt>a</rt>«京»<rt>b</rt></ruby>に", ["strong"], "昨日、<ruby>東<rt>a</rt>**«京»**<rt>b</rt></ruby>に"),
        ("In <ruby>東<rt>a</rt>«京»<rt>b</rt></ruby> now", ["strong"], "In <ruby>東<rt>a</rt>**«京»**<rt>b</rt></ruby> now"),
        ("昨日«<ruby>東<rt>a</rt>京<rt>b</rt></ruby>に»は", ["strong"], "昨日«<ruby>**東**<rt>a</rt>**京**<rt>b</rt></ruby>**に»**は"),
        // A mark around the element, and another style in it.
        ("**A <kbd>«key»</kbd> b**", ["em"], "**A** <kbd>*«key»*</kbd> **b**"),
        ("**A <kbd>k«e»y</kbd> b**", [], "**A** <kbd>**k**«e»**y**</kbd> **b**"),
        ("**In <ruby>«東京»<rt>b</rt></ruby> now**", ["em"], "**In** <ruby>*«東京»*<rt>b</rt></ruby> **now**"),
        ("**昨日、<ruby>東<rt>a</rt>«京»<rt>b</rt></ruby>に**", [], "**昨日、**<ruby>**東**<rt>a</rt>«京»<rt>b</rt></ruby>**に**"),
        ("**A [«link»](https://a.b) b**", ["em"], "**A** [*«link»*](https://a.b) **b**"),
        ("In <ruby>東«京<rt>x</rt></ruby> no»w", ["strong"], "In **«<ruby>東京<rt>x</rt></ruby> no»**w"),
        ("「<ruby>«東»<rp>(</rp><rt>x</rt><rp>)</rp></ruby>に", ["em"], "「<ruby>*«東»*<rp>(</rp><rt>x</rt><rp>)</rp></ruby>に"),
        ("A <kbd>k«ey</kbd> and» more", ["strong"], "A **«<kbd>key</kbd> and»** more"),
        ("The <math><mi>«x»</mi></math> here", ["strong"], "The **«<math><mi>x</mi></math>»** here"),
        ("A «line<br>and» more", ["strong"], "A **«line<br>and»** more"),
    ] as [(String, [String], String)])
    func elementsStayWhole(marked: String, style: [String], expected: String) {
        #expect(paste(Set(style), in: marked) == expected)
    }

    @Test("a caret means all of the block, without the marks before it", arguments: [
        ("# Ti|tle", "# **Ti|tle**"),
        ("- [ ] on|e\n- two", "- [ ] **on|e**\n- two"),
        ("> quo|ted", "> **quo|ted**"),
        ("First.\n\nOne\ntw|o.\n\nLast.", "First.\n\n**One\ntw|o.**\n\nLast."),
        ("|One", "**|One**"),
        ("One|", "**One|**"),
    ])
    func aCaretMeansTheBlock(marked: String, expected: String) {
        #expect(paste(["strong"], in: marked) == expected)
    }

    @Test("each block of a long selection gets its own marks, and the rest of the text stays")
    func manyBlocks() {
        #expect(paste(["em"], in: "A «b.\n\n- c\n- d\n\ne» f") == "A *«b.*\n\n- *c*\n- *d*\n\n*e»* f")
    }

    @Test("nothing changes in code, in a table, in the frontmatter, or where the style is there already", arguments: [
        "```\nco|de\n```", "| a | b |\n|---|---|\n| «c» | d |", "**«bold»**", "«\n\n»",
    ])
    func changesNothing(marked: String) {
        #expect(paste(["strong"], in: marked) == nil)
        #expect(paste(["strong"], in: "---\nti«tl»e: a\n---\n", isWholeFile: true) == nil)
    }

    @Test("a mark is in a link's text, or around the whole link")
    func links() {
        #expect(paste(["strong"], in: "A [li«nk](https://a.b) he»re") == "A **«[link](https://a.b) he»**re")
        #expect(paste(["em"], in: "A [li«n»k](https://a.b) here") == "A [li*«n»*k](https://a.b) here")
        #expect(paste(["strong"], in: "A [«link»](https://a.b)") == "A [**«link»**](https://a.b)")
    }

    @Test("Copy Style takes the formats of the first character, or of the one before the caret", arguments: [
        ("One **«two»**", ["strong"]), ("One «**two**»", ["strong"]), ("One *two|* three", ["em"]),
        ("One ***two*** ~~th|ree~~", ["s"]), ("***«two»***", ["strong", "em"]), ("snake_ca|se_name", []),
        ("2 * 3| * 4", []), ("`**a|**`", []), ("**a|", []), ("__o|ne__", ["strong"]), ("|**one**", ["strong"]),
        ("「<ruby>**東京**<rt>とう</rt></ruby>|に", ["strong"]), ("«<ruby>*東*<rt>とう</rt></ruby>»に", ["em"]),
        ("<ruby>**東**<rt>a</rt>«京»<rt>b</rt></ruby>に", []), ("<ruby>**東**<rt>a</rt>*京*<rt>b</rt></ruby>|に", ["em"]),
        ("<ruby>**東**<rt>«a»</rt>*京*<rt>b</rt></ruby>に", ["strong"]), ("A «<kbd>*key*</kbd>»", ["em"]),
        ("«<math><mi>x</mi></math> y»", []), ("**«<math><mi>x</mi></math>»** y", ["strong"]),
    ])
    func copies(marked: String, expected: [String]) {
        let (text, selection) = marked.contains("**a|**`") ? ("`**a**`", NSRange(location: 4, length: 0)) : read(marked)
        #expect(MarkdownTextStyle.formats(at: selection, in: text as NSString, isWholeFile: false) == Set(expected))
    }

    @Test("Copy Style has nothing to copy in code")
    func copiesNothingFromCode() {
        #expect(MarkdownTextStyle.formats(at: NSRange(location: 5, length: 0), in: "```\ncode\n```", isWholeFile: false) == nil)
    }
}
