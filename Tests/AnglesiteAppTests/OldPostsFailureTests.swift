import Testing
@testable import AnglesiteAppCore
import AnglesiteCore

/// The words for an archive that can't be added (#2693).
@Suite("Keep Old Mastodon Posts failure copy")
struct OldPostsFailureTests {
    @Test("the system's own words stay behind Show Details")
    func detailStaysHidden() {
        let raw = "NSCocoaErrorDomain 640 /Users/amy/Source"
        let copy = OldPostsFailure.copy(for: .notAdded(detail: raw))
        #expect(!copy.summary.contains("640"))
        #expect(copy.detail == raw)
    }

    @Test("names the account that is on the site already")
    func namesTheAccount() {
        #expect(OldPostsFailure.copy(for: .anotherAccount("@bo@social.example")).summary.contains("@bo@social.example"))
    }
}
