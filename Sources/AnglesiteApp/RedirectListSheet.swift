import SwiftUI
import AnglesiteCore

/// Takes many redirects at the same time, as the lines that Squarespace has in URL mappings (#1615).
/// What can't come in stays in the field, so that the owner can correct it.
struct RedirectListSheet: View {
    /// Adds the lines. See ``PlistEditorModel/addRedirects(fromList:)``.
    let onAdd: (String) -> (added: Int, leftOut: Int, unreadLines: [String])

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var result: (added: Int, leftOut: Int, unreadLines: [String])?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a List of Redirects").font(.headline)
            Text("Paste the list from your old website, one redirect on each line. In Squarespace, it's in the Developer Tools panel, under URL Mappings.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 160)
                .border(.separator)
                .accessibilityLabel("Redirects")
            Text("Example: /old-page -> /new-page 301")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let result {
                VStack(alignment: .leading, spacing: 4) {
                    Text("^[\(result.added) redirect](inflect: true) added.")
                    if result.leftOut > 0 {
                        Text("Not added, because your site has a page or a redirect at that address: \(result.leftOut)")
                    }
                    if !result.unreadLines.isEmpty {
                        Text("The lines above aren't a redirect. Correct them and add them again, or leave them out.")
                    }
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    let added = onAdd(text)
                    text = added.unreadLines.joined(separator: "\n")
                    result = added
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(width: 520)
    }
}
