import SwiftUI

/// An inline "Couldn't save" banner with Try Again, shown under an editor's header while its
/// latest save failed (#2289). It repeats the toolbar's save status inside the editor, because
/// the owner can remove that toolbar item or it can go to the overflow menu.
///
/// Icon plus words, never color alone. `summary` is the owner sentence; the technical `detail`
/// stays under a Details disclosure (#2292).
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
                Text(summary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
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
