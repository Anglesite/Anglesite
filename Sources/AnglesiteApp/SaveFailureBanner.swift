import SwiftUI

/// An inline "Couldn't save" banner with Try Again, shown under an editor's header while its
/// latest save failed (#2289). It repeats the toolbar's save status inside the editor, because
/// the owner can remove that toolbar item or it can go to the overflow menu.
///
/// Icon plus words, never color alone. The raw message stays under a Details disclosure.
struct SaveFailureBanner: View {
    let message: String
    let onTryAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text("Couldn't save. Your changes are still here.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Try Again", action: onTryAgain)
            }
            FailureDetailsView(detail: message)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.red.opacity(0.08))
        .accessibilityElement(children: .contain)
    }
}
