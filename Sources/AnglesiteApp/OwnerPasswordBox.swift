import AppKit
import SwiftUI
import AnglesiteCore

/// The Site Owner Password box in Site Settings ▸ Workers (#2707). Its title is the label of the
/// password field on the site's own approval page (`Resources/Template/worker/worker.ts`).
struct OwnerPasswordBox: View {
    let model: OwnerPasswordModel
    @State private var isShown = false
    @State private var isConfirmingNew = false

    var body: some View {
        SettingsBox(title: "Site Owner Password") {
            VStack(alignment: .leading, spacing: 8) {
                // After a failed read, the password may well be there, so the box doesn't offer a new one.
                if !model.couldNotRead {
                    HStack(spacing: 8) {
                        if let password = model.password {
                            if isShown {
                                Text(verbatim: password.value)
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                            } else {
                                Text(verbatim: "••••••••••••")
                                    .accessibilityLabel("Password hidden")
                            }
                            Button(isShown ? "Hide" : "Show") { isShown.toggle() }
                            Button("Copy") { copy(password.value) }
                                .accessibilityIdentifier(AXID.settingsOwnerPasswordCopy)
                        } else {
                            Text("No password on this Mac")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Make New Password…") { isConfirmingNew = true }
                            .accessibilityIdentifier(AXID.settingsOwnerPasswordNew)
                    }
                }
                if let failure = model.failure {
                    StatusLabel(failure.summary, tone: .danger)
                        .font(.caption)
                    if let detail = failure.detail { FailureDetailsView(detail: detail) }
                }
                if model.couldNotRead {
                    Button("Try Again") { model.load() }
                } else {
                    Group {
                        switch model.password?.isPublished {
                        case true?:
                            Text("Type this password when an app asks to sign in to your site.")
                        case false?:
                            Text("Publish your site to start using this password. After that, type it when an app asks to sign in to your site.")
                        case nil:
                            Text("If your site has no password yet, your next publish makes one. If you made it on another Mac, look for it there. If you don't know it, make a new one here.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .confirmationDialog("Make a new password?", isPresented: $isConfirmingNew) {
            Button("Make New Password") { model.makeNew() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It replaces your site's password when you publish. Apps that are already signed in stay signed in.")
        }
    }

    /// Marked as concealed, so that clipboard managers don't keep it (https://nspasteboard.org).
    private func copy(_ password: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(password, forType: .string)
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }
}
