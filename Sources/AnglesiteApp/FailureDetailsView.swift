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

/// One opening of ``FailureDetailsSheet``: `.sheet(item:)` needs an `Identifiable` value, and a
/// fresh `id` per opening makes the same text open again after the sheet was closed (#2292).
struct FailureDetailsItem: Identifiable {
    let id = UUID()
    let detail: String
}

/// The Show Details text for a failure shown in an alert (#2292). An alert can't hold
/// ``FailureDetailsView``'s disclosure, so the alert offers a Show Details button that opens
/// this sheet instead — same text styling, selectable so it can be pasted into a support
/// conversation. Its own accessibility identifier keeps UI tests able to tell it from the inline
/// disclosure.
struct FailureDetailsSheet: View {
    let detail: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Details")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                Text(detail)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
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
        .accessibilityIdentifier("failure-details-sheet")
    }
}

/// A failure shown inline (#2292): a yellow warning label with the owner summary, then the raw
/// reason under a closed Show Details disclosure when there is one. `font` sets the summary's
/// size: `.caption` under a list or a settings row, `.callout` in an inspector or a form.
struct FailureNote: View {
    let failure: OwnerFacingCopy.Failure
    var font: Font = .caption

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label {
                Text(failure.summary)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            }
            .font(font)
            if let detail = failure.detail {
                FailureDetailsView(detail: detail)
            }
        }
    }
}
