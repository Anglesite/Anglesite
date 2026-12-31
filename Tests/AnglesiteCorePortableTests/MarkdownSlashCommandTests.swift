import AnglesiteCore
import Foundation
import Testing

/// #2831: the `/` menu in a post. `|` is the caret, before and after.
struct MarkdownSlashCommandTests {
    private func command(_ marked: String, isWholeFile: Bool = true) -> (text: NSString, command: MarkdownSlashCommand?) {
        let caret = (marked as NSString).range(of: "|").location
        let text = marked.replacingOccurrences(of: "|", with: "") as NSString
        return (text, MarkdownSlashCommand(in: text, caret: caret, isWholeFile: isWholeFile))
    }

    private func choose(_ id: String, _ marked: String) throws -> String {
        let (text, command) = command(marked)
        let found = try #require(command)
        let edit = try #require(found.edit(choosing: id, in: text))
        let result = text.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        return result.replacingCharacters(in: NSRange(location: edit.caret, length: 0), with: "|")
    }

    @Test("a / at the start of a line or after a space is a command", arguments: [
        ("/|", ""), ("/he|", "he"), ("Text /|", ""), ("One\n\n- /li|", "li"), ("é😀 /Ü|", "Ü"), ("`code` /q|", "q"),
        ("---\ntitle: A\n---\n/h|", "h"), ("```\na\n```\n/h|", "h"),
    ])
    func finds(marked: String, query: String) throws {
        let (text, found) = command(marked)
        let command = try #require(found)
        #expect(command.query == query)
        #expect(text.substring(with: command.range) == "/" + query)
    }

    @Test("other slashes aren't", arguments: [
        "|/", "and/|", "and/or|", "https://a.test/|", "/a/|", "/a b|", "text|", "`/|", "`a /b|",
        "```sh\ncd /|", "~~~\n/|\n~~~", "````\n```\n/|", "---\npath: /|\n---\n", "a/|b",
    ])
    func ignores(marked: String) {
        #expect(command(marked).command == nil)
    }

    @Test("a body that starts with a divider has no frontmatter", arguments: ["---\n\n/|", "---\n\nText\n\n/|", "---\n/|\n---"])
    func findsUnderADivider(marked: String) {
        #expect(command(marked, isWholeFile: false).command != nil)
    }

    @Test("a new item has the mark of the list that it is in", arguments: [
        ("ul", "* a\n/|", "* a\n* |"),
        ("ul", "/|\n+ a", "+ |\n+ a"),
        ("ul", "* a\n  - b\n\n/|", "* a\n  - b\n\n* |"),
        ("ul", "* a\n\nText\n\n/|", "* a\n\nText\n\n- |"),
        ("ol", "1) a\n/|\n3) c", "1) a\n2) |\n3) c"),
        ("ol", "1. a\n   - b\n/|", "1. a\n   - b\n2. |"),
        ("ol", "1. a\n   /|", "1. a\n   1. |"),
        ("ol", "1. a\n\t2. /|", "1. a\n\t1. |"),
        ("ol", "1. a\n\t1. b\n\t/|", "1. a\n\t1. b\n\t2. |"),
    ])
    func continuesTheList(id: String, marked: String, expected: String) throws {
        #expect(try choose(id, marked) == expected)
    }

    @Test("a text type changes each line that is selected", arguments: [
        ("ul", "[]Milk", "- Milk"),
        ("ul", "Mi[]lk\nEggs", "- Milk\n\nEggs"),
        ("ul", "[Milk\nEggs\n\nBread]\nMore", "- Milk\n- Eggs\n\n- Bread\n\nMore"),
        ("ol", "A\n[- a\n- b\n]- c", "A\n\n1. a\n2. b\n\n- c"),
        ("p", "[- a\n- b]", "a\n\nb"),
        ("blockquote", "[a\nb]", "> a\n> b"),
        ("h1", "## A []\n", "# A \n"),
        ("h6", "[]", "###### "),
        ("ul", "a\n[\n]b", "a\n\n- \n\nb"),
        ("p", "[Text\n- Milk\n- Eggs]", "Text\n\nMilk\n\nEggs"),
        ("ul", "[- Milk\nEggs]", "- Milk\n- Eggs"),
        ("ul", "[- Milk\n\n* Eggs]", "Milk\n\nEggs"),
        ("ul", "- Mi[]lk", "Milk"),
        ("ol", "[- Milk\n- Eggs]", "1. Milk\n2. Eggs"),
        ("blockquote", "[> a\n> b]", "a\n\nb"),
        ("pre", "a\n[b\n\n  c]\nd", "a\n\n```\nb\n\n  c\n```\n\nd"),
    ])
    func turnsLines(id: String, marked: String, expected: String) throws {
        let start = (marked as NSString).range(of: "[").location, end = (marked as NSString).range(of: "]").location - 1
        let text = marked.replacingOccurrences(of: "[\\[\\]]", with: "", options: .regularExpression) as NSString
        let selection = NSRange(location: start, length: end - start)
        let edit = try #require(MarkdownSlashCommand.turn(selection, into: id, in: text, isWholeFile: true))
        #expect(text.replacingCharacters(in: edit.range, with: edit.replacement) == expected)
    }

    @Test("a text type keeps the caret in its word, and leaves code and frontmatter as they are")
    func turnKeepsPlace() throws {
        let edit = try #require(MarkdownSlashCommand.turn(NSRange(location: 4, length: 0), into: "h2", in: "- Milk", isWholeFile: true))
        #expect(edit.caret == 5)
        for text in ["```\na\n```", "a\n```\nb", "a\n\n| b |\n| - |\n| c |"] {
            let all = NSRange(location: 0, length: (text as NSString).length)
            #expect(MarkdownSlashCommand.turn(all, into: "ul", in: text as NSString, isWholeFile: false) == nil)
        }
        let post = "---\ntitle: A\n---\nText" as NSString
        #expect(MarkdownSlashCommand.turn(NSRange(location: 0, length: 0), into: "ul", in: post, isWholeFile: true) == nil)
        #expect(MarkdownSlashCommand.turn(NSRange(location: 6, length: 0), into: "ul", in: post, isWholeFile: true) == nil)
        #expect(MarkdownSlashCommand.turn(NSRange(location: 20, length: 0), into: "ul", in: post, isWholeFile: true) != nil)
    }

    @Test("the text type at the caret", arguments: [
        ("a[]", "p"), ("", "p"), ("## a[]", "h2"), ("###### []", "h6"), ("#a[]", "p"), ("- a[]", "ul"), ("  12. a[]", "ol"), ("> a[]", "blockquote"),
        ("a\n```\nb[]\n```", "pre"), ("```[]\nb\n```", "pre"), ("```\nb\n```\na[]", "p"),
        ("---\nti[]tle: a\n---\nb", nil), ("---[]\ntitle: a\n---", nil), ("---\ntitle: a\n---\n# b[]", "h1"),
        ("a\n\n---[]", nil), ("* * *[]", nil), ("| a |\n| - |\n| b[] |", nil),
    ] as [(String, String?)])
    func findsTextType(marked: String, type: String?) {
        let caret = (marked as NSString).range(of: "[]").location
        let text = marked.replacingOccurrences(of: "[]", with: "") as NSString
        #expect(MarkdownSlashCommand.textType(at: caret == NSNotFound ? 0 : caret, in: text, isWholeFile: true) == type)
    }

    @Test("a / in a table is only a character", arguments: [
        ("| /", "", true), ("| /", "\n| --- |", false), ("| a |\n| - |\n| b /", "", false), ("| a |\n| - |\n\n/", "", true),
    ])
    func ignoresTables(before: String, after: String, isCommand: Bool) {
        let command = MarkdownSlashCommand(in: (before + after) as NSString, caret: before.utf16.count, isWholeFile: false)
        #expect((command != nil) == isCommand)
    }

    @Test("the line becomes the block, with its text", arguments: [
        ("h2", "/h|", "## |"),
        ("h2", "Hello /h|", "## Hello|"),
        ("h3", "# Hello /| you", "### Hello |you"),
        ("ul", "Milk /|", "- Milk|"),
        ("ul", "  1. Milk /|", "  - Milk|"),
        ("ul", "- [x] Milk /|", "- Milk|"),
        ("ol", "/|", "1. |"),
        ("ol", "1. a\n2. b\n/|", "1. a\n2. b\n3. |"),
        ("blockquote", "/| Words", "> |Words"),
        ("pre", "/|", "```\n|\n```"),
        ("pre", "Text\n- a b /|\nMore", "Text\n\n```\na b|\n```\n\nMore"),
        ("p", "- Milk /|", "Milk|"),
        ("p", "> ## Milk /|\n", "Milk|\n"),
    ])
    func turnsInto(id: String, marked: String, expected: String) throws {
        #expect(try choose(id, marked) == expected)
    }

    @Test("an empty line keeps the block apart from the text next to it", arguments: [
        ("ul", "Text\n/|\nMore", "Text\n\n- |\n\nMore"),
        ("ul", "- a\n/|\n- b", "- a\n- |\n- b"),
        ("ul", "1. a\n   /|", "1. a\n   - |"),
        ("ul", "1. a\n/|", "1. a\n\n- |"),
        ("blockquote", "> a\n/|\nb", "> a\n> |\n\nb"),
        ("p", "- a\n- b /|\n- c", "- a\n\nb|\n\n- c"),
        ("h2", "---\ntitle: A\n---\n/|\n\nText", "---\ntitle: A\n---\n## |\n\nText"),
        ("p", "/|\n---", "|\n\n---"),
    ])
    func keepsApart(id: String, marked: String, expected: String) throws {
        #expect(try choose(id, marked) == expected)
    }

    @Test("a line across the page never makes the text above it a heading", arguments: [
        ("/|", "---\n\n|"),
        ("Text /|", "Text\n\n---\n\n|"),
        ("Text\n/|\nMore", "Text\n\n---\n\n|\n\nMore"),
        ("- Milk /|\n\nMore", "- Milk\n\n---\n\n|\n\nMore"),
    ])
    func dividers(marked: String, expected: String) throws {
        #expect(try choose("hr", marked) == expected)
    }

    @Test("a table goes after the text, with the caret in its first cell", arguments: [
        ("/|", "| | |\n| --- | --- |\n|  |  |"),
        ("Prices /|\nMore", "Prices\n\n| | |\n| --- | --- |\n|  |  |\n\nMore"),
    ])
    func tables(marked: String, expected: String) throws {
        // `|` is also the mark of a table, so compare without the caret.
        let (text, command) = command(marked)
        let found = try #require(command)
        let edit = try #require(found.edit(choosing: "table", in: text))
        let result = text.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        #expect(result as String == expected.replacingOccurrences(of: "| | |", with: "|  |  |"))
        #expect(edit.caret == result.range(of: "|  |").location + 2)
    }

    @Test("the Insert menu adds a new block and keeps the line that is there", arguments: [
        ("h2", "[Text", "Text\n\n## ["),
        ("h2", "One\n[\nTwo", "One\n\n## [\n\nTwo"),
        ("ul", "- [a\n- b", "- a\n- [\n- b"),
        ("p", "O[ne\n\nTwo", "One\n\n[\n\nTwo"),
        ("hr", "One[\nTwo", "One\n\n---\n\n[\n\nTwo"),
        ("h1", "---\ntitle: A\n---\n[", "---\ntitle: A\n---\n# ["),
        ("h2", "Text\n\n| [ | |\n| --- | --- |\n| a | b |\n\nMore", "Text\n\n|  | |\n| --- | --- |\n| a | b |\n\n## [\n\nMore"),
        ("ul", "|a|b|\n|:-|-|\n|[1|2|\n|3|4|", "|a|b|\n|:-|-|\n|1|2|\n|3|4|\n\n- ["),
        ("h2", "a | b[\n\n--- | ---", "a | b\n\n## [\n\n--- | ---"),
    ])
    func inserts(id: String, marked: String, expected: String) throws {
        let caret = (marked as NSString).range(of: "[").location
        let text = marked.replacingOccurrences(of: "[", with: "") as NSString
        let edit = try #require(MarkdownSlashCommand.insert(id, at: caret, in: text, isWholeFile: true))
        let result = text.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        #expect(result.replacingCharacters(in: NSRange(location: edit.caret, length: 0), with: "[") == expected)
    }

    @Test("the Insert menu adds nothing in code or in the frontmatter", arguments: [("---\ntitle: A\n---\n", 0), ("---\ntitle: A\n---\n", 5), ("```\na\n```", 0), ("```\na\n```", 5), ("```\na\n```", 7)])
    func insertsNothing(text: String, caret: Int) {
        #expect(MarkdownSlashCommand.insert("h2", at: caret, in: text as NSString, isWholeFile: true) == nil)
    }

    @Test("a component of the site has no mark in Markdown")
    func noComponents() {
        let (text, command) = command("/|")
        #expect(command?.edit(choosing: "Gallery", in: text) == nil)
    }

    @Test("titles that start with the words come first, and capitals and accents don't count")
    func matches() {
        func item(_ title: String, _ keywords: [String] = []) -> WYSIWYGSlashMenuItem {
            .init(id: title, title: title, keywords: keywords, symbolName: "x", block: .init(kind: .text, componentName: "p"))
        }
        let items = [item("Paragraph", ["text", "body"]), item("Big Heading"), item("Heading", ["title"]), item("Überschrift")]
        #expect(items.matching("").map(\.title) == items.map(\.title))
        #expect(items.matching("HE").map(\.title) == ["Heading", "Big Heading"])
        #expect(items.matching("uber").map(\.title) == ["Überschrift"])
        #expect(items.matching("bigh").map(\.title) == ["Big Heading"])
        #expect(items.matching("ti").map(\.title) == ["Heading"])
        #expect(items.matching("xyz").isEmpty)
    }
}
