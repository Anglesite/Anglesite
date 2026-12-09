import SwiftUI
import AnglesiteCore

/// The Cloudflare sign-in behind New Site ▸ EmDash ▸ Connect One I Already Have (#2106, #2308).
/// Kept out of `EmDashSetupRow` so it is testable like Buy a Domain's and Publish Site's: one
/// sign-in at a time, Cancel, the shared stall hint, and the specific reason a sign-in failed.
/// Owned by the New Site session, so it lives as long as the chooser, not one view value.
@MainActor
@Observable
final class EmDashSignInModel {
    /// The running sign-in, so `cancel()` can stop one still waiting on the system window.
    /// Stays set until that task has finished, so a quick Cancel → Sign In can't overlap two runs.
    private(set) var task: Task<Void, Never>?
    /// The plain reason the last sign-in failed, shown in place of the generic message.
    private(set) var failureMessage: String?

    let attempt: CloudflareSignInAttempt
    var hint: String? { attempt.hint }
    var isSigningIn: Bool { task != nil }

    @ObservationIgnored private let search: EmDashInstallSearch
    @ObservationIgnored private let signIn: @MainActor (CloudflareSignInAttempt) async -> CloudflareStandaloneSignIn.Outcome

    /// - Parameter signIn: Runs the sign-in and stores the credential. `nil` means the production
    ///   flow (`CloudflareStandaloneSignIn`); optional rather than a closure default per #1990.
    init(
        search: EmDashInstallSearch,
        attempt: CloudflareSignInAttempt? = nil,
        signIn: (@MainActor (CloudflareSignInAttempt) async -> CloudflareStandaloneSignIn.Outcome)? = nil
    ) {
        self.search = search
        self.attempt = attempt ?? CloudflareSignInAttempt()
        self.signIn = signIn ?? { await CloudflareStandaloneSignIn.signIn(context: "New Site", attempt: $0) }
    }

    /// The row's "Sign In to Cloudflare…" button. No-op while a sign-in is running or unwinding.
    func begin() {
        guard task == nil else { return }
        failureMessage = nil
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await signIn(attempt)
            task = nil
            // Cancel (or leaving the chooser) already decided; a late outcome changes nothing.
            guard !Task.isCancelled else { return }
            switch outcome {
            case .signedIn:
                await search.search()
            case .cancelled:
                break
            case .failed(let message, let detail):
                failureMessage = message
                search.signInFailed(detail: detail)
            }
        }
    }

    /// The row's Cancel button, and leaving the chooser.
    func cancel() {
        task?.cancel()
    }

    /// What the row says for `failure`: the specific reason for a failed sign-in, else the usual text.
    func message(for failure: EmDashInstallSearch.Failure) -> String {
        if failure == .signInFailed, let failureMessage { return failureMessage }
        return EmDashSetupRow.message(for: failure)
    }
}
