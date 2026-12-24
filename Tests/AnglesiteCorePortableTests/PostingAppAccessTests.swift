// Whether posting apps that can't make a DPoP-bound token may sign in (#2686).
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Posting apps without a bound sign-in (#2686)")
struct PostingAppAccessTests {
    @Test("only a full UTC time lets them in", arguments: [
        ("", nil),
        ("SITE_URL=https://example.com\n", nil),
        ("INDIEAUTH_BEARER_TOKENS_SINCE=\n", nil),
        ("INDIEAUTH_BEARER_TOKENS_SINCE=true\n", nil),
        ("INDIEAUTH_BEARER_TOKENS_SINCE=2026-12-23\n", nil),
        ("INDIEAUTH_BEARER_TOKENS_SINCE=2026-12-23T15:45:00-08:00\n", nil),
        ("# INDIEAUTH_BEARER_TOKENS_SINCE=2026-12-23T23:45:00Z\n", nil),
        ("INDIEAUTH_BEARER_TOKENS_SINCE=2026-12-23T23:45:00Z\n", "2026-12-23T23:45:00Z"),
        ("SITE_URL=https://example.com\r\nINDIEAUTH_BEARER_TOKENS_SINCE= 2026-12-23T23:45:00Z \r\n", "2026-12-23T23:45:00Z"),
    ] as [(String, String?)])
    func reads(contents: String, since: String?) {
        #expect(PostingAppAccess.bearerTokensSince(in: contents) == since)
    }

    @Test("turning it on adds its line, and off removes it, with the rest of the file unchanged")
    func writes() {
        let file = "SITE_URL=https://example.com\n# a note\nAP_USERNAME=alice\n"
        let first = Date(timeIntervalSince1970: 1_767_225_600)
        let on = PostingAppAccess.setting(true, in: file, now: first)
        #expect(on == file + "INDIEAUTH_BEARER_TOKENS_SINCE=2026-01-01T00:00:00Z\n")
        #expect(PostingAppAccess.setting(true, in: on) == on)
        #expect(PostingAppAccess.setting(false, in: on) == file)
        #expect(PostingAppAccess.setting(false, in: file) == file)
        // On again gets a new time, which is what stops the tokens from before.
        let again = PostingAppAccess.setting(true, in: PostingAppAccess.setting(false, in: on), now: first + 60)
        #expect(again == file + "INDIEAUTH_BEARER_TOKENS_SINCE=2026-01-01T00:01:00Z\n")
        #expect(PostingAppAccess.setting(true, in: "INDIEAUTH_BEARER_TOKENS_SINCE=no\n", now: first)
            == "INDIEAUTH_BEARER_TOKENS_SINCE=2026-01-01T00:00:00Z\n")
    }
}
