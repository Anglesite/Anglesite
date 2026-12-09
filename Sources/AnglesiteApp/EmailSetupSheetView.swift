import SwiftUI
import AnglesiteCore

/// Wizard UI for `EmailSetupModel` (#769) — Apple-first ecosystem question, provider
/// recommendation + domain/DMARC details, a review of the exact DNS records (with any SPF merge
/// called out), then apply. Structural template: header/content/footer split, same as
/// `DomainSheetView`.
struct EmailSetupSheetView: View {
    @Bindable var model: EmailSetupModel
    /// Dismisses the sheet — `SiteWindow` nils `SiteWindowModel.emailSetupModel` here, same as
    /// `copyEditModel`'s "Done" button.
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 460, idealHeight: 560)
        .onDisappear { model.cancel() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            statusIcon
            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitle).font(.headline)
                if let subtitle = headerSubtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch model.step {
        case .buildingPlan, .applying:
            ProgressView().controlSize(.small)
        case .result(let result):
            let clean = result.failures.isEmpty && result.removalFailures.isEmpty
            Image(systemName: clean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(clean ? .green : .yellow)
                .font(.title3)
        default:
            Image(systemName: "envelope").font(.title3)
        }
    }

    private var headerTitle: String {
        switch model.step {
        case .ecosystem: return "Set Up Business Email"
        case .appleTier: return "Personal or business?"
        case .details: return "Email provider details"
        case .buildingPlan: return "Checking your address's current email settings…"
        case .review(let plan, _): return "Review \(plan.provider.displayName) setup"
        case .applying: return "Adding the email settings to your address…"
        case .result(let result):
            return "Added \(result.addedCount) record\(result.addedCount == 1 ? "" : "s")"
        }
    }

    private var headerSubtitle: String? {
        switch model.step {
        case .review(_, let spfWasMerged) where spfWasMerged:
            return "Your existing SPF record will be updated to include this provider — not duplicated."
        case .result(let result) where !result.failures.isEmpty:
            return "\(result.failures.count) record\(result.failures.count == 1 ? "" : "s") couldn't be added."
        default:
            return nil
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .ecosystem:
            ecosystemStep
        case .appleTier:
            appleTierStep
        case .details:
            detailsStep
        case .buildingPlan:
            progressView("Reading your address's current email settings…")
        case .review(let plan, _):
            reviewStep(plan)
        case .applying:
            progressView("Adding the email settings to your address…")
        case .result(let result):
            resultStep(result)
        }
    }

    private func progressView(_ text: String) -> some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var ecosystemStep: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "envelope.badge").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Do you use Apple devices (iPhone, Mac) for this business?")
                .font(.headline).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button("Yes, mostly Apple") { model.choose(ecosystem: .apple) }
                    .buttonStyle(.borderedProminent)
                Button("No, mixed or other devices") { model.choose(ecosystem: .mixedOrOther) }
            }
            Spacer()
        }
        .padding(16)
    }

    private var appleTierStep: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("Is this email for you personally, or for a registered business?")
                .font(.headline).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button("Just Me") { model.choose(appleTier: .personal) }
                    .buttonStyle(.borderedProminent)
                Button("Registered Business") { model.choose(appleTier: .registeredBusiness) }
            }
            Spacer()
        }
        .padding(16)
    }

    private var detailsStep: some View {
        Form {
            if let recommendation = model.recommendation {
                Section {
                    Picker("Provider", selection: Binding(
                        get: { model.selectedProvider ?? recommendation.provider },
                        set: { model.selectProvider($0) }
                    )) {
                        ForEach(model.availableProviders, id: \.self) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    Text(recommendation.reason).font(.caption).foregroundStyle(.secondary)
                    if let provider = model.selectedProvider {
                        Text(provider.costSummary).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Recommended provider")
                }
            }
            Section {
                TextField("example.com", text: $model.domain)
                TextField("owner@example.com", text: $model.dmarcReportEmail)
            } header: {
                Text("Domain & DMARC reports")
            } footer: {
                Text("DMARC reports go to this address so you'll hear about delivery problems.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.couldNotReadDomain {
                Label(
                    "Anglesite couldn't read your domain's current settings. Check your internet connection and try again.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.callout)
            }
        }
        .padding(16)
    }

    private func reviewStep(_ plan: EmailSetupPlanner.DNSPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Settings to add to your address").font(.subheadline.weight(.semibold))
                    if plan.records.isEmpty {
                        Text("Your domain already has every record this provider needs.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(Array(plan.records.enumerated()), id: \.offset) { _, record in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(EmailSetupPlanner.explanation(forRecordType: record.type, name: record.name))
                                .font(.callout)
                            Text("\(record.type) \(record.name) → \(record.content)"
                                + (record.priority.map { " (priority \($0))" } ?? ""))
                                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        .padding(10)
                        .background(Color.secondary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                if !plan.replacedMailServers.isEmpty {
                    oldMailServiceSection(plan)
                }
                if plan.usesEmailRouting {
                    // Its mail servers are locked while it is on, so Anglesite can't remove them (#2423).
                    Label(
                        "Cloudflare Email Routing still receives some mail to \(model.domain). Turn it off in your Cloudflare account so all mail goes to \(plan.provider.displayName).",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.callout)
                }
                if !plan.providerValues.isEmpty {
                    providerValuesSection(plan)
                }
            }
            .padding(16)
        }
    }

    private func resultStep(_ result: EmailSetupExecutor.Result) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !result.failures.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(result.failures.enumerated()), id: \.offset) { _, failure in
                            Text("\(failure.record.type) \(failure.record.name): couldn't be added.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if result.removalFailures.contains(where: { $0.record.type.uppercased() != "MX" }) {
                    // The zone holds two SPF records until the old one is gone (#2422).
                    Text("Your old SPF record couldn't be removed, so mail from your domain may go to spam. Open Set Up Business Email again to finish.")
                        .font(.callout)
                }
                if result.removalFailures.contains(where: { $0.record.type.uppercased() == "MX" }) {
                    // Senders can still pick the old service's mail servers (#2423).
                    Text("Some mail can still go to your old email service. Open Set Up Business Email again to finish.")
                        .font(.callout)
                }
                if !model.unfinishedValues.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Not finished yet").font(.subheadline.weight(.semibold))
                        ForEach(model.unfinishedValues) { value in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.title(value)).font(.callout.weight(.medium))
                                // Two literals, not a ternary: a ternary makes a `String`, which isn't localized.
                                if value.isSignature {
                                    Text("Without it, more of your mail goes to spam folders.")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("Your provider can't start your email until it sees this code.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Text("When you have these values, open Set Up Business Email again. Anglesite adds only what is new.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !model.appliedSelectors.isEmpty {
                    signatureCheckRow
                }
                Text("Email to your address starts working when the change reaches the whole internet, usually within a few hours.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(16)
        }
    }

    // MARK: - Old mail service (#2423)

    /// Asks before mail stops going to the service that receives it now. Removing its mail
    /// servers is the owner's decision, so the question names the consequence, not the records.
    private func oldMailServiceSection(_ plan: EmailSetupPlanner.DNSPlan) -> some View {
        let oldServices = plan.replacedMailServices
            .map { $0 ?? String(localized: "another mail service") }
            .formatted(.list(type: .and))
        let newService = plan.provider.displayName
        return VStack(alignment: .leading, spacing: 8) {
            Text("Mail that goes somewhere else now").font(.subheadline.weight(.semibold))
            Toggle("Stop receiving mail at \(oldServices)", isOn: $model.removeOldMailServers)
            // Two literals, not a ternary: a ternary makes a `String`, which isn't localized.
            if model.removeOldMailServers {
                Text("Mail to your addresses at \(model.domain) will stop going to \(oldServices) and go only to \(newService).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Some mail to \(model.domain) can still go to \(oldServices), so you may not see it in \(newService).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Values from the provider (#2311)

    private func providerValuesSection(_ plan: EmailSetupPlanner.DNSPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("From your email provider").font(.subheadline.weight(.semibold))
            Text("\(plan.provider.displayName) makes these values for your account. Paste each one here and Anglesite adds the DNS record for you. You can leave a value empty and finish it later.")
                .font(.caption).foregroundStyle(.secondary)
            Link("Open \(plan.provider.displayName)", destination: plan.provider.setupURL)
                .font(.caption)
            ForEach(plan.providerValues) { value in
                providerValueField(value, provider: plan.provider)
            }
        }
    }

    private func providerValueField(_ value: EmailProviderValue, provider: EmailSetupPlanner.Provider) -> some View {
        let title = Self.title(value)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.medium))
            Text(Self.whereToFind(value, provider: provider)).font(.caption).foregroundStyle(.secondary)
            if case .signatureKey(selector: nil) = value.kind {
                TextField("Selector", text: $model.selectorInput)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("\(title) selector")
            }
            TextField(title, text: Binding(
                get: { model.providerInputs[value.id] ?? "" },
                set: { model.providerInputs[value.id] = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.callout.monospaced())
            if let problem = model.problem(for: value) {
                Label(message(for: problem), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The owner-facing name of a value. AnglesiteCore carries no copy (#2311 review).
    static func title(_ value: EmailProviderValue) -> String {
        switch value.kind {
        case .verification:
            return String(localized: "Domain verification code")
        case .signatureKey:
            return String(localized: "Signature key")
        case .signatureHost:
            let index = Int(value.id.split(separator: "-").last ?? "") ?? 1
            return String(localized: "Signature address \(index) of 3")
        }
    }

    /// Where in the provider's dashboard the value is, as a click path.
    static func whereToFind(_ value: EmailProviderValue, provider: EmailSetupPlanner.Provider) -> String {
        switch (provider, value.kind) {
        case (.icloudPlus, _):
            return String(localized: "On icloud.com, open Custom Email Domain, choose your domain, then View. Copy the TXT value.")
        case (.appleBusiness, _):
            return String(localized: "In Apple Business, open Settings, then Domains, then Add Domain. Choose Copy next to the code.")
        case (.googleWorkspace, _):
            return String(localized: "In the Google Admin console, open Apps, then Google Workspace, then Gmail, then Authenticate email. Choose Generate new record, then copy the TXT record value. A new key can take up to 72 hours to appear.")
        case (.protonMail, .verification):
            return String(localized: "In Proton, open Settings, then All settings, then Domain names. Choose Review next to your domain, then open the Verify tab.")
        case (.protonMail, _):
            let index = Int(value.id.split(separator: "-").last ?? "") ?? 1
            return String(localized: "In Proton, open Settings, then All settings, then Domain names. Choose Review next to your domain, then open the DKIM tab. Copy the value in row \(index).")
        case (.zohoMail, .verification):
            return String(localized: "In the Zoho Mail admin console, open Domains, choose your domain, then Verify Domain Ownership. Choose TXT and copy the value.")
        case (.zohoMail, _):
            return String(localized: "In the Zoho Mail admin console, open Domains, choose your domain, then Email Configuration, then DKIM. Copy the selector and the TXT record value.")
        case (.fastmail, _):
            // Fastmail's plan asks for nothing; kept for a complete switch.
            return String(localized: "Open your email provider's settings for your domain.")
        }
    }

    private func message(for problem: EmailProviderValue.Problem) -> String {
        switch problem {
        case .notASignatureKey:
            return String(localized: "This isn't a signature key. Copy the whole value that starts with v=DKIM1.")
        case .notAHostName:
            return String(localized: "This isn't an address. Copy the value that ends with the provider's name, for example …proton.ch.")
        case .wrongPrefix(let expected):
            return String(localized: "This code must start with \(expected)")
        case .notAToken:
            return String(localized: "This isn't a verification code. Copy the value without spaces.")
        case .notASelector:
            return String(localized: "Type the selector from your provider, for example zmail.")
        }
    }

    @ViewBuilder
    private var signatureCheckRow: some View {
        HStack(spacing: 8) {
            if model.isCheckingSignature {
                ProgressView().controlSize(.small)
                Text("Checking your email signature…").font(.callout)
            } else {
                switch model.signatureCheck {
                case .found:
                    Label("Your email is signed. Receiving servers can see your signature.", systemImage: "checkmark.seal.fill")
                        .font(.callout).foregroundStyle(.green)
                case .notYet:
                    Label("Your signature doesn't show yet. New records can take a few hours (Google: up to 72 hours).", systemImage: "clock")
                        .font(.callout)
                case .couldNotCheck:
                    Label("Anglesite couldn't check your signature. Check your internet connection.", systemImage: "wifi.exclamationmark")
                        .font(.callout)
                case nil:
                    EmptyView()
                }
                Spacer()
                if model.signatureCheck != .found {
                    Button("Check Again") { model.checkSignature() }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            switch model.step {
            case .appleTier, .details:
                Button("Back") { model.back() }
            default:
                EmptyView()
            }
            Spacer()
            switch model.step {
            case .details:
                Button("Continue") { model.buildPlan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || model.dmarcReportEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            case .review:
                Button("Add Email Settings") { model.apply() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canApply)
            case .result:
                Button("Done") { onDone() }.keyboardShortcut(.defaultAction)
            case .buildingPlan, .applying:
                EmptyView()
            default:
                Button("Cancel") { onDone() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
