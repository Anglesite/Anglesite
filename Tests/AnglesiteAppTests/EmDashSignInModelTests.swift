import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// #2308: the Cloudflare sign-in behind New Site ▸ EmDash ▸ Connect One I Already Have.
/// `.timeLimit`: see #1349.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct EmDashSignInModelTests {
    /// A search whose token comes from `token`, so a test can "sign in" by setting it.
    private final class TokenBox: @unchecked Sendable {
        var value: String?
    }

    private func search(token: TokenBox) -> EmDashInstallSearch {
        EmDashInstallSearch(
            tokenSource: { token.value }, accountIDSource: { _ in "acct" }, installsSource: { _, _ in [] })
    }

    @Test func signedInRunsTheSearchAgain() async {
        let token = TokenBox()
        let search = search(token: token)
        await search.search()
        #expect(search.state == .needsSignIn)

        let model = EmDashSignInModel(search: search, signIn: { _ in
            token.value = "tok"
            return .signedIn
        })
        model.begin()
        #expect(model.isSigningIn)
        let task = model.task
        await task?.value

        #expect(!model.isSigningIn)
        #expect(search.state == .found([]))
    }

    /// The shared attempt's specific reason replaces the generic "Couldn't sign in" text.
    @Test func failureShowsTheSpecificReason() async {
        let token = TokenBox()
        let search = search(token: token)
        await search.search()
        let model = EmDashSignInModel(search: search, signIn: { _ in .failed(message: "macOS wouldn't open the window.") })
        model.begin()
        await model.task?.value

        #expect(search.state == .failed(.signInFailed))
        #expect(model.message(for: .signInFailed) == "macOS wouldn't open the window.")
        #expect(model.message(for: .unavailable) == EmDashSetupRow.message(for: .unavailable))
    }

    /// Cancel returns the row to "Sign In to Cloudflare…"; a late outcome changes nothing, and a
    /// second sign-in can't start until the cancelled one has finished.
    @Test func cancelLeavesTheRowReadyToSignInAgain() async {
        let token = TokenBox()
        let search = search(token: token)
        await search.search()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = EmDashSignInModel(search: search, signIn: { _ in
            for await _ in gate { break }
            return .failed(message: "late")
        })
        model.begin()
        let first = model.task
        model.cancel()
        model.begin() // still unwinding: no second run
        #expect(model.task == first)

        open.yield()
        open.finish()
        await first?.value

        #expect(!model.isSigningIn)
        #expect(search.state == .needsSignIn)
        #expect(model.failureMessage == nil)
    }
}
