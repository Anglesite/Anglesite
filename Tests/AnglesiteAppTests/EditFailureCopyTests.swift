import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// `EditFailureCopy` (#2292): an edit the router didn't apply gets owner copy, and the router's
/// raw message stays under Show Details.
@Suite("EditFailureCopy")
struct EditFailureCopyTests {
    private static let raw = "MCPError.notInitialized /Users/x/Site.anglesite/Source"

    private func copy(_ reason: String?, status: EditReply.Status = .failed,
                      subject: EditFailureCopy.Subject = .component) -> OwnerFacingCopy.Failure {
        EditFailureCopy.failure(EditReply(id: "x", status: status, message: Self.raw, reason: reason), subject: subject)
    }

    @Test("no summary quotes the raw message; it goes in detail", arguments: [
        "canceled", "stale", "not-saved", "unsupported-op", "unreachable", "preview-not-running",
        "already-exists", "dynamic-expression", "nests-itself", "invalid-input", "no-match",
    ])
    func rawMessageOnlyInDetail(reason: String) {
        let failure = copy(reason)
        #expect(!failure.summary.contains("MCPError"))
        #expect(!failure.summary.contains("/Users"))
        #expect(!failure.summary.contains("Source"))
        #expect(failure.detail == "reason: \(reason)\n\(Self.raw)")
    }

    @Test("a save failure says the saved site is unchanged, not the page")
    func notSavedSaysSavedSiteUnchanged() {
        let summary = copy("not-saved", subject: .page).summary
        #expect(summary.contains("couldn't save it"))
        #expect(summary.contains("Your saved site is unchanged."))
        #expect(!summary.contains("Your page is unchanged."))
    }

    @Test("a lost connection makes no unchanged claim")
    func unreachableMakesNoClaim() {
        let summary = copy("unreachable").summary
        #expect(summary.contains("can't tell whether the change was made"))
        #expect(!summary.contains("unchanged"))
    }

    @Test("a preview that isn't running says the page is unchanged: nothing was sent")
    func notRunningSaysUnchanged() {
        let summary = copy("preview-not-running", subject: .page).summary
        #expect(summary.contains("isn't running yet"))
        #expect(summary.contains("Your page is unchanged."))
    }

    @Test("an insert that would nest a component in itself says why and names another place (#2625)")
    func nestsItselfNamesAnotherPlace() {
        let summary = copy("nests-itself").summary
        #expect(summary.contains("a component can't contain itself"))
        #expect(summary.contains("Your component is unchanged."))
        #expect(summary.contains("Add it to a different component or page."))
    }

    @Test("the subject picks the safe sentence")
    func subjectPicksSafeSentence() {
        #expect(copy("no-match", subject: .component).summary.contains("Your component is unchanged."))
        #expect(copy("no-match", subject: .page).summary.contains("Your page is unchanged."))
    }

    @Test("a set-aside keeps the router's owner message and has no detail")
    func setAsideKeepsMessage() {
        let reply = EditReply(id: "x", status: .failed, message: "Your change wasn't saved. A copy is kept.", reason: "set-aside")
        let failure = EditFailureCopy.failure(reply, subject: .page)
        #expect(failure.summary == "Your change wasn't saved. A copy is kept.")
        #expect(failure.detail == nil)
    }

    @Test("an ambiguous match asks for a smaller part")
    func ambiguousAsksForSmallerPart() {
        #expect(copy(nil, status: .ambiguous).summary.contains("Select a smaller part"))
    }
}
