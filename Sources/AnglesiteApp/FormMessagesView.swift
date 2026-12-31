import SwiftUI
import AnglesiteCore

/// Main-pane surface for what visitors sent with the site's form (Website ▸ Form Messages…). Each
/// message is shown in full; the owner answers it in their mail app, or deletes it.
struct FormMessagesView: View {
    let model: FormMessagesModel
    @Environment(\.openURL) private var openURL
    /// The message that the owner asked to delete and hasn't confirmed yet.
    @State private var deleteConfirmation: FormMessagesModel.Message?
    /// The raw error text the alert's Show Details button opened; non-nil shows the sheet.
    @State private var shownErrorDetail: FailureDetailsItem?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("^[\(model.messages.count) message](inflect: true)").font(.headline)
                Spacer()
                if model.isChecking { ProgressView().controlSize(.small) }
                Button("Check for New Messages") { Task { await model.check() } }
                    .disabled(model.isChecking)
            }
            .padding()

            if let problem = checkProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if model.messages.isEmpty {
                ContentUnavailableView(
                    "No Messages", systemImage: "envelope",
                    description: Text("When a visitor sends the form on your published site, the message comes here. It stays private and never goes into your site's files."))
            } else {
                List(model.messages) { message in row(message) }
            }
        }
        .navigationSubtitle("Form Messages")
        .task { await model.check() }
        .confirmationDialog(
            "Delete this message?",
            isPresented: Binding(
                get: { deleteConfirmation != nil }, set: { if !$0 { deleteConfirmation = nil } }),
            titleVisibility: .visible,
            presenting: deleteConfirmation
        ) { message in
            Button("Delete", role: .destructive) { Task { await model.delete(message) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("There is no other copy, so you can't get it back.")
        }
        .alert(
            "Couldn't Delete the Message",
            isPresented: Binding(get: { model.deleteFailure != nil }, set: { if !$0 { model.dismissDeleteFailure() } }),
            presenting: model.deleteFailure
        ) { detail in
            Button("Show Details") {
                // Present on the next main-actor turn, after the alert has started closing (#2324 review).
                Task { @MainActor in shownErrorDetail = FailureDetailsItem(detail: detail) }
            }
            Button("OK", role: .cancel) {}
        } message: { _ in
            Text("The message is still here. Try again.")
        }
        .sheet(item: $shownErrorDetail) { FailureDetailsSheet(detail: $0.detail) }
    }

    /// Why new messages can be missing from the list, if the last check couldn't ask for them.
    private var checkProblem: String? {
        switch model.lastCheck {
        case .signedOut:
            String(localized: "Sign in to Cloudflare in Settings to get new messages.")
        case .unreachable:
            String(localized: "Anglesite couldn't get new messages from Cloudflare. They are safe there. Try again later.")
        case .received(_, let failed) where failed > 0:
            String(localized: "Some messages couldn't be saved on this Mac. They are safe on Cloudflare. Try again later.")
        case .notConfigured, .received, nil:
            nil
        }
    }

    // What a visitor typed is shown `verbatim`: it is never a localization key or Markdown.
    private func row(_ message: FormMessagesModel.Message) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: message.subject).font(.headline)
                Spacer()
                if let date = FormMessagesModel.date(of: message) {
                    Text(date, format: .dateTime.year().month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: message.from).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            Text(verbatim: message.message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let reply = FormMessagesModel.replyURL(to: message) {
                    Button("Reply…") { openURL(reply) }
                        .accessibilityLabel(Text("Reply to \(message.from)"))
                }
                Button("Delete…", role: .destructive) { deleteConfirmation = message }
                    .accessibilityLabel(Text("Delete the message from \(message.from)"))
            }
        }
        .padding(.vertical, 6)
    }
}
