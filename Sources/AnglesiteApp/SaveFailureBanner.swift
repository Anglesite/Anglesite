import SwiftUI

/// An inline "Couldn't save" banner with Try Again, shown under an editor's header while its
/// latest save failed (#2289). It repeats the toolbar's save status inside the editor, because
/// the owner can remove that toolbar item or it can go to the overflow menu.
///
/// Icon plus words, never color alone. The headline says what happened ("Couldn't Save
/// Changes", #2317), `summary` is the owner sentence (what is safe), and the technical `detail`
/// stays under a Details disclosure (#2292). The editor stays open under the banner, so Try
/// Again is the one next step.
struct SaveFailureBanner: View {
    let summary: String
    let detail: String?
    let onTryAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't Save Changes")
                        .font(.callout.bold())
                    Text(summary)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // One VoiceOver item: "Couldn't Save Changes. <summary>", then Try Again.
                .accessibilityElement(children: .combine)
                Spacer()
                Button("Try Again", action: onTryAgain)
            }
            if let detail { FailureDetailsView(detail: detail) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.red.opacity(0.08))
        .accessibilityElement(children: .contain)
    }
}
