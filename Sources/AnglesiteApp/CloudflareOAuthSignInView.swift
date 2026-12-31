import SwiftUI

/// Modal Cloudflare OAuth sign-in: say why the owner needs to sign in and what Anglesite will do
/// with the access, then one button drives the whole flow. Shown by Publish Site's first deploy
/// (`DeployModel`, #1204) and by Buy a Domain (`BuyDomainModel`, #2290) when no Cloudflare
/// credential is usable, and by Settings (`CloudflareSettingsSignInModel`) at any time. Replaces the old pasted-token prompt — no dashboard link, no paste field
/// (W3C COGA Objective 6: never make the owner carry a code between screens).
///
/// The view is model-agnostic: each caller passes its own sign-in progress and actions, so the
/// flows show the same words about access but resume different work once signed in.
struct CloudflareOAuthSignInView: View {
    /// One sentence on why *this* flow needs Cloudflare (e.g. "Publishing needs…").
    let reason: String
    let tokenVerification: CloudflareTokenVerification
    /// Advisory shown under the spinner when a sign-in has been silent too long (#1951). `nil`
    /// hides it. Required, so no caller can forget it: every flow gets the same advice (#2308).
    let signInHint: String?
    let onSignIn: () -> Void
    let onCancel: () -> Void
    /// "Use GitHub Instead", under Other Options, for the one flow that has another place to go
    /// (#1266). `nil` shows no disclosure.
    var onUseGitHub: (() -> Void)?

    @Environment(\.openURL) private var openURL

    /// Cloudflare's own sign-up page. The account is the owner's to make, so Anglesite only opens it.
    static let createAccountURL = URL(string: "https://dash.cloudflare.com/sign-up")!

    /// What Anglesite does with the Cloudflare access it asks for. Meridian rule: before sending
    /// the owner to another company's sign-in, say why *and* what the app will do with access.
    /// Kept in step with `AnglesiteTokenTemplate.oauthScope` — publishing (Workers, storage),
    /// the address (DNS, Registrar), email (Email Routing), protection (zone settings, WAF,
    /// Turnstile), visitor numbers (Analytics), error reports (Observability), the copy of the
    /// site's files (Artifacts) and the assistant (Workers AI). Registrar purchases only ever
    /// happen after the owner confirms a price in Buy a Domain.
    static let accessExplanation = String(localized: """
        Anglesite uses this access to put your website online, connect its address and email, \
        protect it, show its visitor numbers, report its errors, keep a copy of its files in \
        your Cloudflare account when you ask for one, and run the assistant on Cloudflare if you \
        choose that model. Anglesite buys nothing unless you approve the price first. The \
        sign-in stays on this Mac. To remove it, use Sign Out in Settings ▸ \
        Advanced ▸ Credentials.
        """)

    /// Sign-in is waiting on Cloudflare (or the system's sign-in window). The button is disabled
    /// so a second session can't be started on top of the first; Cancel stays enabled — a sign-in
    /// that never reports back (#1951) must always be escapable from the sheet itself.
    private var isSigningIn: Bool {
        if case .checking = tokenVerification { return true }
        return false
    }

    /// The credential is verified and the parked work is about to be dispatched; both buttons
    /// are disabled for the brief hand-off since there's nothing left to cancel.
    private var isHandingOff: Bool {
        if case .connected = tokenVerification { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connect to Cloudflare")
                    .font(.headline)
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(Self.accessExplanation)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Text("Don't have a Cloudflare account? Create one on Cloudflare's website. It's free. Then come back here and sign in.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            status
                .frame(minHeight: 16, alignment: .leading)

            if let onUseGitHub { GitHubInsteadView(action: onUseGitHub).disabled(isHandingOff) }

            HStack {
                Button("Create Account…") { openURL(Self.createAccountURL) }
                    .accessibilityHint("Opens Cloudflare's website")
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isHandingOff)
                Button("Sign in with Cloudflare") {
                    onSignIn()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isSigningIn || isHandingOff)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    @ViewBuilder
    private var status: some View {
        switch tokenVerification {
        case .idle:
            EmptyView()
        case .checking:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Signing in…").foregroundStyle(.secondary)
                }
                if let hint = signInHint {
                    Text(hint)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.footnote)
        case .connected(let accountName):
            Label(
                accountName.map { "Connected to \($0)" } ?? "Signed in",
                systemImage: "checkmark.circle.fill"
            )
            .font(.footnote)
            .labelStyle(.status(.success))
        case .failed(let message, let detail):
            VStack(alignment: .leading, spacing: 4) {
                StatusLabel(message, tone: .danger)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail { FailureDetailsView(detail: detail) }
            }
        }
    }
}

#Preview {
    CloudflareOAuthSignInView(
        reason: "Publishing needs a one-time sign-in to your Cloudflare account.",
        tokenVerification: .idle, signInHint: nil, onSignIn: {}, onCancel: {})
}
