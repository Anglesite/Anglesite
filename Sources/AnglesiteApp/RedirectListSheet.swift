import SwiftUI
import AnglesiteCore

/// Takes many redirects at the same time, as the lines that Squarespace has in URL mappings (#1615).
/// A line that can't be read stays in the field, so that the owner can correct it.
struct RedirectListSheet: View {
    /// Adds the lines. See ``PlistEditorModel/addRedirects(fromList:)``.
    let onAdd: (String) -> (added: Int, leftOut: [String], unreadLines: [String])

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var result: (added: Int, leftOut: [String], unreadLines: [String])?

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
                    if !result.leftOut.isEmpty {
                        Text("Not added, because your site uses the old address already, or the line leads back to it:")
                        ScrollView {
                            Text(verbatim: result.leftOut.joined(separator: "\n"))
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 90)
                    }
                    if !result.unreadLines.isEmpty {
                        Text("The lines in the field aren't a redirect. Correct them and add them again, or leave them out.")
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
