// Lives in the portable target so the Linux CI leg runs it: the three-part message helpers are
// pure Foundation (#2292).
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("OwnerPhrasing three-part message")
struct OwnerPhrasingMessageTests {
    @Test("joins what happened, what is safe, and the next step in that order")
    func composeAllParts() {
        let text = OwnerPhrasing.compose(
            happened: "Anglesite couldn't publish your changes.",
            safe: "Your edits are saved.",
            next: "Try again in a few minutes.")
        #expect(text == "Anglesite couldn't publish your changes. Your edits are saved. Try again in a few minutes.")
    }

    @Test("leaves out missing and blank parts", arguments: [nil, "", "  \n"] as [String?])
    func composeSkipsBlankParts(blank: String?) {
        #expect(OwnerPhrasing.compose(happened: "It stopped.", safe: blank, next: "Try again.") == "It stopped. Try again.")
        #expect(OwnerPhrasing.compose(happened: " It stopped. ", safe: "Nothing changed.", next: blank) == "It stopped. Nothing changed.")
    }

    private enum SampleError: Error { case diskFull }

    @Test("a bare Swift error's detail names its type and case")
    func technicalDetailNamesSwiftErrorCase() {
        let detail = OwnerPhrasing.technicalDetail(for: SampleError.diskFull)
        #expect(detail.contains("diskFull"))
        #expect(detail.contains(SampleError.diskFull.localizedDescription))
    }

    private struct DescribedError: LocalizedError, CustomDebugStringConvertible {
        var errorDescription: String? { "The file /Users/me/Site.anglesite/Config/x.plist couldn't be saved." }
        var debugDescription: String { "The file /Users/me/Site.anglesite/Config/x.plist couldn't be saved." }
    }

    @Test("a detail is not repeated when the description already says it")
    func technicalDetailDoesNotRepeat() {
        let detail = OwnerPhrasing.technicalDetail(for: DescribedError())
        #expect(detail == "The file /Users/me/Site.anglesite/Config/x.plist couldn't be saved.")
    }
}
