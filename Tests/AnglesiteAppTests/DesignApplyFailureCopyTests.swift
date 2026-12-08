import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// Owner copy for a failed design apply, a failed freedesignmd.com load, and a failed effect
/// placement (#2292). These used to show `String(describing: error)` or the sidecar's raw detail.
/// The summary says what happened, what is safe, and the next step; paths and reasons stay in
/// `detail`.
@Suite("Design apply and effect placement failure copy (#2292)")
struct DesignApplyFailureCopyTests {
    @Test("a missing style sheet or :root block says the site is unchanged, with no path in the summary")
    func missingStyleSheet() {
        for error in [DesignApplyError.missingGlobalCSS, .missingRootBlock] {
            let theme = DesignApplyFailure.failure(error, surface: .themeWizard)
            #expect(theme.summary == "Anglesite couldn't find where your site keeps its colors and fonts, so it didn't apply the theme. Your site is unchanged. If your site was edited outside Anglesite, undo that change, then try again.")
            #expect(!theme.summary.contains("global.css"))
            #expect(theme.detail?.contains("src/styles/global.css") == true)

            let design = DesignApplyFailure.failure(error, surface: .designInterview)
            #expect(design.summary.hasPrefix("Anglesite couldn't find where your site keeps its colors and fonts, so it didn't apply the design."))
        }
    }

    @Test("a write that failed before anything changed says so and names each surface's retry")
    func writeFailedNothingWritten() {
        let error = DesignApplyError.writeFailed(message: "You don’t have permission to save the file “global.css”.", partiallyWritten: [])
        let theme = DesignApplyFailure.failure(error, surface: .themeWizard)
        #expect(theme.summary == "Anglesite couldn't save the theme. Your site is unchanged. Click Cancel, then choose Website ▸ Apply a Theme… to try again.")
        #expect(theme.detail == "You don’t have permission to save the file “global.css”.")

        let design = DesignApplyFailure.failure(error, surface: .designInterview)
        #expect(design.summary == "Anglesite couldn't save the design. Your site is unchanged. Click Apply This Design to try again.")
    }

    @Test("a partial write makes no safe claim and lists what was written under details")
    func writeFailedPartly() {
        let error = DesignApplyError.writeFailed(message: "disk full", partiallyWritten: ["src/styles/global.css", "docs/DESIGN.md"])
        let theme = DesignApplyFailure.failure(error, surface: .themeWizard)
        #expect(theme.summary == "Anglesite applied only part of the theme, then stopped. Apply the theme again to finish: click Cancel, then choose Website ▸ Apply a Theme….")
        #expect(!theme.summary.contains("unchanged"))
        #expect(theme.detail == "disk full\nAlready written: src/styles/global.css, docs/DESIGN.md")

        let design = DesignApplyFailure.failure(error, surface: .designInterview)
        #expect(design.summary == "Anglesite applied only part of the design, then stopped. Click Apply This Design again to finish.")
    }

    @Test("a freedesignmd.com load failure keeps the URL error under details")
    func fetchFailure() {
        let error = URLError(.notConnectedToInternet)
        let failure = DesignApplyFailure.fetchFailure(error)
        #expect(failure.summary == "Anglesite couldn't load the designs from freedesignmd.com. Your site is unchanged. Check that your Mac is online, then click Back and Continue to try again. You can also pick a built-in theme instead.")
        #expect(failure.detail?.isEmpty == false)
    }

    @Test("effect placement copy per page-model failure, with the sidecar detail only in details")
    func effectPlacement() {
        typealias ModelError = PageModelClient.ModelError
        #expect(EffectPlacementFailure.failure(ModelError.notConnected).summary
            == "Anglesite couldn't place the effect because the preview isn't running yet. Your page is unchanged. Wait for the preview to load, then try again.")

        let invalid = EffectPlacementFailure.failure(ModelError.toolFailed(reason: "invalid-input", detail: "not a project-relative .astro path: /"))
        #expect(invalid.summary == "Anglesite couldn't place the effect on this page. Your page is unchanged. Try a different spot.")
        #expect(!invalid.summary.contains(".astro"))
        #expect(invalid.detail?.contains("not a project-relative .astro path") == true)

        let readFailed = EffectPlacementFailure.failure(ModelError.toolFailed(reason: "read-failed", detail: "ENOENT: /work/src/pages/index.astro"))
        #expect(readFailed.summary == "Anglesite couldn't read this page, so it didn't place the effect. Your page is unchanged. Try again.")
        #expect(!readFailed.summary.contains("ENOENT"))

        #expect(EffectPlacementFailure.failure(ModelError.decodeFailed("keyNotFound")).summary
            == "Anglesite couldn't read this page, so it didn't place the effect. Your page is unchanged. Update Anglesite, then try again.")

        let other = EffectPlacementFailure.failure(URLError(.timedOut))
        #expect(other.summary == "Anglesite couldn't read this page, so it didn't place the effect. Your page is unchanged. Try again.")
        #expect(other.detail != nil)
    }
}
