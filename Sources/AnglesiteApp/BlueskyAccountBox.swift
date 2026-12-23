import SwiftUI
import AnglesiteCore

/// The Bluesky box in Site Settings ▸ Social: the site's account, and signing in to it (#1485).
struct BlueskyAccountBox: View {
    @Bindable var model: BlueskyAccountModel

    var body: some View {
        SettingsBox(title: "Bluesky") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Account")
                        .frame(minWidth: 160, alignment: .leading)
                    HStack(spacing: 8) {
                        Image(systemName: icon)
                            .foregroundStyle(iconColor)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        statusText
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer()
                    disconnectButton
                }
                if needsSignIn { signIn }
                if let failure = model.failure {
                    Label(failure.summary, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.status(.warning))
                        .font(.callout)
                    if let detail = failure.detail { FailureDetailsView(detail: detail) }
                }
            }
        }
    }

    private var needsSignIn: Bool {
        if case .connected = model.status { return false }
        return true
    }

    private var icon: String {
        switch model.status {
        case .notConnected: "circle.dashed"
        case .connected, .appPassword: "checkmark.circle.fill"
        case .signInEnded, .signInUnreadable: "exclamationmark.circle.fill"
        }
    }

    private var iconColor: Color {
        switch model.status {
        case .notConnected: .secondary
        case .connected, .appPassword: .green
        case .signInEnded, .signInUnreadable: .orange
        }
    }

    @ViewBuilder
    private var statusText: some View {
        switch model.status {
        case .notConnected: Text("Not Connected")
        case .connected(let name): Text("Connected to \(name)")
        case .signInEnded(let name): Text("Signed out of \(name)")
        case .signInUnreadable: Text("Anglesite can't read this sign-in")
        case .appPassword(let name): Text("Connected to \(name) with an app password")
        }
    }

    @ViewBuilder
    private var disconnectButton: some View {
        switch model.status {
        case .notConnected:
            EmptyView()
        case .connected, .signInEnded, .signInUnreadable:
            Button("Disconnect") { Task { await model.disconnect() } }
                .disabled(model.isSigningIn)
        case .appPassword:
            Button("Remove") { Task { await model.disconnect() } }
                .disabled(model.isSigningIn)
                .accessibilityLabel("Remove the Bluesky app password")
        }
    }

    @ViewBuilder
    private var signIn: some View {
        HStack(spacing: 8) {
            Text("Handle")
                .frame(minWidth: 160, alignment: .leading)
                .accessibilityHidden(true)
            TextField("Bluesky handle", text: $model.account, prompt: Text(verbatim: "you.bsky.social"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .frame(maxWidth: 240)
                .disabled(model.isSigningIn)
                .onSubmit { model.signIn() }
            if model.isSigningIn {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Waiting for Bluesky")
                Button("Cancel") { model.cancel() }
                    .disabled(model.isSaving)
            } else {
                Button("Sign In…") { model.signIn() }
                    .disabled(model.account.isEmpty)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            if let hint = model.hint { Text(hint) }
            switch model.status {
            case .signInEnded:
                Text("Bluesky ended this sign-in, so publishing skips it for now. Sign in again: your next publish sends the posts that were skipped.")
            case .signInUnreadable:
                Text("Publishing skips Bluesky for now. Sign in again to replace the sign-in stored on this Mac.")
            case .appPassword:
                Text("An app password gives access to nearly your whole Bluesky account. Sign in here instead to limit what Anglesite can do.")
            case .notConnected, .connected:
                EmptyView()
            }
            Text("Your account's own sign-in page opens. Anglesite can then create posts, manage your site's Standard.site records, and upload their images. It can't read your messages, or change your profile, your follows, or posts you already made. The sign-in stays on this Mac, and Bluesky asks you to sign in again about every two weeks.")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
