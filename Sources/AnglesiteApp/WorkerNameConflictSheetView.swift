import SwiftUI
import AnglesiteCore

/// Fallback sheet for a Worker-name collision at first deploy (#740). Normally `DeployModel`
/// picks a free `<name>-N` for the owner and publishes again without asking (#2291). This sheet
/// appears only when that can't finish: writing the new name failed,
/// `DeployModel.maxAutomaticRenames` names in a row were already taken, or the Worker with the name
/// couldn't be read. It never lets `cf deploy` take over the existing Worker, which only
/// `WorkerTakeoverSheetView` does. The copy talks about the site's name and
/// address, never "Worker". Prefilled with a `<name>-2` suggestion, then retries the deploy.
struct WorkerNameConflictSheetView: View {
    let model: DeployModel
    let takenName: String
    let onCancel: () -> Void

    @State private var newName: String = ""
    @FocusState private var fieldFocused: Bool

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty && trimmedName != takenName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose a different name for your site")
                    .font(.headline)
                Text("A site on your Cloudflare account already uses “\(takenName)”, and Anglesite couldn't choose a free name by itself. Until you connect your own address, visitors see this name in your site's address.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("New name")
                    .font(.subheadline)
                TextField("New name", text: $newName)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("New name")
                    .focused($fieldFocused)
                    .onSubmit { submit() }
            }

            if let error = model.workerNameConflictError {
                StatusLabel(error.summary, tone: .danger)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = error.detail { FailureDetailsView(detail: detail) }
            }

            HStack {
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename & Publish") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            newName = "\(takenName)-2"
            fieldFocused = true
        }
    }

    private func submit() {
        guard canSubmit else { return }
        Task { await model.renameWorkerAndRetry(trimmedName) }
    }
}

#Preview {
    WorkerNameConflictSheetView(model: DeployModel(), takenName: "my-site", onCancel: {})
}
