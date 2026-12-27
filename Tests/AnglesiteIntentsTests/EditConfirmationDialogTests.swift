import Testing
import AnglesiteCore
@testable import AnglesiteIntents

@Suite("editConfirmation before/after overload")
struct EditConfirmationDialogTests {
    @Test("text edit reads as a from→to change")
    func text() {
        let e = InterpretedEdit(kind: .text, newText: "Welcome to my studio", attributeName: nil, attributeValue: nil, styleProperty: nil, styleValue: nil, summary: "shorter heading")
        let s = ContentDialogs.editConfirmation(edit: e, page: "the page “About”", before: "Welcome to my site", after: "Welcome to my studio")
        #expect(s.contains("Welcome to my site"))
        #expect(s.contains("Welcome to my studio"))
        #expect(s.contains("on the page “About”?"))
    }
    @Test("style edit reads as set property to value")
    func style() {
        let e = InterpretedEdit(kind: .style, newText: nil, attributeName: nil, attributeValue: nil, styleProperty: "color", styleValue: "teal", summary: "teal")
        let s = ContentDialogs.editConfirmation(edit: e, page: "the page “About”", before: nil, after: nil)
        #expect(s.contains("color"))
        #expect(s.contains("teal"))
    }
    @Test("each kind of edit says that visitors will see it (#2755)")
    func visitorsWillSee() {
        let edits = [
            InterpretedEdit(kind: .text, newText: "Hi", attributeName: nil, attributeValue: nil, styleProperty: nil, styleValue: nil, summary: "s"),
            InterpretedEdit(kind: .attribute, newText: nil, attributeName: "alt", attributeValue: "A boat", styleProperty: nil, styleValue: nil, summary: "s"),
            InterpretedEdit(kind: .style, newText: nil, attributeName: nil, attributeValue: nil, styleProperty: "color", styleValue: "teal", summary: "s"),
        ]
        for edit in edits {
            let question = ContentDialogs.editConfirmation(edit: edit, page: "the home page", before: nil, after: nil)
            #expect(question.hasSuffix("? \(PublicChangeDialogs.visitorsWillSee)"))
        }
    }
    @Test("long before/after is truncated")
    func truncates() {
        let long = String(repeating: "x", count: 400)
        let e = InterpretedEdit(kind: .text, newText: long, attributeName: nil, attributeValue: nil, styleProperty: nil, styleValue: nil, summary: "s")
        let s = ContentDialogs.editConfirmation(edit: e, page: "the page “A”", before: long, after: long)
        #expect(s.contains("…"))
        #expect(s.count < 400)
    }
}
