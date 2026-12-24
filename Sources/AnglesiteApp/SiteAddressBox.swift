import AppKit
import SwiftUI

/// The address box in Site Settings ▸ Social: the site's own address, exactly as other services
/// must have it (#2667). Mastodon and others compare it as text with the address on the site, and
/// some keep what the owner typed, so copying it from here is the only repair on their side.
struct SiteAddressBox: View {
    /// `SiteAddress.homePage(in:)`; `nil` before the first publish.
    let address: String?

    var body: some View {
        SettingsBox(title: "Your Site's Address") {
            VStack(alignment: .leading, spacing: 8) {
                if let address {
                    HStack {
                        Text(verbatim: address)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy Address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(address, forType: .string)
                        }
                        .accessibilityIdentifier(AXID.settingsCopySiteAddress)
                    }
                    Text("Use exactly this address, with the slash at the end, when you add your site to a profile on another service. Some services compare it letter by letter to check that the site is yours.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Publish your site to get its address.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

#Preview {
    SiteAddressBox(address: "https://example.com/")
        .padding()
}
