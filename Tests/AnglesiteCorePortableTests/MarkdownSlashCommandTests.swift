import AnglesiteCore
import Foundation
import Testing

/// #2831: the `/` menu in a post. `|` is the caret, before and after.
struct MarkdownSlashCommandTests {
    private func command(_ marked: String) -> (text: NSString, command: MarkdownSlashCommand?) {
        let caret = (marked as NSString).range(of: "|").location
        let text = marked.replacingOccurrences(of: "|", with: "") as NSString
        return (text, MarkdownSlashCommand(in: text, caret: caret))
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
        ("p", "- Milk /|", "Milk|"),
        ("p", "> ## Milk /|\n", "Milk|\n"),
    ])
    func turnsInto(id: String, marked: String, expected: String) throws {
        #expect(try choose(id, marked) == expected)
    }

    @Test("an empty line keeps the block apart from the text next to it", arguments: [
        ("ul", "Text\n/|\nMore", "Text\n\n- |\n\nMore"),
        ("ul", "- a\n/|\n- b", "- a\n- |\n- b"),
        ("ul", "1. a\n   /|", "1. a\n\n   - |"),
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
