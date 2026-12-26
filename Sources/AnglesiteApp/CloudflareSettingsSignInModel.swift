import SwiftUI
import AnglesiteCore

/// The Cloudflare sign-in in Settings ▸ Advanced ▸ Credentials. Unlike Publish Site's, nothing waits
/// for it, so signing in here publishes nothing. It also replaces a sign-in that Cloudflare refuses
/// or that lacks a permission, with no Sign Out first.
///
/// The sheet is `CloudflareOAuthSignInView`, as in every other flow that signs in.
@MainActor
@Observable
final class CloudflareSettingsSignInModel {
    /// Bound to the sheet. Closing it by any route goes through `cancel()`.
    var isPresented = false
    private(set) var verification: CloudflareTokenVerification = .idle
    /// The running sign-in, so `cancel()` can stop one still waiting on the system window.
    /// Exposed read-only so tests can await it.
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    /// The shared "no window appeared" advice (#1951).
    var hint: String? { attempt.hint }

    private let attempt: CloudflareSignInAttempt
    @ObservationIgnored private let signIn: @MainActor (CloudflareSignInAttempt) async -> CloudflareStandaloneSignIn.Outcome

    /// - Parameter signIn: Runs the sign-in and stores the credential. `nil` means the production
    ///   flow (`CloudflareStandaloneSignIn`); optional rather than a closure default per #1990.
    init(
        attempt: CloudflareSignInAttempt? = nil,
        signIn: (@MainActor (CloudflareSignInAttempt) async -> CloudflareStandaloneSignIn.Outcome)? = nil
    ) {
        self.attempt = attempt ?? CloudflareSignInAttempt()
        self.signIn = signIn ?? { await CloudflareStandaloneSignIn.signIn(context: "Settings", attempt: $0) }
    }

    /// The row's button: opens the sheet, which says what the access is for before it asks.
    func present() {
        verification = .idle
        isPresented = true
    }

    /// The sheet's "Sign in with Cloudflare" button. No-op while a sign-in is running. The sheet
    /// closes on success.
    func begin() {
        guard task == nil else { return }
        verification = .checking
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await signIn(attempt)
            // `cancel()` already reset the sheet and cleared `task`, which may now name a newer
            // sign-in, so a late outcome must not touch either.
            guard !Task.isCancelled else { return }
            task = nil
            switch outcome {
            case .signedIn:
                verification = .idle
                isPresented = false
            case .cancelled:
                verification = .idle
            case .failed(let message, let detail):
                verification = .failed(message: message, detail: detail)
            }
        }
    }

    /// The sheet's Cancel button, and every other way the sheet closes.
    func cancel() {
        task?.cancel()
        task = nil
        isPresented = false
        verification = .idle
    }
}
