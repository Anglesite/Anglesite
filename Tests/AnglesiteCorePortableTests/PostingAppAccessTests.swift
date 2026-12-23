// Whether posting apps that can't make a DPoP-bound token may sign in (#2686).
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Posting apps without a bound sign-in (#2686)")
struct PostingAppAccessTests {
    @Test("only the value true lets them in", arguments: [
        ("", false),
        ("SITE_URL=https://example.com\n", false),
        ("INDIEAUTH_BEARER_TOKENS=\n", false),
        ("INDIEAUTH_BEARER_TOKENS=1\n", false),
        ("# INDIEAUTH_BEARER_TOKENS=true\n", false),
        ("INDIEAUTH_BEARER_TOKENS=true\n", true),
        ("SITE_URL=https://example.com\r\nINDIEAUTH_BEARER_TOKENS= True \r\n", true),
    ])
    func reads(contents: String, allowed: Bool) {
        #expect(PostingAppAccess.allowsBearerTokens(in: contents) == allowed)
    }

    @Test("turning it on adds its line, and off removes it, with the rest of the file unchanged")
    func writes() {
        let file = "SITE_URL=https://example.com\n# a note\nAP_USERNAME=alice\n"
        let on = PostingAppAccess.setting(true, in: file)
        #expect(on == file + "INDIEAUTH_BEARER_TOKENS=true\n")
        #expect(PostingAppAccess.setting(true, in: on) == on)
        #expect(PostingAppAccess.setting(false, in: on) == file)
        #expect(PostingAppAccess.setting(false, in: file) == file)
        #expect(PostingAppAccess.setting(true, in: "INDIEAUTH_BEARER_TOKENS=no\n") == "INDIEAUTH_BEARER_TOKENS=true\n")
    }
}
