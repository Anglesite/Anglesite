import AppKit
import SwiftUI
import UniformTypeIdentifiers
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
    /// Why the last export couldn't be saved.
    @State private var exportFailure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("^[\(model.shownMessages.count) message](inflect: true)").font(.headline)
                if model.senders.count > 1 {
                    Picker("Show", selection: Bindable(model).filter) {
                        Text("All Forms").tag(String?.none)
                        Divider()
                        ForEach(model.senders) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                    }
                    .fixedSize()
                }
                Spacer()
                if model.isChecking { ProgressView().controlSize(.small) }
                Button("Check for New Messages") { Task { await model.check() } }
                    .disabled(model.isChecking)
                exportButton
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
                List(model.shownMessages) { message in row(message) }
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
        .alert(
            "Couldn't Save the File",
            isPresented: Binding(get: { exportFailure != nil }, set: { if !$0 { exportFailure = nil } }),
            presenting: exportFailure
        ) { detail in
            Button("Show Details") {
                Task { @MainActor in shownErrorDetail = FailureDetailsItem(detail: detail) }
            }
            Button("OK", role: .cancel) {}
        } message: { _ in
            Text("The messages are still here. Choose another place and try again.")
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

    // MARK: - Export

    /// One file for each form, because each has its own columns.
    @ViewBuilder
    private var exportButton: some View {
        let senders = model.senders.filter { model.filter == nil || $0.id == model.filter }
        if senders.count > 1 {
            Menu("Export") {
                ForEach(senders) { sender in
                    Button { export(sender) } label: { Text(verbatim: "\(sender.name)…") }
                }
            }
            .fixedSize()
        } else {
            Button("Export…") { if let sender = senders.first { export(sender) } }
                .disabled(senders.isEmpty)
        }
    }

    private func export(_ sender: FormMessagesModel.Sender) {
        let text = model.export(
            form: sender.id, received: String(localized: "Received"), yes: String(localized: "Yes"), no: String(localized: "No"))
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Messages")
        panel.message = String(localized: "The file has personal details of your visitors. Anglesite doesn't delete it later.")
        panel.nameFieldStringValue = sender.name.replacingOccurrences(of: "/", with: "-") + ".csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            exportFailure = String(describing: error)
        }
    }

    // MARK: - One message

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
            if let answers = message.answers {
                ForEach(answers, id: \.field) { answer in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: answer.label).font(.callout).foregroundStyle(.secondary)
                        value(of: answer)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text(verbatim: message.from).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Text(verbatim: message.message)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let reply = FormMessagesModel.replyURL(to: message) {
                    Button("Reply…") { openURL(reply) }
                        .accessibilityLabel(Text("Reply to \(message.from)"))
                }
                Button("Delete…", role: .destructive) { deleteConfirmation = message }
                    .accessibilityLabel(Text("Delete the message from \(message.from.isEmpty ? message.subject : message.from)"))
            }
        }
        .padding(.vertical, 6)
    }

    private func value(of answer: FormAnswer) -> Text {
        switch answer.value {
        case .text(let text): Text(verbatim: text)
        case .choices(let choices): Text(verbatim: choices.formatted(.list(type: .and)))
        case .checked(true): Text("Yes")
        case .checked(false): Text("No")
        }
    }
}
