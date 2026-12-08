import SwiftUI

/// The "Show Details" disclosure that keeps a failure's technical reason (the raw git/npm/wrangler
/// line, exit code included) one click away from the owner-phrased summary above it (#1963,
/// D1). Collapsed by default so the primary surface never leads with tool vocabulary; the
/// text is selectable so it can be pasted into a support conversation.
struct FailureDetailsView: View {
    let detail: String
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Show Details", isExpanded: $expanded) {
            Text(detail)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
        }
        .font(.caption)
        .accessibilityIdentifier("failure-details")
    }
}

/// Identifies one opening of an alert's Show Details sheet (#2292).
struct ShownErrorDetail: Identifiable {
    let id = UUID()
    let text: String
}

/// The thrown error behind an alert, opened from the alert's Show Details button (#2292). An
/// alert can't hold `FailureDetailsView`'s disclosure, so a pane whose failures show in an alert
/// (Moderation, Reader) uses this sheet instead. Selectable, so the owner can paste it into a
/// support conversation.
struct ErrorDetailSheet: View {
    let detail: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Details").font(.headline)
            ScrollView {
                Text(detail)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 80, maxHeight: 240)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 420)
        .accessibilityIdentifier("failure-details")
    }
}
