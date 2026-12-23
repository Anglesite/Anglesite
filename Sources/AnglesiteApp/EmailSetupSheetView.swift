import SwiftUI
import AnglesiteCore

/// Wizard UI for `EmailSetupModel` (#769) — free forwarding first (`EmailForwardingView`), then,
/// for an owner who wants a separate mailbox, the Apple-first ecosystem question, provider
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
        case .forwarding where model.forwarding.isRunning:
            ProgressView().controlSize(.small)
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
        case .forwarding, .ecosystem: return "Set Up Business Email"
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
        case .forwarding:
            EmailForwardingView(model: model.forwarding) { model.chooseMailbox() }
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
                // Apple Business email is offered only to businesses based in the US (#2381).
                Button("Business in the US") { model.choose(appleTier: .registeredBusiness) }
                Button("Business Outside the US") { model.choose(appleTier: .registeredBusinessOutsideUS) }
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
                // Asked from the pastes too: Apple Business mail servers are pasted (#2423).
                let withPastes = model.reviewPlanWithPastes ?? plan
                if !withPastes.replacedMailServers.isEmpty {
                    oldMailServiceSection(withPastes)
                }
                if withPastes.usesEmailRouting {
                    // Its mail servers are locked while it is on, so Anglesite can't remove them (#2423).
                    Label(
                        "Cloudflare Email Routing still receives some mail to \(model.domain). Turn it off in your Cloudflare account so all mail goes to \(withPastes.provider.displayName).",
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
                                // Literals per case, not a ternary: a ternary makes a `String`, which isn't localized.
                                switch value.kind {
                                case .signatureKey, .signatureHost, .senderPolicy:
                                    Text("Without it, more of your mail goes to spam folders.")
                                        .font(.caption).foregroundStyle(.secondary)
                                case .mailServer:
                                    Text("Without it, mail sent to your address doesn't arrive.")
                                        .font(.caption).foregroundStyle(.secondary)
                                case .verification:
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
                zohoFinishRow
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
            if value.isSignature && model.canGetKeyFromZoho {
                zohoKeyRow
            }
            if value.needsName {
                TextField("Name", text: $model.selectorInput)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("\(title) name")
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

    /// Gets the Zoho key through Zoho's API instead of a paste (#2380).
    @ViewBuilder
    private var zohoKeyRow: some View {
        switch model.zohoKeyStep {
        case .idle, .failed:
            VStack(alignment: .leading, spacing: 4) {
                Button("Get It from Zoho") { model.getKeyFromZoho() }
                if case .failed(let failure) = model.zohoKeyStep {
                    Label(Self.zohoMessage(for: failure), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        case .connecting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Connecting to Zoho…").font(.caption)
            }
        case .approve(let authorization):
            zohoApproveView(authorization)
        case .fetching:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Getting your signature key from Zoho…").font(.caption)
            }
        case .filled:
            Label("Anglesite got your signature key from Zoho.", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        }
    }

    private func zohoApproveView(_ authorization: ZohoDeviceAuthorization) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("At Zoho, sign in and enter this code to let Anglesite get your key:").font(.caption)
            Text(authorization.userCode)
                .font(.title3.monospaced().weight(.semibold))
                .textSelection(.enabled)
                .accessibilityLabel("Zoho code \(authorization.userCode)")
            HStack(spacing: 8) {
                Link("Open Zoho", destination: authorization.verificationURL)
                ProgressView().controlSize(.small)
                Text("Waiting for you to approve…").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancelZoho() }
            }
        }
    }

    /// After apply, for a key from Zoho: whether Zoho signs with it, and what to do if not.
    @ViewBuilder
    private var zohoFinishRow: some View {
        switch model.zohoFinish {
        case .success(true)?:
            Label("Zoho now signs your mail with this key.", systemImage: "checkmark.seal.fill")
                .font(.callout).foregroundStyle(.green)
        case .success(false)?:
            Label("Zoho can't see your signature record yet. Choose Check Again later.", systemImage: "clock")
                .font(.callout)
        case .failure(let failure)?:
            VStack(alignment: .leading, spacing: 6) {
                Label(Self.zohoFinishMessage(for: failure), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                switch model.zohoKeyStep {
                case .approve(let authorization):
                    zohoApproveView(authorization)
                case .connecting:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Connecting to Zoho…").font(.caption)
                    }
                default:
                    if case .failed(let signInFailure) = model.zohoKeyStep {
                        Text(Self.zohoMessage(for: signInFailure)).font(.caption).foregroundStyle(.secondary)
                    }
                    if failure == .signInNeeded {
                        Button("Sign In to Zoho") { model.signInToZohoAndFinish() }
                    }
                }
            }
        case nil:
            EmptyView()
        }
    }

    /// Why Zoho doesn't sign with the key yet, after apply.
    static func zohoFinishMessage(for failure: ZohoDKIMProvisioner.Failure) -> String {
        switch failure {
        case .signInNeeded:
            return String(localized: "Zoho asks you to sign in again before it signs your mail with this key.")
        case .notAllowed:
            return String(localized: "Zoho didn't let this account turn on signing. Sign in as a Zoho Mail admin, then choose Check Again.")
        case .network:
            return String(localized: "Anglesite couldn't connect to Zoho to turn on signing. Choose Check Again later.")
        case .domainNotFound:
            return String(localized: "Zoho doesn't have this domain. Check it in the Zoho Mail admin console.")
        case .denied, .codeExpired, .unsupportedRegion, .unexpected:
            return String(localized: "Zoho didn't turn on signing. In the Zoho Mail admin console, open DKIM and verify the key.")
        }
    }

    static func zohoMessage(for failure: ZohoDKIMProvisioner.Failure) -> String {
        switch failure {
        case .signInNeeded:
            return String(localized: "Zoho asks you to sign in again. Choose Get It from Zoho.")
        case .notAllowed:
            return String(localized: "Zoho didn't let this account manage the domain. Sign in at Zoho as a Zoho Mail admin, or paste the key.")
        case .denied:
            return String(localized: "You didn't let Anglesite in at Zoho. Try again, or paste the key.")
        case .codeExpired:
            return String(localized: "The code expired before you entered it. Try again.")
        case .unsupportedRegion:
            return String(localized: "Anglesite can't connect to your Zoho region yet. Paste the key instead.")
        case .domainNotFound:
            return String(localized: "Zoho doesn't have this domain. Add it in the Zoho Mail admin console first.")
        case .network:
            return String(localized: "Anglesite couldn't connect to Zoho. Check your internet connection.")
        case .unexpected:
            return String(localized: "Zoho gave an answer Anglesite didn't expect. Paste the key instead.")
        }
    }

    /// The owner-facing name of a value. AnglesiteCore carries no copy (#2311 review).
    static func title(_ value: EmailProviderValue) -> String {
        switch value.kind {
        case .verification:
            return String(localized: "Domain verification code")
        case .signatureKey:
            return String(localized: "Signature key")
        case .signatureHost:
            // Proton has three (`signature-1`…`signature-3`); Apple Business has one.
            guard let index = Int(value.id.split(separator: "-").last ?? "") else {
                return String(localized: "Signature address")
            }
            return String(localized: "Signature address \(index) of 3")
        case .mailServer:
            let index = Int(value.id.split(separator: "-").last ?? "") ?? 1
            return String(localized: "Mail server \(index) of 2")
        case .senderPolicy:
            return String(localized: "Sender policy")
        }
    }

    /// Where in the provider's dashboard the value is, as a click path.
    static func whereToFind(_ value: EmailProviderValue, provider: EmailSetupPlanner.Provider) -> String {
        switch (provider, value.kind) {
        case (.icloudPlus, _):
            return String(localized: "On icloud.com, open Custom Email Domain, choose your domain, then View. Copy the TXT value.")
        case (.appleBusiness, .verification):
            return String(localized: "In Apple Business, open Settings, then Domains, then Add Domain. Choose Copy next to the code.")
        case (.appleBusiness, .mailServer):
            let index = Int(value.id.split(separator: "-").last ?? "") ?? 1
            return String(localized: "In Apple Business, set up email for your domain and copy mail server \(index) (an MX value). Apple asks you to add the mail servers after your people's email accounts are set up.")
        case (.appleBusiness, .signatureHost):
            return String(localized: "In Apple Business, set up email for your domain. Copy the CNAME record: its name goes in the Name field and its value in the field below it.")
        case (.appleBusiness, .senderPolicy):
            return String(localized: "In Apple Business, set up email for your domain. Copy the SPF value, which starts with v=spf1.")
        case (.appleBusiness, .signatureKey):
            // Apple Business's plan has no signature key; kept explicit so a new kind is reviewed.
            return String(localized: "Open your email provider's settings for your domain.")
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
            return String(localized: "Type the name your provider shows for this record, for example zmail or sig1._domainkey.")
        case .notASenderPolicy:
            return String(localized: "This isn't a sender policy. Copy the value that starts with v=spf1.")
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
                if model.signatureCheck != .found || (model.zohoFinish != nil && model.zohoFinish != .success(true)) {
                    Button("Check Again") { model.checkSignature() }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            switch model.step {
            case .ecosystem, .appleTier, .details:
                Button("Back") { model.back() }
            case .forwarding:
                if case .waitingForConfirmation = model.forwarding.phase {
                    Button("Back") { model.forwarding.changeAddress() }
                }
            default:
                EmptyView()
            }
            Spacer()
            switch model.step {
            case .forwarding:
                forwardingButtons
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

    @ViewBuilder
    private var forwardingButtons: some View {
        switch model.forwarding.phase {
        case .form:
            Button("Cancel") { onDone() }
            Button("Forward My Mail") { model.forwarding.start() }
                .buttonStyle(.borderedProminent)
                .disabled(!model.forwarding.canStart)
        case .working:
            // As in `.applying`: a stop between two changes could break the domain's mail.
            EmptyView()
        case .waitingForConfirmation:
            // The site's settings keep the request, so the next open starts at this step.
            Button("Finish Later") { onDone() }
            Button("Check Again") { model.forwarding.start() }
                .buttonStyle(.borderedProminent)
        case .done:
            Button("Done") { onDone() }.keyboardShortcut(.defaultAction)
        }
    }
}
