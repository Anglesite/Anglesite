import SwiftUI
import AnglesiteCore

/// The setup wizard's sheet: the steps with their states on the left, the step to do on the right.
struct SetupWizardView: View {
    @Bindable var model: SetupWizardModel
    let canPublish: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            steps
                .frame(width: 200, alignment: .leading)
            Divider()
            content
                .frame(width: 610, alignment: .topLeading)
                .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 480)
    }

    // MARK: - The list of steps

    private var steps: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Up Your Website")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(SetupWizardStep.entries(for: model.facts)) { entry in
                let isCurrent = entry.step == model.step
                Label(Self.name(entry.step), systemImage: Self.symbol(entry.state, isCurrent: isCurrent))
                    .font(isCurrent ? .body.weight(.semibold) : .body)
                    .foregroundStyle(isCurrent ? .primary : .secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(Self.name(entry.step)))
                    .accessibilityValue(Text(Self.stateWord(entry.state, isCurrent: isCurrent)))
            }
        }
        .padding(20)
    }

    static func name(_ step: SetupWizardStep) -> String {
        switch step {
        case .cloudflare: return String(localized: "Cloudflare Account")
        case .name: return String(localized: "Title and Language")
        case .license: return String(localized: "License")
        case .publish: return String(localized: "Publish")
        case .address: return String(localized: "Address")
        case .email: return String(localized: "Email")
        }
    }

    static func symbol(_ state: SetupWizardStep.State, isCurrent: Bool) -> String {
        if isCurrent { return "arrow.right.circle.fill" }
        switch state {
        case .done: return "checkmark.circle.fill"
        case .toDo, .needsAddress: return "circle"
        case .skipped: return "minus.circle"
        }
    }

    static func stateWord(_ state: SetupWizardStep.State, isCurrent: Bool) -> String {
        if isCurrent { return String(localized: "Current step") }
        switch state {
        case .done: return String(localized: "Done")
        case .toDo: return String(localized: "Not started")
        case .skipped: return String(localized: "Skipped")
        case .needsAddress: return String(localized: "Needs an address first")
        }
    }

    // MARK: - The step to do

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .cloudflare:
            // The same view as every other Cloudflare sign-in, with its own buttons.
            CloudflareOAuthSignInView(
                reason: String(localized: "Your website is stored in your own Cloudflare account. The free plan is enough to start."),
                tokenVerification: model.signIn.verification,
                signInHint: model.signIn.hint,
                onSignIn: { model.beginSignIn() },
                onCancel: { model.cancelSignIn() })
        case .name:
            nameStep
        case .license:
            page("Choose a License", "Your license tells visitors how they may reuse your content. \"All rights reserved\" means that they must ask you first.") {
                LicenseChoiceTable(selection: $model.license)
            } buttons: {
                primary("Continue") { Task { await model.saveLicense() } }
                    .disabled(!model.license.isContinueEnabled)
            }
        case .publish:
            page("Put Your Website Online", "Anglesite checks your website and publishes it at a free address. You can use an address of your own in the next step.") {
                if !canPublish {
                    Text("Your website isn't ready to publish yet. Wait until the preview shows it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } buttons: {
                primary("Publish Site") { model.handOff(to: .publish) }
                    .disabled(!canPublish)
            }
        case .address:
            page("Choose an Address", "Your website is online. You can connect a domain that you have, or buy one. Before you buy one, Anglesite shows the price and asks you.") {
                liveAddress
            } buttons: {
                Button("Keep the Free Address") { Task { await model.skip() } }
                primary("Connect a Domain…") { model.handOff(to: .connectDomain) }
            }
        case .email:
            page("Set Up Email", "Get email at your own address, for example hello@\(model.facts.tasks.hostname ?? "example.com").") {
                EmptyView()
            } buttons: {
                Button("Skip") { Task { await model.skip() } }
                primary("Set Up Email…") { model.handOff(to: .email) }
            }
        case nil:
            lastPage
        }
    }

    private var nameStep: some View {
        page("Name Your Website", "Visitors and search engines see the title. Screen readers use the language to read your pages correctly.") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Title")
                    TextField("Title", text: $model.title)
                        .labelsHidden()
                        .frame(width: 320)
                }
                GridRow {
                    Text("Language")
                    Picker("Language", selection: $model.language) {
                        ForEach(SetupLanguages.choices(including: model.language)) { choice in
                            Text(choice.name).tag(choice.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 320)
                }
            }
        } buttons: {
            primary("Continue") { Task { await model.saveName() } }
                .disabled(!model.canSaveName)
        }
    }

    @ViewBuilder
    private var lastPage: some View {
        if SiteSetupTasks.status(of: .address, facts: model.facts.tasks) == .inProgress(.addressNotLiveYet) {
            page("Publish One More Time", "Your website isn't at its new address yet. Publish it again to put it there.") {
                EmptyView()
            } buttons: {
                primary("Publish Site") { model.handOff(to: .publish) }
                    .disabled(!canPublish)
            }
        } else {
            page("Your Website Is Set Up", "To do a step that you skipped, choose View ▸ Show Setup Tasks.") {
                liveAddress
            } buttons: {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var liveAddress: some View {
        if let url = model.facts.tasks.lastPublished?.url {
            Link(url.absoluteString, destination: url)
                .textSelection(.enabled)
        }
    }

    // MARK: - Layout

    private func page(
        _ title: LocalizedStringKey, _ explanation: LocalizedStringKey,
        @ViewBuilder body: () -> some View, @ViewBuilder buttons: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            body()
            if let failure = model.failure {
                StatusLabel(failure.summary, tone: .danger)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = failure.detail { FailureDetailsView(detail: detail) }
            }
            Spacer(minLength: 0)
            HStack {
                if model.isSaving { ProgressView().controlSize(.small) }
                Spacer()
                // Nothing is lost: Publish Site and Setup Tasks go on at the step that is left.
                Button(model.step == nil ? "Close" : "Finish Later") { model.isPresented = false }
                    .keyboardShortcut(.cancelAction)
                buttons()
            }
            .disabled(model.isSaving)
        }
        .padding(24)
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
    }
}

/// The languages that the wizard offers, by name. Settings has the full field, for any other tag.
enum SetupLanguages {
    struct Choice: Identifiable {
        /// The BCP 47 tag.
        let id: String
        let name: String
    }

    static let common = [
        "ar", "bn", "cs", "da", "de", "el", "en", "en-US", "es", "fa", "fi", "fr", "he", "hi", "hu", "id", "it",
        "ja", "ko", "nb", "nl", "pl", "pt", "pt-BR", "ro", "ru", "sv", "th", "tr", "uk", "vi", "zh-Hans", "zh-Hant",
    ]

    /// The common languages and `tag`, which may be any other one, sorted by name.
    static func choices(including tag: String, locale: Locale = .current) -> [Choice] {
        (common.contains(tag) ? common : common + [tag])
            .map { Choice(id: $0, name: locale.localizedString(forIdentifier: $0) ?? $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Puts the wizard on the site window. A modifier of its own keeps the window's long body from
/// growing.
struct SetupWizardSheet: ViewModifier {
    let model: SiteWindowModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Bindable(model.setupWizard).isPresented, onDismiss: { model.setupWizard.sheetDidClose() }) {
                SetupWizardView(model: model.setupWizard, canPublish: model.canRunDeploy)
            }
            .onAppear { model.setupWizard.windowDidAppear() }
            .onChange(of: model.deploy.phase) { _, phase in
                if case .succeeded = phase { Task { await model.setupWizard.didFinish(.publish) } }
            }
    }
}
