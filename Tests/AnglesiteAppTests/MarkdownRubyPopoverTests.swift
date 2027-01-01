import AnglesiteBridgeCore
import AnglesiteCore
import AppKit
import Testing
@testable import AnglesiteAppCore

/// Format ▸ Phrase ▸ Ruby Annotation… in a post, on a plain text view. The rules for the text are in
/// `MarkdownRubyTests`.
@MainActor
struct MarkdownRubyPopoverTests {
    @Test("a reading goes in the text, and the caret after it")
    func applies() throws {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        textView.string = "**東京**です"
        let ruby = try #require(MarkdownRuby(in: textView.string as NSString, selection: NSRange(location: 2, length: 2), isWholeFile: false))
        let value = WYSIWYGValueEdit.Value.readings([.init(text: "東", value: "とう"), .init(text: "京", value: "きょう")])
        #expect(MarkdownRubyPopover.apply(value, to: ruby, written: "**東京**", in: textView))
        #expect(textView.string == "<ruby>**東**<rt>とう</rt>**京**<rt>きょう</rt></ruby>です")
        #expect(textView.selectedRange() == NSRange(location: (textView.string as NSString).length - 2, length: 0))
        #expect(!MarkdownRubyPopover.apply(value, to: ruby, written: "**東京**", in: textView), "the text is another one now")
    }

    @Test("only a file whose format takes HTML has readings", arguments: [
        ("/s/src/content/blog/a.md", true), ("/s/src/content/blog/a.md#body", true), ("/s/a.mdoc", false), ("/s/a.mdoc#body", false),
    ])
    func formats(documentId: String, allowsHTML: Bool) {
        #expect(MarkdownTextView.allowsHTML(in: documentId) == allowsHTML)
    }
}
