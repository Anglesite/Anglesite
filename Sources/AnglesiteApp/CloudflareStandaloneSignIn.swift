import SwiftUI
import AnglesiteCore

/// Signs in to Cloudflare from a flow that has no parked deploy to resume — the New Site chooser's
/// EmDash search (#2106), Buy a Domain (#2290) and Settings. The same OAuth flow, scope and stored
/// credential as Publish Site's sign-in (`DeployModel.signInWithCloudflare()`), so one sign-in
/// serves every Cloudflare feature. The caller owns the `CloudflareSignInAttempt`, so its view can show the
/// same stall hint Publish Site shows (#2308); the caller decides what "signed in" lets it do next.
@MainActor
enum CloudflareStandaloneSignIn {
    enum Outcome: Equatable {
        case signedIn
        case cancelled
        /// Already logged; `message` is ready to show, `detail` goes behind Show Details (#2292).
        case failed(message: String, detail: String? = nil)
    }

    /// - Parameter context: Names the calling flow in Debug-pane lines (e.g. `"New Site"`,
    ///   `"Buy a Domain"`), so a reader can tell which sign-in failed.
    static func signIn(
        context: String,
        attempt: CloudflareSignInAttempt,
        keychain: any SecretStore = KeychainStore(),
        logCenter: LogCenter = .shared,
        coordinator: CloudflareOAuthRefreshCoordinator = .shared
    ) async -> Outcome {
        switch await attempt.run(context: context) {
        case .signedIn(let result):
            do {
                // Through the coordinator: in Settings an older sign-in can still be stored, and a
                // refresh of it may be in flight.
                try await coordinator.signIn(
                    CloudflareOAuthCredential(
                        accessToken: result.token.accessToken,
                        refreshToken: result.token.refreshToken,
                        expiresAt: result.token.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) },
                        tokenEndpoint: result.tokenEndpoint),
                    in: keychain)
                CloudflareSignInNeed.lastSignedIn = Date()
                return .signedIn
            } catch {
                await logCenter.append(
                    source: "cloudflare-oauth-sign-in", stream: .stderr,
                    text: "Cloudflare sign-in from \(context) couldn't be saved: \(error)")
                return .failed(
                    message: CloudflareSignInAttempt.signInFailedMessage,
                    detail: OwnerPhrasing.technicalDetail(for: error))
            }
        case .cancelled:
            return .cancelled
        case .failed(let message, let detail):
            return .failed(message: message, detail: detail)
        }
    }
}
