import SwiftUI

/// Sheet shown when a "Transfer an existing domain" site's configured host is already attached
/// as a Workers Custom Domain to a *different* Worker script (#1077) — informs, doesn't
/// remediate in-app (resolving a cross-Worker domain conflict needs the Cloudflare dashboard).
/// Doesn't block the deploy drawer: the publish already succeeded on its workers.dev address by the
/// time this check runs.
struct DomainConflictSheetView: View {
    let hostname: String
    let ownedBy: String
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Custom domain already in use")
                    .font(.headline)
                Text("“\(hostname)” is already connected to another site (\(ownedBy)). This site is live at its temporary address, and visitors reach it at \(hostname) only after you disconnect the address from the other site in your Cloudflare dashboard.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Close") { onDismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

#Preview {
    DomainConflictSheetView(hostname: "example.com", ownedBy: "other-site", onDismiss: {})
}
