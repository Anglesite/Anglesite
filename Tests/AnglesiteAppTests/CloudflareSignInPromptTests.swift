import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// The sign-in that features offer in place of a failure only.
@MainActor
@Suite("Cloudflare sign-in prompt") struct CloudflareSignInPromptTests {
    @Test("every message that a sign-in puts right offers it", arguments: [
        CloudflareTokenMessage.notFound,
        CloudflareTokenMessage.notFoundWithHint,
        CloudflareTokenMessage.messageStorageNotAllowed,
        CloudflareFailureCopy.signInAgainStep,
        DomainFailureCopy.renewal(.noToken, turningOn: true, domain: "example.com").summary,
        CloudflareApplyFailure.item(error: "403", cause: .unauthorized).summary
    ])
    func offered(message: String) {
        #expect(CloudflareSignInNeed.isNamed(in: message))
    }

    @Test("no other message offers it", arguments: [
        nil,
        "Anglesite couldn't turn on Cloudflare Web Analytics. Nothing was changed. Try again.",
        CloudflareApplyFailure.item(error: "500", cause: .http(status: 500)).summary
    ])
    func notOffered(message: String?) {
        #expect(!CloudflareSignInNeed.isNamed(in: message))
    }

    @Test("it opens with no click, but not right after a sign-in, or with a token in the environment")
    func opensByItself() {
        let before = CloudflareSignInNeed.lastSignedIn
        defer { CloudflareSignInNeed.lastSignedIn = before }
        let now = Date()
        CloudflareSignInNeed.lastSignedIn = nil
        #expect(CloudflareSignInNeed.mayOpenByItself(now: now, hasEnvironmentToken: false))
        #expect(!CloudflareSignInNeed.mayOpenByItself(now: now, hasEnvironmentToken: true))

        CloudflareSignInNeed.lastSignedIn = now.addingTimeInterval(-10)
        #expect(!CloudflareSignInNeed.mayOpenByItself(now: now, hasEnvironmentToken: false))
        CloudflareSignInNeed.lastSignedIn = now.addingTimeInterval(-3600)
        #expect(CloudflareSignInNeed.mayOpenByItself(now: now, hasEnvironmentToken: false))
    }

    @Test("only a finished sign-in lets the feature go on")
    func goesOnOnlyOnceSignedIn() async {
        let outcome = LockedValue(CloudflareStandaloneSignIn.Outcome.cancelled)
        let model = CloudflareSettingsSignInModel(isInSettings: false, signIn: { _ in outcome.value })
        model.present(replacingSignIn: false)
        model.begin()
        await model.task?.value
        #expect(!model.hasSignedIn)

        outcome.value = .signedIn
        model.begin()
        await model.task?.value
        #expect(model.hasSignedIn)

        // The next opening starts over.
        model.present(replacingSignIn: false)
        #expect(!model.hasSignedIn)
    }

    @Test("outside Settings, the advice names the place of the token field")
    func adviceOutsideSettings() {
        let message = CloudflareSettingsSignInModel.message(
            for: CloudflareSignInAttempt.signInDidNotOpenMessage, replacingSignIn: false, isInSettings: false)
        #expect(message == "Cloudflare sign-in didn't open. Try again, or paste a Cloudflare API token in Settings ▸ Hosting.")
    }
}
