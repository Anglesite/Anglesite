import SwiftUI
import AnglesiteCore
import AuthenticationServices

/// One Cloudflare sign-in attempt, the same in every flow that signs in (#2308): Publish Site
/// (`DeployModel`), Buy a Domain (`BuyDomainModel`) and New Site ▸ EmDash (`EmDashSetupRow`).
/// It bounds the attempt with `SignInDeadline`, shows `hint` while a sign-in stays silent (#1951),
/// writes the likely cause to the Debug pane, and turns every failure into one plain message.
/// It does not store the credential: each caller decides what a sign-in lets it do next.
@MainActor
@Observable
final class CloudflareSignInAttempt {
    enum Outcome {
        case signedIn(CloudflareOAuthSignIn.Result)
        /// The owner closed the window, declined on Cloudflare's page, or clicked Cancel.
        case cancelled
        /// Already logged; `message` is ready to show.
        case failed(message: String)
    }

    /// Shown under the sign-in spinner once a pending sign-in has been silent for
    /// `stallHintDelay`. `nil` whenever no sign-in is pending or it reported back in time.
    private(set) var hint: String?

    @ObservationIgnored private let oauthSignIn: CloudflareOAuthSignIn
    @ObservationIgnored private let logCenter: LogCenter
    /// Upper bound on one attempt. A real sign-in takes as long as the owner takes on Cloudflare's
    /// pages, so this is a safety net, not a UX budget (#1951).
    @ObservationIgnored private let timeout: Duration
    /// The app can't observe whether the system's sign-in window presented, so past this point it
    /// advises (Cancel is always available) rather than guessing at a failure.
    @ObservationIgnored private let stallHintDelay: Duration

    init(
        oauthSignIn: CloudflareOAuthSignIn = CloudflareOAuthSignIn(
            client: CloudflareOAuthClient(scope: AnglesiteTokenTemplate.oauthScope),
            present: CloudflareOAuthSignIn.defaultPresenter),
        logCenter: LogCenter = .shared,
        timeout: Duration = .seconds(600),
        stallHintDelay: Duration = .seconds(20)
    ) {
        self.oauthSignIn = oauthSignIn
        self.logCenter = logCenter
        self.timeout = timeout
        self.stallHintDelay = stallHintDelay
    }

    /// Runs the OAuth flow. Cancelling the calling task cancels the system sign-in window too
    /// (see `CloudflareOAuthSignIn.defaultPresenter`) and returns `.cancelled`.
    /// - Parameter context: Names the calling flow in Debug-pane lines (e.g. `"Buy a Domain"`).
    func run(context: String) async -> Outcome {
        let source = "cloudflare-oauth-sign-in"
        let logCenter = logCenter
        let stallHintDelay = stallHintDelay
        hint = nil
        defer { hint = nil }
        do {
            let oauthSignIn = oauthSignIn
            let result = try await SignInDeadline.run(
                timeout: timeout,
                stallAfter: stallHintDelay,
                onStall: { [weak self] in
                    // Log before showing the hint, so a reader who reacts to it finds the line.
                    await logCenter.append(
                        source: source, stream: .stderr,
                        text: Self.unverifiedAssociationDiagnostic(context: context, silentFor: stallHintDelay))
                    await self?.showStallHint()
                },
                operation: { try await oauthSignIn.run() })
            return .signedIn(result)
        } catch is CancellationError {
            return .cancelled
        } catch is SignInDeadline.TimedOut {
            // Neither a callback nor an error within the bound. Observed (#1951) when macOS has
            // the Associated Domains entitlement but hasn't verified the association for this copy
            // of the app: the system session host rejects the session and nothing tells the app.
            await logCenter.append(
                source: source, stream: .stderr,
                text: "Cloudflare sign-in from \(context) never reported back within \(Self.seconds(timeout))s; giving up. "
                    + Self.unverifiedAssociationDiagnostic(context: context, silentFor: timeout))
            return .failed(message: String(localized: """
                Cloudflare's sign-in never finished. If no sign-in window appeared, macOS hasn't \
                verified this build's Associated Domains — the Debug pane has the fix — or paste a \
                legacy Cloudflare API token in Settings ▸ Advanced ▸ Credentials.
                """))
        } catch CloudflareOAuthPresentationError.sessionRejectedBeforePresenting(let reason) {
            // `start()` succeeded but macOS refused to present — reported as `canceledLogin`, which
            // the presenter has already told apart from a real cancel (#1951).
            await logCenter.append(
                source: source, stream: .stderr,
                text: "macOS rejected the Cloudflare sign-in session from \(context) before it could present ("
                    + (reason ?? "no reason reported") + "). Most likely " + Self.unverifiedAssociationRemedy)
            return .failed(message: String(localized: """
                macOS wouldn't open the Cloudflare sign-in window: this build's Associated Domains \
                aren't verified on this Mac. The Debug pane has the fix, or paste a legacy \
                Cloudflare API token in Settings ▸ Advanced ▸ Credentials.
                """))
        } catch CloudflareOAuthPresentationError.sessionFailedToStart {
            // The browser sheet never presented — not a user cancel. Most commonly a Debug build
            // signed without the Associated Domains entitlement that `.https(host:path:)` callback
            // matching needs (#1766).
            await logCenter.append(
                source: source, stream: .stderr,
                text: "Cloudflare sign-in session from \(context) failed to start — this build likely lacks the "
                    + "Associated Domains entitlement (com.apple.developer.associated-domains) "
                    + "that OAuth callback matching needs.")
            return .failed(message: """
                Cloudflare sign-in needs the Associated Domains entitlement, which this build \
                doesn't carry (common on an ad-hoc Debug build). Sign the build with a real Team \
                (see xcconfig/Signing-Debug.local.xcconfig.example) or paste a legacy Cloudflare \
                API token in Settings ▸ Advanced ▸ Credentials.
                """)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return .cancelled
        } catch CloudflareOAuthError.callbackDenied {
            // Declined on Cloudflare's own consent screen — same as closing the window.
            return .cancelled
        } catch CloudflareOAuthError.callbackError(let errorCode, let description) {
            // A real OAuth configuration problem (e.g. `invalid_scope`). `error_description` is
            // meant to be end-user-readable per the OAuth spec, so it's shown directly (#1856).
            await logCenter.append(
                source: source, stream: .stderr,
                text: "Cloudflare sign-in from \(context) was rejected (\(errorCode)): \(description)")
            return .failed(message: "Cloudflare rejected the sign-in request: \(description)")
        } catch {
            // Includes `.stateMismatch`. The raw error can carry a Cloudflare API response body
            // that isn't fit to show a site owner, so only a plain message reaches the UI.
            await logCenter.append(
                source: source, stream: .stderr,
                text: "Cloudflare sign-in from \(context) failed: \(error)")
            return .failed(message: String(localized: "Couldn't sign in to Cloudflare. Try again in a moment."))
        }
    }

    private func showStallHint() {
        hint = String(localized: """
            Still waiting for Cloudflare. If no sign-in window appeared, click Cancel and try \
            again — the Debug pane has details.
            """)
    }

    private nonisolated static func seconds(_ duration: Duration) -> Int64 {
        duration.components.seconds
    }

    /// Debug-pane text for a sign-in that has been silent for `silentFor`: the likely cause and
    /// how to confirm and fix it, for whoever runs this build (#1951). Shared by the stall hint
    /// and the timeout so the two can't drift apart.
    private nonisolated static func unverifiedAssociationDiagnostic(context: String, silentFor: Duration) -> String {
        "Cloudflare sign-in from \(context) has been silent for \(seconds(silentFor))s. If no sign-in window "
            + "appeared, most likely " + unverifiedAssociationRemedy
    }

    /// The one cause every #1951 branch points at, and what to do about it.
    private nonisolated static var unverifiedAssociationRemedy: String {
        "macOS hasn't verified this build's Associated Domains "
            + "(webcredentials:\(CloudflareOAuthConfiguration.redirectURI.host ?? "")): the system "
            + "session host then refuses the session (\"not associated with domain\"). Confirm with: "
            + "log show --last 10m --predicate 'process == \"SafariLaunchAgent\" AND category == "
            + "\"AuthenticationSession\"'. Fix: launch a copy installed in /Applications or "
            + "~/Applications so macOS associates it, or paste a legacy Cloudflare API token in "
            + "Settings ▸ Advanced ▸ Credentials."
    }
}
