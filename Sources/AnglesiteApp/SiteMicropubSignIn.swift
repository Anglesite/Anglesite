import AppKit
import AuthenticationServices
import AnglesiteCore
import AnglesiteIOS

/// macOS conformer of `SiteWebAuthenticating` (`AnglesiteIOS/MicropubOnboardingModel.swift`) —
/// the per-site IndieAuth sign-in adapter `MicropubOnboardingModel` needs on the Mac. Presents an
/// `ASWebAuthenticationSession` directly (unlike the iOS counterpart, `SessionWebAuthenticator`
/// in `AnglesiteMobile/SiteSignInScreen.swift`, which drives SwiftUI's `webAuthenticationSession`
/// environment — not available here since this isn't a View). Matches a custom-scheme callback
/// (IndieAuth's redirect URI) rather than an Associated-Domains HTTPS callback.
///
/// `ASWebAuthenticationSession` doesn't retain itself, and `presentationContextProvider` is a
/// *weak* property, so both need a strong owner until the system calls the completion handler: a
/// local in the `withCheckedThrowingContinuation` closure is gone as soon as `.start()` returns.
/// `CloudflareOAuthSignIn.LiveSession` is that owner. The completion handler captures it, and it
/// holds the session, which holds the handler: a deliberate cycle that `release()` breaks when the
/// handler runs.
struct SiteMicropubSignIn: SiteWebAuthenticating {
    @MainActor
    func authenticate(authorizeURL: URL, callbackScheme: String) async throws -> URL {
        let live = CloudflareOAuthSignIn.LiveSession()
        return try await withCheckedThrowingContinuation { continuation in
            let contextProvider = SiteMicropubSignInPresentationContext()
            let session = ASWebAuthenticationSession(
                url: authorizeURL,
                callback: .customScheme(callbackScheme)
            ) { @Sendable callbackURL, error in
                // `@Sendable`: without it the closure belongs to the main actor, and Swift 6 stops
                // the app if the system calls it on another thread.
                defer { live.release() }
                continuation.resume(with: Self.mapCompletion(callbackURL: callbackURL, error: error))
            }
            live.hold(session, context: contextProvider)
            session.presentationContextProvider = contextProvider
            session.start()
        }
    }

    /// Pure mapping from `ASWebAuthenticationSession`'s completion-handler arguments to the
    /// `Result` `authenticate` resolves with. Split out from the closure above so the
    /// cancellation/error-mapping logic — the only part of this type with any real branching —
    /// is unit-testable without driving a real `ASWebAuthenticationSession`, which needs system
    /// UI and can't run headlessly.
    static func mapCompletion(callbackURL: URL?, error: Error?) -> Result<URL, Error> {
        if let callbackURL {
            return .success(callbackURL)
        } else if let error = error as? ASWebAuthenticationSessionError,
            error.code == .canceledLogin
        {
            return .failure(SiteWebAuthenticationCancelled())
        } else {
            return .failure(error ?? SiteWebAuthenticationCancelled())
        }
    }
}

/// Anchors the sign-in sheet to the app's key window — same approach as
/// `CloudflareOAuthPresentationContext`, kept as its own type because it's a distinct sign-in
/// flow (Micropub/IndieAuth, not Cloudflare OAuth).
private final class SiteMicropubSignInPresentationContext: NSObject,
    ASWebAuthenticationPresentationContextProviding
{
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}
