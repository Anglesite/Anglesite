import AppKit
import SwiftUI
import AnglesiteCore

/// Publish-blocked sheet: sign in to GitHub so the parked publish can continue (#2310). Replaces
/// `GitHubTokenPromptView` once the Anglesite GitHub App is registered
/// (`GitHubAppRegistration.anglesite`).
///
/// The owner never copies a token or a code: Anglesite puts the code on the clipboard and opens
/// GitHub's page for it, and the owner pastes it there and approves. The code also shows here in
/// large type, so it can be compared with GitHub's page or typed on another device.
struct GitHubSignInView: View {
    let model: GitHubSignInModel
    var explanation = GitHubSignInView.accessExplanation
    let onCancel: () -> Void

    /// Why Anglesite asks and what it does with access. Shown before GitHub's page opens, like
    /// `CloudflareOAuthSignInView.accessExplanation` (#2303).
    static let accessExplanation = String(localized: """
        Anglesite uses this access to keep your website's files on GitHub: it creates a private \
        repository for the site, saves each change there, publishes it with GitHub Pages when \
        you choose that, and shows GitHub's security reports for it. GitHub asks for access to \
        all your repositories so Anglesite can create new ones for your sites; Anglesite only \
        changes the repositories it creates. The sign-in stays on this Mac. To remove it, use \
        Sign Out in Settings ▸ Hosting.
        """)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect to GitHub")
                .font(.headline)

            content
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isHandingOff)
                primaryButton
            }
        }
        .padding(20)
        .frame(width: 460)
        // Back from GitHub's install page: check again without making the owner ask.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkAccessAgain()
        }
    }

    private var isHandingOff: Bool {
        if case .connected = model.state { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            Text(explanation)
        case .requestingCode:
            progress("Opening GitHub…")
        case .waitingForApproval(let userCode, _):
            VStack(alignment: .leading, spacing: 10) {
                Text("GitHub opened in your browser, and this code is on the clipboard. Paste it on GitHub's page, then choose Authorize.")
                // VoiceOver reads the code one character at a time, not as a word.
                let spelled = userCode.map(String.init).joined(separator: " ")
                Text(userCode)
                    .font(.system(.title, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .accessibilityLabel(Text("Code: \(spelled)"))
                progress("Waiting for GitHub…")
            }
        case .needsInstall(let account), .checkingAccess(let account):
            VStack(alignment: .leading, spacing: 10) {
                Text("Signed in as \(account.login). One more step: let Anglesite reach the repositories in your GitHub account. On GitHub's page, choose your account and All repositories, then choose Install.")
                if case .checkingAccess = model.state {
                    progress("Checking GitHub…")
                }
            }
        case .connected(let account):
            Label("Connected to \(account.login)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message, let detail):
            VStack(alignment: .leading, spacing: 10) {
                Text(explanation)
                Text(message)
                    .foregroundStyle(.red)
                if let detail { FailureDetailsView(detail: detail) }
            }
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch model.state {
        case .needsInstall, .checkingAccess:
            Button("Check Again") { model.checkAccessAgain() }
                .disabled(model.isBusy)
            Button("Open GitHub") { model.openInstallPage() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        case .waitingForApproval:
            Button("Open GitHub Again") { model.openCodePageAgain() }
        default:
            Button("Sign In with GitHub") { model.start() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy)
        }
    }

    private func progress(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
        .font(.footnote)
    }
}

#Preview {
    GitHubSignInView(
        model: GitHubSignInModel(
            registration: GitHubAppRegistration(clientID: "preview", slug: "anglesite"),
            copyToClipboard: { _ in }, openURL: { _ in }),
        onCancel: {})
}
