import Testing
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// The Cloudflare sign-in in Settings. `.timeLimit`: see #1349.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CloudflareSettingsSignInModelTests {
    @Test("the sheet opens before anything signs in, and closes once signed in")
    func signedIn() async {
        var signIns = 0
        let model = CloudflareSettingsSignInModel(signIn: { _ in signIns += 1; return .signedIn })
        model.present(replacingSignIn: false)
        #expect(model.isPresented)
        #expect(signIns == 0)

        model.begin()
        #expect(model.verification == .checking)
        await model.task?.value

        #expect(signIns == 1)
        #expect(!model.isPresented)
        #expect(model.verification == .idle)
    }

    @Test("a failed sign-in keeps the sheet open with its reason, and can run again")
    func failed() async {
        let outcome = LockedValue(CloudflareStandaloneSignIn.Outcome.failed(message: "It didn't open.", detail: "raw"))
        let model = CloudflareSettingsSignInModel(signIn: { _ in outcome.value })
        model.present(replacingSignIn: false)
        model.begin()
        await model.task?.value
        #expect(model.isPresented)
        #expect(model.verification == .failed(message: "It didn't open.", detail: "raw"))

        outcome.value = .signedIn
        model.begin()
        await model.task?.value
        #expect(!model.isPresented)
    }

    @Test("declining on Cloudflare's page leaves the sheet ready to try again")
    func declined() async {
        let model = CloudflareSettingsSignInModel(signIn: { _ in .cancelled })
        model.present(replacingSignIn: false)
        model.begin()
        await model.task?.value
        #expect(model.isPresented)
        #expect(model.verification == .idle)
    }

    @Test("Cancel closes the sheet, and a late outcome doesn't change it")
    func cancelled() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = CloudflareSettingsSignInModel(signIn: { _ in
            // Not cancellation-aware on purpose: the outcome arrives after Cancel.
            await Task { for await _ in gate { break } }.value
            return .failed(message: "late")
        })
        model.present(replacingSignIn: false)
        model.begin()
        let first = model.task
        model.cancel()
        #expect(!model.isPresented)

        open.yield()
        open.finish()
        await first?.value
        #expect(!model.isPresented)
        #expect(model.verification == .idle)
    }

    /// A stored sign-in is used before a pasted token, so pasting one without Sign Out does nothing.
    @Test("the advice says to sign out before pasting a token only when a sign-in is stored")
    func failureAdvice() async {
        let model = CloudflareSettingsSignInModel(signIn: { _ in
            .failed(message: CloudflareSignInAttempt.signInRefusedMessage, detail: "raw")
        })
        model.present(replacingSignIn: true)
        model.begin()
        await model.task?.value
        #expect(model.verification == .failed(
            message: "Cloudflare didn't accept the sign-in. Try again. If it fails again, click Cancel, then Sign Out, and paste a Cloudflare API token under Use an API Token Instead.",
            detail: "raw"))

        #expect(CloudflareSettingsSignInModel.message(
            for: CloudflareSignInAttempt.signInDidNotOpenMessage, replacingSignIn: false)
            == "Cloudflare sign-in didn't open. Try again, or click Cancel and paste a Cloudflare API token under Use an API Token Instead.")
        #expect(CloudflareSettingsSignInModel.message(
            for: CloudflareSignInAttempt.signInFailedMessage, replacingSignIn: true)
            == "Anglesite couldn't sign in to Cloudflare. Try again in a moment.")
    }
}
