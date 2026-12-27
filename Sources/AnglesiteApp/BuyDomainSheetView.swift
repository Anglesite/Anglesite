import SwiftUI
import AnglesiteCore

/// The "Buy a Domain" sheet (#1195): search, price, confirm, purchase. Reached from
/// `ConnectDomainSheetView`'s "Buy a Domain" button.
struct BuyDomainSheetView: View {
    @Bindable var model: BuyDomainModel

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
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        // Stacked on top of this already-open sheet (not a sibling `.sheet` on `SiteWindow`,
        // which can't reliably present two sheets from the same presentation context at once).
        .sheet(isPresented: $model.signInPresented) {
            CloudflareOAuthSignInView(
                reason: String(localized: "Buying a domain needs a one-time sign-in to your Cloudflare account."),
                tokenVerification: model.tokenVerification,
                signInHint: model.signInHint,
                onSignIn: { model.beginSignIn() },
                onCancel: { model.cancelSignIn() })
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.title)
                .foregroundStyle(.blue)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Buy a Domain").font(.title3).fontWeight(.semibold)
                Text("Search, price, and register a domain through Cloudflare.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .searching:
            VStack(alignment: .leading, spacing: 12) {
                searchField(buttonTitle: "Search")
                escapeHatch
            }

        case .loadingResults:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Searching…").foregroundStyle(.secondary)
            }

        case .results(_, let candidates):
            VStack(alignment: .leading, spacing: 12) {
                if candidates.isEmpty {
                    Text("No results. Try a different search.").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(candidates) { candidateRow($0) }
                        }
                    }
                    .frame(maxHeight: 280)
                }
                searchField(buttonTitle: "Search Again")
                escapeHatch
            }

        case .confirming(let candidate):
            VStack(alignment: .leading, spacing: 12) {
                Text("Buy \(candidate.name) for \(candidate.priceDisplay ?? "an unknown price")?")
                    .font(.headline)
                Text("This charges the payment method on file for your connected Cloudflare account.")
                    .font(.caption).foregroundStyle(.secondary)
                renewalChoice(candidate)
                HStack {
                    Button("Cancel") { model.cancelConfirm() }
                    Spacer()
                    Button("Buy \(candidate.name)") { model.confirmPurchase() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }

        case .purchasing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Purchasing…").foregroundStyle(.secondary)
            }

        case .purchased(let hostname, let renews):
            VStack(alignment: .leading, spacing: 8) {
                if let failure = model.connectFailure {
                    FailureNote(failure: failure, font: .body)
                } else {
                    Label("We'll connect \(hostname) on your next Publish.", systemImage: "checkmark.circle.fill")
                        .labelStyle(.status(.success))
                }
                Group {
                    if renews {
                        Text("It renews automatically each year. To change that, open Website ▸ Connect a Domain…")
                    } else {
                        Text("It doesn't renew automatically. To change that, open Website ▸ Connect a Domain…")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }

        case .needsAccountSetup(let hostname):
            VStack(alignment: .leading, spacing: 8) {
                Text("Finish setting up billing for \(hostname) in the Cloudflare dashboard, then come back and try again.")
                // The dashboard, not the `cloudflareDomainsURL` marketing page the generic
                // `escapeHatch` link points at — this is the one case where the copy explicitly
                // promises "the Cloudflare dashboard".
                Link("Open the Cloudflare dashboard", destination: BuyDomainModel.cloudflareDashboardURL)
                    .font(.caption)
            }

        case .stillProcessing(let hostname):
            VStack(alignment: .leading, spacing: 8) {
                Text("Still processing \(hostname). Once it finishes, come back and use \"I already own a domain\" with \(hostname) to connect it.")
                escapeHatch
            }

        case .failed(let failure):
            VStack(alignment: .leading, spacing: 8) {
                FailureNote(failure: failure, font: .body)
                escapeHatch
            }
        }
    }

    /// Automatic renewal, on by default, with the yearly price beside it (#2778). Turning it on lets
    /// Cloudflare charge the account each year, so the price and the date are part of the choice.
    private func renewalChoice(_ candidate: BuyDomainModel.DomainCandidate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Renew automatically every year", isOn: $model.renewsAutomatically)
            Group {
                // `canBuy(_:)` lets no candidate without a renewal price get here.
                let price = candidate.renewalPriceDisplay ?? "—"
                if model.renewsAutomatically {
                    Text("Cloudflare charges \(price) a year to the same payment method, up to 30 days before the domain expires. The price can change. You can turn this off at any time.")
                } else {
                    Text("Your site's address stops working when the domain expires, unless you renew it on Cloudflare first. Renewal costs \(price) a year now.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func searchField(buttonTitle: String) -> some View {
        HStack {
            TextField("example", text: $model.queryInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.submitSearch() }
            Button(buttonTitle) { model.submitSearch() }
                .disabled(model.queryInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var escapeHatch: some View {
        Link("Buy directly on the Cloudflare dashboard instead", destination: BuyDomainModel.cloudflareDomainsURL)
            .font(.caption)
    }

    @ViewBuilder
    private func candidateRow(_ candidate: BuyDomainModel.DomainCandidate) -> some View {
        Button {
            model.selectCandidate(candidate)
        } label: {
            HStack {
                Text(candidate.name)
                Spacer()
                if candidate.registrable {
                    Text(candidate.priceDisplay ?? "price unavailable")
                        .foregroundStyle(.secondary)
                } else {
                    Text(candidate.reason ?? "unavailable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!BuyDomainModel.canBuy(candidate))
    }

    private var footer: some View {
        HStack {
            // Always reachable, even during `.purchasing`: a `POST /registrar/registrations` may
            // already be in flight at Cloudflare by this point, so `dismissSheet()` deliberately
            // does not cancel it — see `BuyDomainModel.dismissSheet()`. The purchase keeps running
            // in the background regardless; this button just lets the user stop watching it. The
            // `.purchasing` content area above already shows a spinner + "Purchasing…" caption, so
            // no separate status text is duplicated here.
            Button("Close") { model.dismissSheet() }
            Spacer()
        }
        .padding(16)
    }
}

#Preview {
    BuyDomainSheetView(model: BuyDomainModel())
}
