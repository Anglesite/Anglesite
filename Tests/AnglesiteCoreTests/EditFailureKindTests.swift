import Testing
@testable import AnglesiteCore

/// `EditReply.failureKind` and `technicalDetail` (#2292): owner surfaces switch on the kind, and
/// the router's raw message goes only to Show Details or the Debug pane.
@Suite("EditFailureKind")
struct EditFailureKindTests {
    private func failed(_ reason: String?, message: String? = "raw") -> EditReply {
        EditReply(id: "x", status: .failed, message: message, reason: reason)
    }

    @Test("each reason code maps to its kind", arguments: [
        ("canceled", EditFailureKind.canceled),
        ("set-aside", .setAside),
        ("stale", .stale),
        ("not-saved", .notSaved),
        ("unsupported-op", .previewOutOfDate),
        ("unreachable", .previewUnreachable),
        ("preview-not-running", .previewNotRunning),
        ("already-exists", .nameTaken),
        ("dynamic-expression", .usesOuterValues),
        ("nests-itself", .nestsItself),
        ("invalid-input", .invalidValue),
        ("no-match", .refused),
    ])
    func reasonMapsToKind(reason: String, kind: EditFailureKind) {
        #expect(failed(reason).failureKind == kind)
    }

    @Test("a failure with no reason is a refusal; ambiguous is its own kind")
    func noReasonAndAmbiguous() {
        #expect(failed(nil).failureKind == .refused)
        #expect(EditReply(id: "x", status: .ambiguous, message: "two").failureKind == .ambiguous)
    }

    @Test("applied and preview replies have no failure kind")
    func successHasNoKind() {
        #expect(EditReply(id: "x", status: .applied, message: nil).failureKind == nil)
        #expect(EditReply(id: "x", status: .preview, message: nil).failureKind == nil)
    }

    @Test("technical detail joins the reason and the message")
    func technicalDetail() {
        #expect(failed("stale", message: "file moved").technicalDetail == "reason: stale\nfile moved")
        #expect(failed(nil, message: "boom").technicalDetail == "boom")
        #expect(failed(nil, message: nil).technicalDetail == nil)
    }

    @Test("replacingMessage keeps every other field")
    func replacingMessageKeepsFields() {
        let reply = EditReply(id: "x", status: .failed, message: "raw", file: "a.astro",
                              result: .init(src: "/a.png", srcset: nil), reason: "not-saved")
        let rewritten = reply.replacingMessage("Owner text.")
        #expect(rewritten.message == "Owner text.")
        #expect(rewritten == EditReply(id: "x", status: .failed, message: "Owner text.", file: "a.astro",
                                       result: .init(src: "/a.png", srcset: nil), reason: "not-saved"))
    }
}
