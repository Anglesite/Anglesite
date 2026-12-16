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
        /// Already logged; `message` is ready to show. `detail` is the technical reason for
        /// Show Details (#2292), or `nil` when the Debug pane has it all.
        case failed(message: String, detail: String? = nil)
    }

    /// Shown under the sign-in spinner once a pending sign-in has been silent for
    /// `stallHintDelay`. `nil` whenever no sign-in is pending or it reported back in time.
    private(set) var hint: String?

    /// Numbers each `run`, so a run that is still unwinding after Cancel can't set or clear the
    /// hint of the run that replaced it (#2331 review).
    @ObservationIgnored private var generation = 0
    /// The `generation` whose OAuth flow is still pending; `nil` once it has returned or thrown.
    /// The stall step checks it before it logs and again before it shows the hint, because the
    /// flow can finish while the stall step waits on the log.
    @ObservationIgnored private var pendingGeneration: Int?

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
        generation += 1
        let mine = generation
        pendingGeneration = mine
        hint = nil
        defer {
            if pendingGeneration == mine { pendingGeneration = nil }
            if generation == mine { hint = nil }
        }
        do {
            let oauthSignIn = oauthSignIn
            let result = try await SignInDeadline.run(
                timeout: timeout,
                stallAfter: stallHintDelay,
                onStall: { [weak self] in
                    guard await self?.isPending(mine) == true else { return }
                    // Log before showing the hint, so a reader who reacts to it finds the line.
                    await logCenter.append(
                        source: source, stream: .stderr,
                        text: Self.unverifiedAssociationDiagnostic(context: context, silentFor: stallHintDelay))
                    await self?.showStallHint(for: mine)
                },
                operation: { [weak self] in
                    // Mark the flow ended on the main actor before this child returns, so a stall
                    // step that runs after this point sees it and stays quiet.
                    do {
                        let result = try await oauthSignIn.run()
                        await self?.flowEnded(mine)
                        return result
                    } catch {
                        await self?.flowEnded(mine)
                        throw error
                    }
                })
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
            // Owner copy says what happened, what is safe, and one next step (#2292); the
            // Associated Domains diagnosis is in the Debug-pane line above.
            return .failed(message: Self.signInDidNotOpenMessage)
        } catch CloudflareOAuthPresentationError.sessionRejectedBeforePresenting(let reason) {
            // `start()` succeeded but macOS refused to present — reported as `canceledLogin`, which
            // the presenter has already told apart from a real cancel (#1951).
            await logCenter.append(
                source: source, stream: .stderr,
                text: "macOS rejected the Cloudflare sign-in session from \(context) before it could present ("
                    + (reason ?? "no reason reported") + "). Most likely " + Self.unverifiedAssociationRemedy)
            return .failed(message: Self.signInDidNotOpenMessage)
        } catch CloudflareOAuthPresentationError.sessionFailedToStart {
            // The browser sheet never presented — not a user cancel. Most commonly a Debug build
            // signed without the Associated Domains entitlement that `.https(host:path:)` callback
            // matching needs (#1766).
            await logCenter.append(
                source: source, stream: .stderr,
                text: "Cloudflare sign-in session from \(context) failed to start — this build likely lacks the "
                    + "Associated Domains entitlement (com.apple.developer.associated-domains) "
                    + "that OAuth callback matching needs (common on an ad-hoc Debug build). Fix: sign the "
                    + "build with a real Team (see xcconfig/Signing-Debug.local.xcconfig.example) or paste a "
                    + "legacy Cloudflare API token in Settings ▸ Advanced ▸ Credentials.")
            // The developer detail is in the Debug-pane line; the owner gets the consequence.
            return .failed(message: Self.signInDidNotOpenMessage)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return .cancelled
        } catch CloudflareOAuthError.callbackDenied {
            // Declined on Cloudflare's own consent screen — same as closing the window.
            return .cancelled
        } catch CloudflareOAuthError.callbackError(let errorCode, let description) {
            // A real OAuth configuration problem (e.g. `invalid_scope`), not a cancel. The owner
            // can't fix the request, so the message gives the pasted-token workaround; Cloudflare's
            // code and `error_description` (#1856) go behind Show Details (#2292).
            await logCenter.append(
                source: source, stream: .stderr,
                text: "Cloudflare sign-in from \(context) was rejected (\(errorCode)): \(description)")
            return .failed(
                message: Self.signInRefusedMessage,
                detail: "Cloudflare refused the sign-in (\(errorCode)): \(description)")
        } catch {
            // Includes `.stateMismatch`. The raw error can carry a Cloudflare API response body
            // that isn't fit to show a site owner, so the message is plain and the error goes
            // behind Show Details (#2292).
            await logCenter.append(
                source: source, stream: .stderr,
                text: "Cloudflare sign-in from \(context) failed: \(error)")
            return .failed(message: Self.signInFailedMessage, detail: OwnerPhrasing.technicalDetail(for: error))
        }
    }

    private func isPending(_ run: Int) -> Bool {
        pendingGeneration == run
    }

    private func flowEnded(_ run: Int) {
        if pendingGeneration == run { pendingGeneration = nil }
    }

    private func showStallHint(for run: Int) {
        guard pendingGeneration == run, generation == run else { return }
        hint = String(localized: """
            Still waiting for Cloudflare. If no sign-in window appeared, click Cancel and try \
            again.
            """)
    }

    /// The owner-facing line for the three ways Cloudflare sign-in can fail to open on this Mac
    /// (#1766, #1951). The cause is how this copy of the app was signed, which the owner can't
    /// fix, so the message says what happened, what is safe, and the workaround that does work:
    /// a pasted API token (#2292). The signing diagnosis goes only to the Debug pane.
    nonisolated static var signInDidNotOpenMessage: String {
        String(localized: """
            Cloudflare sign-in didn't open. Nothing was published, and your edits are saved. Try \
            again, or paste a Cloudflare API token in Settings ▸ Advanced ▸ Credentials.
            """)
    }

    /// Cloudflare answered the sign-in with an OAuth error (`CloudflareOAuthError.callbackError`).
    /// A retry sends the same request, so the next step offers the pasted-token workaround too.
    nonisolated static var signInRefusedMessage: String {
        String(localized: """
            Cloudflare didn't accept the sign-in. Nothing was published, and your edits are saved. \
            Try again, or paste a Cloudflare API token in Settings ▸ Advanced ▸ Credentials.
            """)
    }

    /// Any other sign-in failure, such as a token exchange that failed or a state mismatch. The
    /// error goes behind Show Details.
    nonisolated static var signInFailedMessage: String {
        String(localized: """
            Anglesite couldn't sign in to Cloudflare. Nothing was published, and your edits are \
            saved. Try again in a moment.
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
