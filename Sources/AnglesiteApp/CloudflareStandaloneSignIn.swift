import SwiftUI
import AnglesiteCore
import AuthenticationServices

/// Signs in to Cloudflare from a flow that has no parked deploy to resume — the New Site chooser's
/// EmDash search (#2106) and Buy a Domain (#2290). The same OAuth flow, scope and stored credential
/// as Publish Site's sign-in (`DeployModel.signInWithCloudflare()`), so one sign-in serves every
/// Cloudflare feature. A failure is logged in full and reported plainly; the caller decides what
/// "signed in" lets it do next.
@MainActor
enum CloudflareStandaloneSignIn {
    enum Outcome: Equatable { case signedIn, cancelled, failed }

    /// - Parameter context: Names the calling flow in the Debug-pane line a failure writes
    ///   (e.g. `"New Site"`, `"Buy a Domain"`), so a reader can tell which sign-in failed.
    static func signIn(
        context: String,
        keychain: any SecretStore = KeychainStore(),
        logCenter: LogCenter = .shared,
        oauthSignIn: CloudflareOAuthSignIn = CloudflareOAuthSignIn(
            client: CloudflareOAuthClient(scope: AnglesiteTokenTemplate.oauthScope),
            present: CloudflareOAuthSignIn.defaultPresenter)
    ) async -> Outcome {
        do {
            let result = try await oauthSignIn.run()
            try keychain.writeCloudflareOAuthCredential(CloudflareOAuthCredential(
                accessToken: result.token.accessToken,
                refreshToken: result.token.refreshToken,
                expiresAt: result.token.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) },
                tokenEndpoint: result.tokenEndpoint))
            return .signedIn
        } catch is CancellationError {
            return .cancelled
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return .cancelled
        } catch CloudflareOAuthError.callbackDenied {
            return .cancelled
        } catch {
            await logCenter.append(
                source: "cloudflare-oauth-sign-in", stream: .stderr,
                text: "Cloudflare sign-in from \(context) failed: \(error)")
            return .failed
        }
    }
}
