import SwiftUI
import AnglesiteCore

/// The Cloudflare sign-in in Settings ▸ Hosting, and in every feature that finds no usable sign-in
/// (`CloudflareSignInPrompt`). Unlike Publish Site's, signing in here publishes nothing. It also replaces a sign-in that Cloudflare refuses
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
    /// An older sign-in is stored. Anglesite uses it before a pasted token, so the advice for a
    /// failed sign-in has to put Sign Out first.
    @ObservationIgnored private var replacesSignIn = false
    /// The last opening of the sheet ended with a sign-in.
    @ObservationIgnored private(set) var hasSignedIn = false
    @ObservationIgnored private let isInSettings: Bool
    @ObservationIgnored private let signIn: @MainActor (CloudflareSignInAttempt) async -> CloudflareStandaloneSignIn.Outcome

    /// - Parameters:
    ///   - isInSettings: Whether the sheet is in Settings, next to Sign Out and the token field. Its
    ///     advice for a failed sign-in names those only there.
    ///   - signIn: Runs the sign-in and stores the credential. `nil` means the production
    ///     flow (`CloudflareStandaloneSignIn`); optional rather than a closure default per #1990.
    init(
        attempt: CloudflareSignInAttempt? = nil, isInSettings: Bool = true,
        signIn: (@MainActor (CloudflareSignInAttempt) async -> CloudflareStandaloneSignIn.Outcome)? = nil
    ) {
        self.attempt = attempt ?? CloudflareSignInAttempt()
        self.isInSettings = isInSettings
        let context = isInSettings ? "Settings" : "a feature"
        self.signIn = signIn ?? { await CloudflareStandaloneSignIn.signIn(context: context, attempt: $0) }
    }

    /// The row's button: opens the sheet, which says what the access is for before it asks.
    func present(replacingSignIn: Bool) {
        replacesSignIn = replacingSignIn
        hasSignedIn = false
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
                hasSignedIn = true
                verification = .idle
                isPresented = false
            case .cancelled:
                verification = .idle
            case .failed(let message, let detail):
                verification = .failed(
                    message: Self.message(for: message, replacingSignIn: replacesSignIn, isInSettings: isInSettings),
                    detail: detail)
            }
        }
    }

    /// The shared failure messages are written for a publish. Here nothing is published, and the owner
    /// can be in Settings already, so each gets its own words.
    static func message(for shared: String, replacingSignIn: Bool, isInSettings: Bool = true) -> String {
        let problem: String
        switch shared {
        case CloudflareSignInAttempt.signInDidNotOpenMessage:
            problem = String(localized: "Cloudflare sign-in didn't open.")
        case CloudflareSignInAttempt.signInRefusedMessage:
            problem = String(localized: "Cloudflare didn't accept the sign-in.")
        case CloudflareSignInAttempt.signInFailedMessage:
            return String(localized: "Anglesite couldn't sign in to Cloudflare. Try again in a moment.")
        default:
            return shared
        }
        guard isInSettings else {
            return problem + " " + String(localized: "Try again, or paste a Cloudflare API token in Settings ▸ Hosting.")
        }
        let next = replacingSignIn
            ? String(localized: "Try again. If it fails again, click Cancel, then Sign Out, and paste a Cloudflare API token under Use an API Token Instead.")
            : String(localized: "Try again, or click Cancel and paste a Cloudflare API token under Use an API Token Instead.")
        return problem + " " + next
    }

    /// The sheet's Cancel button, and every other way the sheet closes.
    func cancel() {
        task?.cancel()
        task = nil
        isPresented = false
        verification = .idle
    }
}
