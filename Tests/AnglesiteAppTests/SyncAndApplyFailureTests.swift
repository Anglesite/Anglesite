import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// Owner copy for a failed Apply in the sync-conflict sheet and for what fails after Apply in the
/// Harden and Domain Config Audit sheets (#2292): the summary never quotes the raw reason, which
/// stays in `detail`.
@Suite("SyncConflictFailure and CloudflareApplyFailure (#2292)")
struct SyncAndApplyFailureTests {
    @Test("a failed resolve says the site is unchanged, except after a failed checkout")
    func syncResolveCopy() {
        let missing = SyncConflictFailure.resolve(.missingChoices(paths: ["src/pages/index.astro"]))
        #expect(missing.summary
            == "Anglesite couldn't apply your choices. Your site is unchanged. Choose a version for every file, then click Apply.")
        #expect(!missing.summary.contains("index.astro"))
        #expect(missing.detail?.contains("index.astro") == true)

        let git = SyncConflictFailure.resolve(.libgit2("git_merge_commits failed: object not found"))
        #expect(git.summary
            == "Anglesite couldn't apply your choices. Your site is unchanged. Click Apply to try again.")
        #expect(git.detail?.contains("git_merge_commits") == true)

        let checkout = SyncConflictFailure.resolve(.checkoutFailed)
        #expect(checkout.summary
            == "Anglesite saved your choices but couldn't update this site's files to match. Click Apply to try again.")
        #expect(!checkout.summary.contains("unchanged"))
    }

    @Test("a failed item's next step follows the Cloudflare cause")
    func itemCopy() {
        let refused = CloudflareApplyFailure.item(
            error: "api(message: \"Zone is not active\")", cause: .api(message: "Zone is not active"))
        #expect(refused.summary
            == "Cloudflare didn't make this change. Cloudflare refused the request. Show Details has Cloudflare's reason.")
        #expect(refused.detail?.contains("Zone is not active") == true)

        #expect(CloudflareApplyFailure.item(error: "unauthorized", cause: .unauthorized).summary
            == "Cloudflare didn't make this change. Check your Cloudflare API token in Settings ▸ Advanced ▸ Credentials. It needs permission to edit zone settings and DNS. Then try again.")
        #expect(CloudflareApplyFailure.item(error: "offline", cause: nil).summary
            == "Cloudflare didn't make this change. Check your internet connection, then try again.")
        // A replacement that removed the old record and then failed to add (#2447 review).
        #expect(CloudflareApplyFailure.item(error: "x", cause: .malformedResponse, oldRecordRemoved: true).summary
            == "Cloudflare removed the old record but didn't add the new one. Try again in a few minutes.")
    }

    @Test("a failed re-check claims applied changes only when there are some")
    func recheckCopy() {
        let some = CloudflareApplyFailure.recheck(error: "malformedResponse", cause: .malformedResponse, appliedCount: 2)
        #expect(some.summary
            == "Anglesite couldn't check your domain again after the changes. The changes listed as applied are in place. Try again in a few minutes.")
        #expect(some.detail == "malformedResponse")

        #expect(CloudflareApplyFailure.recheck(error: "x", cause: .malformedResponse, appliedCount: 0).summary
            == "Anglesite couldn't check your domain again after the changes. Try again in a few minutes.")
    }
}
