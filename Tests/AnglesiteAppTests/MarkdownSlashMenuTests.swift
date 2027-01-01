import AnglesiteCore
import AppKit
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore

/// #2831: the `/` menu in the Markdown editor, on a plain text view. The rules for the text are in
/// `MarkdownSlashCommandTests`.
@MainActor
struct MarkdownSlashMenuTests {
    private static let down: UInt16 = 125, up: UInt16 = 126, returnKey: UInt16 = 36, tab: UInt16 = 48, escape: UInt16 = 53

    private func setUp(_ text: String = "") -> (NSTextView, MarkdownSlashMenu) {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        textView.string = text
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        let menu = MarkdownSlashMenu()
        menu.attach(to: textView)
        return (textView, menu)
    }

    private func type(_ text: String, in textView: NSTextView) {
        for character in text { textView.insertText(String(character), replacementRange: textView.selectedRange()) }
    }

    @Test("typing narrows the list, and Return makes the block")
    func typesAndChooses() {
        let (textView, menu) = setUp()
        type("/", in: textView)
        #expect(menu.selectedID == "p")
        type("bul", in: textView)
        #expect(menu.selectedID == "ul")
        #expect(menu.press(keyCode: Self.returnKey))
        #expect(!menu.isOpen)
        #expect(textView.string == "- ")
        #expect(textView.selectedRange() == NSRange(location: 2, length: 0))
        #expect(!menu.press(keyCode: Self.returnKey))
    }

    @Test("the style of one text goes on another, which stays selected")
    func copiesAndPastesStyle() {
        let (textView, menu) = setUp("**Fresh** bread")
        let clipboard = TextStyleClipboard()

        textView.setSelectedRange(NSRange(location: 4, length: 0))
        menu.copyStyle(to: clipboard)
        #expect(clipboard.style == CopiedTextStyle(formats: ["strong"]))

        textView.setSelectedRange(NSRange(location: 10, length: 5))
        menu.pasteStyle(CopiedTextStyle(formats: ["em", "mark"], align: "center"))
        #expect(textView.string == "**Fresh** *bread*")
        #expect((textView.string as NSString).substring(with: textView.selectedRange()).contains("bread"))

        // Code has no style.
        textView.string = "```\ncode\n```"
        textView.setSelectedRange(NSRange(location: 5, length: 0))
        menu.copyStyle(to: clipboard)
        menu.pasteStyle(CopiedTextStyle(formats: ["em"]))
        #expect(clipboard.style == CopiedTextStyle(formats: ["strong"]))
        #expect(textView.string == "```\ncode\n```")
    }

    @Test("an equation goes in the text in place of the selection, and a change takes the place of the old one")
    func putsEquations() throws {
        let (textView, menu) = setUp("So /eq")
        let x = "<math><mi>x</mi></math>"
        textView.setSelectedRange(NSRange(location: 3, length: 3))
        let new = try #require(MarkdownFormula(in: textView.string as NSString, selection: textView.selectedRange(), isWholeFile: true))
        #expect(menu.putEquation(x, inPlaceOf: new, in: textView))
        #expect(textView.string == "So \(x)")
        #expect(textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0))

        textView.setSelectedRange(NSRange(location: 10, length: 0))
        #expect(!menu.putEquation(x, inPlaceOf: new, in: textView), "the caret is in a formula now")
        let old = try #require(MarkdownFormula(in: textView.string as NSString, selection: textView.selectedRange(), isWholeFile: true))
        #expect(menu.putEquation("<math><mo>*</mo></math>", inPlaceOf: old, in: textView))
        #expect(textView.string == "So <math><mo>&#42;</mo></math>")
    }

    @Test("a file that shows tags as text has no equation in its list")
    func noEquationWithoutHTML() {
        let (textView, menu) = setUp()
        menu.allowsHTML = false
        type("/equ", in: textView)
        #expect(!menu.isOpen)
    }

    @Test("the arrow keys go round, and Tab chooses too")
    func arrows() {
        let (textView, menu) = setUp("Hello ")
        type("/", in: textView)
        #expect(menu.press(keyCode: Self.up))
        #expect(menu.selectedID == "math")
        #expect(menu.press(keyCode: Self.down))
        #expect(menu.press(keyCode: Self.down))
        #expect(menu.selectedID == "h2")
        #expect(menu.press(keyCode: Self.tab))
        #expect(textView.string == "## Hello")
    }

    @Test("Escape keeps the text, and the menu stays closed for that /")
    func escapes() {
        let (textView, menu) = setUp()
        type("/h", in: textView)
        #expect(menu.press(keyCode: Self.escape))
        type("e", in: textView)
        #expect(!menu.isOpen)
        #expect(textView.string == "/he")
        type(" /", in: textView)
        #expect(menu.isOpen)
    }

    @Test("it closes when nothing matches, when the caret leaves the /, and when the text loses the keyboard")
    func closes() {
        let (textView, menu) = setUp("One\n")
        type("/zzz", in: textView)
        #expect(!menu.isOpen)
        type(" /", in: textView)
        #expect(menu.isOpen)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(!menu.isOpen)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        #expect(!menu.isOpen, "a caret that only moves doesn't open it")
        type("h", in: textView)
        #expect(menu.isOpen)
        menu.attach(to: nil)
        #expect(!menu.isOpen)
        type("e", in: textView)
        #expect(!menu.isOpen)
    }

    @Test("a body can start with a divider, and a file can't")
    func bodyAndFile() {
        for (isWholeFile, opens) in [(false, true), (true, false)] {
            let (textView, menu) = setUp("---\n\n")
            menu.isWholeFile = isWholeFile
            type("/", in: textView)
            #expect(menu.isOpen == opens)
        }
    }

    @Test("the menu knows what the text at the caret is")
    func knowsTextType() {
        let (textView, menu) = setUp("Text\n- Milk")
        #expect(menu.textType == "ul")
        textView.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(menu.textType == "p")
        menu.attach(to: nil)
        #expect(menu.textType == nil)
    }

    @Test("a text type changes the selected lines, and keeps them selected")
    func turnsSelection() {
        let (textView, menu) = setUp("Milk\nEggs")
        textView.setSelectedRange(NSRange(location: 1, length: 5))
        menu.turnSelection(into: "ol")
        #expect(textView.string == "1. Milk\n2. Eggs")
        #expect(textView.selectedRange() == NSRange(location: 0, length: 15))
        // The checked list ends, by the text and not by a check mark that comes a moment later.
        menu.turnSelection(into: "ol")
        #expect(textView.string == "Milk\n\nEggs")
        menu.turnSelection(into: "p")
        #expect(textView.string == "Milk\n\nEggs")
    }

    @Test("the Insert menu adds a block after the line")
    func inserts() {
        let (textView, menu) = setUp("Text")
        menu.insert("ul")
        #expect(textView.string == "Text\n\n- ")
        #expect(textView.selectedRange() == NSRange(location: 8, length: 0))
    }

    @Test("a post has each text block of the page's menu, and each has a mark in Markdown")
    func hasEveryTextBlock() throws {
        let command = try #require(MarkdownSlashCommand(in: "/", caret: 1, isWholeFile: false))
        // The Equation sheet makes the formula, which is HTML.
        for item in WYSIWYGSlashMenuItems.textItems where item.id != WYSIWYGTextType.equation {
            #expect(command.edit(choosing: item.id, in: "/") != nil, "\(item.title)")
        }
    }
}
