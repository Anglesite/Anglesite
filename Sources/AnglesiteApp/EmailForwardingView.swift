import SwiftUI
import AnglesiteCore

/// The forwarding step of `EmailSetupSheetView`. Mailbox services stay behind a closed disclosure,
/// because Cloudflare's free service comes first
/// (docs/specs/2026-12-22-cloudflare-first-providers-decision.md).
struct EmailForwardingView: View {
    @Bindable var model: EmailForwardingModel
    var onChooseMailbox: () -> Void

    var body: some View {
        content.task { await model.restore() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .form:
            form
        case .working:
            VStack(spacing: 8) {
                ProgressView()
                Text("Setting up forwarding…").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .waitingForConfirmation(let request):
            confirmation(request)
        case .done(let request, let needsSPFFix):
            done(request, needsSPFFix: needsSPFFix)
        }
    }

    private var form: some View {
        Form {
            Section {
                HStack(spacing: 4) {
                    TextField("Name", text: $model.name, prompt: Text(verbatim: "hello"))
                        .labelsHidden()
                    Text(verbatim: "@")
                    TextField("Domain", text: $model.domain, prompt: Text(verbatim: "example.com"))
                        .labelsHidden()
                }
            } header: {
                Text("Your new address")
            }
            Section {
                TextField("Mailbox", text: $model.destination, prompt: Text(verbatim: "you@icloud.com"))
                    .labelsHidden()
            } header: {
                Text("Forward its mail to")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Forwarding is free with your Cloudflare account. Cloudflare emails this mailbox once, to confirm that it's yours.")
                    Text("When you reply, people see this mailbox's address, not your new one.")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            failureRow
            DisclosureGroup("I want a separate mailbox") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("A mailbox service, such as iCloud+ or Fastmail, keeps this mail apart and lets you reply from your new address. Most of them cost money each month.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Choose a Mailbox Service…") { onChooseMailbox() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
        }
        .padding(16)
    }

    private func confirmation(_ request: EmailForwardingSetup.Request) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Cloudflare sent an email to \(request.destination).", systemImage: "envelope.badge")
                .font(.headline)
            Text("Open the link in that email, then choose Check Again. Forwarding starts after that.")
                .font(.callout)
            Text("If you don't see the email, look in your spam folder.")
                .font(.caption).foregroundStyle(.secondary)
            failureRow
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private func done(_ request: EmailForwardingSetup.Request, needsSPFFix: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Mail to \(request.address) now goes to \(request.destination).", systemImage: "checkmark.circle.fill")
                .font(.headline)
            Text("It can take a few minutes to start. Send a message from another mailbox to test it.")
                .font(.callout)
            if needsSPFFix {
                Label(
                    "Anglesite couldn't update your SPF record, so some forwarded mail may go to spam.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.callout)
                failureRow
                Button("Try Again") { model.start() }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    @ViewBuilder
    private var failureRow: some View {
        if let failure = model.failure {
            VStack(alignment: .leading, spacing: 6) {
                Label(failure.summary, systemImage: "exclamationmark.triangle.fill").font(.callout)
                if let detail = failure.detail { FailureDetailsView(detail: detail) }
                CloudflareSignInPrompt(message: failure.summary) { model.start() }
            }
        }
    }
}
