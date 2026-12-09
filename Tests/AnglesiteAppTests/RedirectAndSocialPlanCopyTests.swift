import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// Owner copy for the Add Redirect sheet and the Social Media Plan save (#2292): each summary
/// says what happened, what is safe, and the next step; the raw reason stays in `detail`.
@Suite("Redirect and social plan save copy (#2292)")
struct RedirectAndSocialPlanCopyTests {
    private typealias V = RedirectsStore.ValidationError
    private func summary(_ error: any Error) -> String {
        RedirectSaveFailure.failure(error, source: "/old", destination: "/new page").summary
    }

    @Test("a problem with the typed destination says how to change it")
    func destinationProblems() {
        #expect(summary(V.destinationContainsWhitespace("/new page"))
            == "A destination can't contain spaces. No redirect was added. Remove the spaces, then click Save.")
        #expect(RedirectSaveFailure.failure(V.destinationMustBeAbsolutePathOrURL("new"), source: "/old", destination: "new").summary
            == "A destination must start with / for a page on your site, or with https:// for another site. No redirect was added. Change the destination, then click Save.")
    }

    @Test("an address that already has a redirect points at Skip and Website Settings")
    func duplicateSource() {
        #expect(summary(V.duplicateSource("/old"))
            == "/old already has a redirect. No redirect was added. Click Skip. To change that redirect, choose Website ▸ Website Settings… ▸ Redirects.")
    }

    @Test("a problem in a redirect that was already saved points at Website Settings")
    func existingRedirectProblem() {
        let failure = RedirectSaveFailure.failure(V.cycle("/x", "/y"), source: "/old", destination: "/new")
        #expect(failure.summary
            == "One of the redirects already saved for this site isn't valid, so Anglesite can't add another. No redirect was added. Fix it in Website ▸ Website Settings… ▸ Redirects, then try again.")
        #expect(failure.detail?.contains("/x") == true)
    }

    @Test("any other error is a retry, with its text only under Show Details")
    func otherError() {
        struct Boom: LocalizedError { var errorDescription: String? { "“redirects.json” couldn’t be saved." } }
        let failure = RedirectSaveFailure.failure(Boom(), source: "/old", destination: "/new")
        #expect(failure.summary == "Anglesite couldn't save the redirect. No redirect was added. Click Save to try again.")
        #expect(failure.detail?.contains("redirects.json") == true)
    }

    @Test("a failed plan save keeps the file system's reason for Show Details")
    @MainActor
    func socialPlanSave() {
        struct Boom: LocalizedError { var errorDescription: String? { "“docs” is not a folder." } }
        let failure = SocialPlanModel.saveFailure(Boom())
        #expect(failure.summary
            == "Anglesite couldn't save your social media plan. The plan is still here, and your site is unchanged. Click Save to try again.")
        #expect(failure.detail?.contains("“docs”") == true)
    }
}
