import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

@Suite("Chat undo failure copy (#2292)")
struct ChatUndoFailureTests {
    @Test("a failed undo says the edit is still there and keeps the code and detail for Show Details")
    func undoFailure() {
        let failure = ChatModel.undoFailure(reason: "malformed-reply", detail: "no content")
        #expect(failure.summary == "Anglesite couldn't undo the edit. The edit is still in your site. Try again.")
        #expect(failure.detail == "no content (malformed-reply)")
    }
}
