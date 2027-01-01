import SwiftUI
import Foundation

/// The "Connect a Domain" sheet (#1180) — buy/transfer/later, reachable from the first-publish
/// nudge in `DeployDrawerView` and permanently from `Website ▸ Connect a Domain…`.
struct ConnectDomainSheetView: View {
    @Bindable var model: ConnectDomainModel
    @State private var isConfirmingRenewal = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            footer
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "globe")
                .font(.title)
                .foregroundStyle(.blue)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect a Domain").font(.title3).fontWeight(.semibold)
                Text("Give your site an address of your own.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .choosing:
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    model.chooseBuy()
                } label: {
                    Label("Buy a Domain", systemImage: "cart")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Buy a domain")

                Button {
                    model.beginTransfer()
                } label: {
                    Label("I already own a domain", systemImage: "checkmark.seal")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("I already own a domain")
            }

        case .enteringHostname:
            VStack(alignment: .leading, spacing: 8) {
                TextField("Domain", text: $model.hostnameInput, prompt: Text("example.com"))
                    .labelsHidden()
                    .accessibilityLabel("Domain")
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.submitTransfer() }
                if let failure = model.saveFailure { FailureNote(failure: failure) }
                Text("Keep it with the company you bought it from. You'll change one setting there so the address points to Cloudflare. Anglesite connects it to your site the next time you publish.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Connect") { model.submitTransfer() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.hostnameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

        case .connected(let hostname):
            VStack(alignment: .leading, spacing: 8) {
                Label("We'll connect \(hostname) on your next Publish.", systemImage: "checkmark.circle.fill")
                    .labelStyle(.status(.success))
                registrarInfoView
                if let renewal = model.renewal {
                    renewalView(renewal)
                } else if model.isRenewalUnknown {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Anglesite couldn't check whether \(hostname) renews automatically.")
                            .foregroundStyle(.secondary)
                        Link("Check it on Cloudflare", destination: BuyDomainModel.cloudflareManageDomainsURL)
                    }
                    .font(.caption)
                } else if model.canMoveToCloudflare {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("You can leave the domain with the company you bought it from. If you'd rather pay Cloudflare each year, move it there after your site opens at this address. Cloudflare charges for the move, which usually adds one year, and gives no refunds.")
                            .foregroundStyle(.secondary)
                        Link("Open Cloudflare's transfer page", destination: ConnectDomainModel.cloudflareTransferDomainsURL)
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Button("Use a Different Domain") { model.beginChangeDomain() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var registrarInfoView: some View {
        switch model.registrarInfo {
        case .idle, .unavailable:
            EmptyView()
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking up registrar info…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        case .available(let info):
            VStack(alignment: .leading, spacing: 2) {
                if let registrar = info.registrar {
                    Text("Registrar: \(registrar)")
                }
                if let expiresAt = info.expiresAt {
                    Text("Expires \(Self.formattedExpiration(expiresAt))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Automatic renewal of a domain that the owner's Cloudflare account has registered (#2778).
    private func renewalView(_ renewal: ConnectDomainModel.Renewal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if renewal.isOn {
                Text("Renews automatically each year. Cloudflare charges your account up to 30 days before the domain expires.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label {
                    if let expiresAt = renewal.expiresAt {
                        Text("\(renewal.domain) doesn't renew automatically. Your site's address stops working when it expires on \(Self.formattedExpiration(expiresAt)), unless you renew it.")
                    } else {
                        Text("\(renewal.domain) doesn't renew automatically. Your site's address stops working when it expires, unless you renew it.")
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .labelStyle(.status(.warning))
            }

            if renewal.isChanging {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Asking Cloudflare…")
                }
                .font(.caption).foregroundStyle(.secondary)
            } else if renewal.isOn {
                Button("Turn Off Automatic Renewal") { model.setAutomaticRenewal(false) }
                    .buttonStyle(.link)
                    .font(.caption)
            } else {
                HStack(spacing: 12) {
                    Button("Turn On Automatic Renewal…") { isConfirmingRenewal = true }
                    // Cloudflare gives a price only for a domain that is still for sale, so the app
                    // can't show the price of this one.
                    Link("See the price on Cloudflare", destination: BuyDomainModel.cloudflareManageDomainsURL)
                        .font(.caption)
                }
            }

            switch renewal.note {
            case .stillProcessing:
                Text("Cloudflare is still making this change. Open this sheet again in a few minutes to see the result.")
                    .font(.caption).foregroundStyle(.secondary)
            case .failed(let failure):
                FailureNote(failure: failure)
                // Turning renewal on costs money, so a sign-in only reads the state again.
                CloudflareSignInPrompt(message: failure.summary) { model.reloadRenewal() }
            case nil:
                EmptyView()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog(
            "Renew \(renewal.domain) automatically every year?", isPresented: $isConfirmingRenewal
        ) {
            Button("Turn On Automatic Renewal") { model.setAutomaticRenewal(true) }
        } message: {
            Text("Cloudflare charges the payment method of your Cloudflare account each year, up to 30 days before the domain expires. The price can change. You can turn this off at any time.")
        }
    }

    /// Formats a raw RDAP ISO 8601 `eventDate` for display; falls back to the raw string if it
    /// doesn't parse (an RDAP server returning something non-standard shouldn't blank the field).
    /// Tries a second, fractional-seconds formatter before giving up — some RDAP servers include
    /// fractional seconds (e.g. `2027-08-13T04:00:00.000Z`), which the default formatter rejects.
    private static func formattedExpiration(_ raw: String) -> String {
        if let date = ISO8601DateFormatter().date(from: raw) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return raw
    }

    @ViewBuilder
    private var footer: some View {
        HStack {
            if case .connected = model.phase {
                Spacer()
                Button("Done") { model.dismissSheet() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Not Now") { model.notNow() }
                Spacer()
            }
        }
        .padding(16)
    }
}
