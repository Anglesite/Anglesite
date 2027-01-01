import SwiftUI
import AppKit
import AnglesiteCore

struct SettingsView: View {
    var body: some View {
        TabView {
            // General leads (#529): everyday toggles shouldn't hide behind an "Advanced" label.
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            // Publishing needs a host's sign-in, so it isn't behind "Advanced" either.
            HostingSettingsView()
                .tabItem { Label("Hosting", systemImage: "globe") }
            SiriAndAgentsSettingsView()
                .tabItem { Label("Siri & Agents", systemImage: "waveform") }
            DevicePairingSettingsView()
                .tabItem { Label("iPhone/iPad", systemImage: "qrcode") }
            AdvancedSettingsView()
                .tabItem { Label("Advanced", systemImage: "gearshape.2") }
        }
        .frame(width: 540, height: 360)
    }
}

/// Everyday preferences: editing assists and accessibility (#529).
private struct GeneralSettingsView: View {
    @AppStorage(AppSettings.Key.assistantEnabled) private var assistantEnabled: Bool = true
    @AppStorage(AppSettings.Key.autoGenerateAltText) private var autoGenerateAltText: Bool = true
    @AppStorage(AppSettings.Key.autoGeneratePageCopy) private var autoGeneratePageCopy: Bool = true
    @AppStorage(AppSettings.Key.announcesLiveUpdates) private var announcesLiveUpdates: Bool = true
    @AppStorage(AppSettings.Key.notifiesOnCompletion) private var notifiesOnCompletion: Bool = true
    @AppStorage(AppSettings.Key.playsDialupSoundEffect) private var playsDialupSoundEffect: Bool = false

    var body: some View {
        Form {
            Section("Assistant") {
                Toggle("Use the assistant", isOn: $assistantEnabled)
                Text("Turns every assistant feature on or off: chat, image descriptions, copy review, writing help, and suggested page descriptions. When off, Anglesite sends nothing to Apple Intelligence. The assistant only ever suggests; nothing changes on your site until you accept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Group {
                    Toggle("Suggest descriptions for dropped images", isOn: $autoGenerateAltText)
                    Text("When you drop an image onto a page you're editing, Anglesite uses Apple's on-device vision model to suggest a description for screen readers. The suggestion waits in the inspector, and nothing changes until you choose Use Suggestion. Runs locally; requires Apple Intelligence to be enabled.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Auto-suggest descriptions for new pages and posts", isOn: $autoGeneratePageCopy)
                    Text("When you create a page or post, Anglesite uses Apple's on-device model to suggest a short SEO description. Runs locally; requires Apple Intelligence to be enabled. Falls back to a title-derived description when off or unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .disabled(!assistantEnabled)
                // Nothing else says that a new image now waits for the owner.
                if !assistantEnabled || !autoGenerateAltText {
                    StatusLabel("Anglesite suggests no image descriptions now. Write one for each image, so that people who can't see it know what it shows.", tone: .warning)
                        .font(.callout)
                }
            }

            Section("Notifications") {
                Toggle("Notify when site operations finish", isOn: $notifiesOnCompletion)
                Text("Posts a notification when a Publish, Backup, or Audit finishes while Anglesite is in the background — success or failure. Clicking the notification brings the site's window to the front. Delivery starts quietly; promote or silence Anglesite in System Settings › Notifications.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Sound") {
                Toggle("Play dial-up sound while loading", isOn: $playsDialupSoundEffect)
                Text("Plays one nostalgic dial-up modem call while the preview starts up, then goes quiet. Purely decorative — off by default.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Accessibility") {
                Toggle("Announce live updates to VoiceOver", isOn: $announcesLiveUpdates)
                Text("Speaks streaming chat responses (start, and the reply when it finishes) and publishing progress (start, errors, and the final result) as VoiceOver announcements. Turn off if you prefer to read these surfaces by navigating to them yourself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // The on-demand screening model (#2068). Hidden entirely until a download is pinned
            // (`KevModelAssetPin.isConfigured`) or a model is installed, so a build with nothing
            // published never shows a button that can't work.
            if screeningModel.isAvailable {
                Section("Comment Screening") {
                    ScreeningModelRow(model: screeningModel)
                    Text("Checks new comments on this Mac before they appear on your site and holds anything that looks like spam for you to review under Website › Moderation. The screening model is about 1 GB, stays on your Mac, and never sends your comments anywhere.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .task { await screeningModel.refresh() }
    }

    private var screeningModel: KevModelDownloadModel { .shared }
}

/// Download / progress / Ready + Remove / try again, in owner vocabulary (decision D1).
private struct ScreeningModelRow: View {
    @Bindable var model: KevModelDownloadModel

    var body: some View {
        switch model.status {
        case .notInstalled:
            Button("Download Screening Model") { model.download() }
        case .downloading(let progress):
            HStack {
                ProgressView(value: progress.fraction)
                Text("Downloading…").foregroundStyle(.secondary)
                Button("Cancel") { model.cancel() }
            }
        case .installed:
            HStack {
                Label("Ready", systemImage: "checkmark.circle")
                Spacer()
                Button("Remove Screening Model") { Task { await model.remove() } }
            }
        case .failed(let action, let failure):
            HStack(alignment: .top) {
                FailureNote(failure: failure)
                Spacer()
                Button("Try Again") {
                    switch action {
                    case .download: model.download()
                    case .remove: Task { await model.remove() }
                    }
                }
            }
        }
    }
}

/// The active chat backend, then whether this Mac can use Siri with Anglesite. The backends are Apple
/// Intelligence (on-device), then Cloudflare Workers AI. A custom endpoint and ACP (Agent Client
/// Protocol) agents (#602) are behind "Other Models"
/// (docs/specs/2026-12-22-cloudflare-first-providers-decision.md).
private struct SiriAndAgentsSettingsView: View {
    @AppStorage(AppSettings.Key.activeAssistantBackend) private var activeAssistantBackend: String = "foundationModels"
    @AppStorage(AppSettings.Key.externalLLMBaseURL) private var externalLLMBaseURLText: String = ""
    @AppStorage(AppSettings.Key.externalLLMModel) private var externalLLMModel: String = ""
    @State private var agents: [ACPAgentConnection] = []
    /// Opens by itself when another model is chosen or set up (`reload()`), so nobody has to look
    /// for a setting they made.
    @State private var showsOtherModels = false
    @State private var editingAgent: ACPAgentConnection?
    @State private var isPresentingEditor = false
    /// The ACP Agents section's failed load (#2292): owner copy, raw reason under Show Details.
    /// Kept apart from `actionFailure` so a save or remove can't hide it, and a reload can't hide a
    /// failed save or remove.
    @State private var loadFailure: OwnerFacingCopy.Failure?
    /// The ACP Agents section's last failed save or remove (#2292).
    @State private var actionFailure: OwnerFacingCopy.Failure?

    private let store = ACPAgentStore()

    var body: some View {
        Form {
            Section("Active Model") {
                Picker("Model", selection: $activeAssistantBackend) {
                    Text("Apple Intelligence (On-Device)").tag("foundationModels")
                    Text("Cloudflare Workers AI").tag(WorkersAI.backendID)
                    if showsOtherModels || usesOtherModel {
                        Divider()
                        Text("Custom Endpoint").tag("externalLLM")
                        ForEach(agents) { agent in
                            Text(agent.name).tag("acp:\(agent.id.uuidString)")
                        }
                    }
                }
                .labelsHidden()
                if activeAssistantBackend == WorkersAI.backendID {
                    // Price and off-device disclosure, where the owner makes the choice.
                    Text("Workers AI uses your Cloudflare sign-in and includes a free amount each day. On Cloudflare's free plan, the assistant stops when that is used up and starts again the next day. On the Workers Paid plan, Cloudflare then charges $0.011 for each 1,000 neurons, its unit of use.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Link("See Workers AI Prices", destination: Self.workersAIPricingURL)
                        .font(.caption)
                    BudgetAlertNote(font: .caption)
                    Text("While Workers AI is the active model, your chat messages, the recent conversation, and the text of the page you're editing leave this Mac and go to Cloudflare with every request.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                DisclosureGroup("Other Models", isExpanded: $showsOtherModels) {
                    Text("Use a model from another company, one you run yourself, or an agent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if showsOtherModels {
                otherModelSections
            }

            SiriReadinessSettingsSection()
        }
        .formStyle(.grouped)
        .padding()
        .task {
            reload()
            showsOtherModels = usesOtherModel || !externalLLMBaseURLText.isEmpty || !agents.isEmpty || loadFailure != nil
        }
        .sheet(isPresented: $isPresentingEditor) {
            ACPAgentEditorSheet(existing: editingAgent) { saved in
                do {
                    if editingAgent != nil {
                        try store.update(saved)
                    } else {
                        try store.add(saved)
                    }
                    actionFailure = nil
                    reload(afterChange: true)
                } catch {
                    actionFailure = SettingsFailure.saveAgent(saved.name, error)
                }
                isPresentingEditor = false
            } onCancel: {
                isPresentingEditor = false
            }
        }
    }

    private static let workersAIPricingURL = URL(string: "https://developers.cloudflare.com/workers-ai/platform/pricing/")!

    /// The active model is a custom endpoint or an agent.
    private var usesOtherModel: Bool {
        activeAssistantBackend != "foundationModels" && activeAssistantBackend != WorkersAI.backendID
    }

    @ViewBuilder
    private var otherModelSections: some View {
        Section("External LLM Endpoint") {
            TextField("Base URL", text: $externalLLMBaseURLText, prompt: Text("https://api.openai.com/v1"))
            TextField("Model", text: $externalLLMModel, prompt: Text("gpt-4o-mini"))
            KeychainTokenRow(
                title: "API Key",
                read: { try KeychainStore().readExternalLLMAPIKey() },
                write: { try KeychainStore().writeExternalLLMAPIKey($0) },
                clear: {
                    try KeychainStore().clearExternalLLMAPIKey()
                    AppSettings.shared.externalLLMVerifiedBaseURL = nil
                    AppSettings.shared.externalLLMVerifiedDetail = nil
                },
                verify: { key in await Self.verifyExternalLLMEndpoint(baseURLText: externalLLMBaseURLText, apiKey: key) },
                cachedIdentity: {
                    let trimmed = externalLLMBaseURLText.trimmingCharacters(in: .whitespaces)
                    guard let verified = AppSettings.shared.externalLLMVerifiedBaseURL, verified == trimmed else { return nil }
                    return .init(label: "Connected", detail: AppSettings.shared.externalLLMVerifiedDetail, avatarURL: nil)
                }
            )
            Text("Works with any OpenAI-compatible chat-completions endpoint — hosted providers or a self-hosted server on this machine or your network (e.g. Ollama, llama.cpp, vLLM). The base URL should not include \"/chat/completions\"; Anglesite appends it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            // Off-device disclosure (#1965, LLM policy 2026-07-08 §8): the opt-in has to say
            // what leaves the Mac. `ExternalLLMBackend` sends the page text (capped at
            // `maxPageContentCharacters`) plus up to `maxHistoryMessages` of history per request.
            Text("While Custom Endpoint is the active model, your chat messages, the recent conversation, and the text of the page you're editing are sent to this server with every request — they leave this Mac unless the server is one you run here. Choose a provider you trust with your site's content.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("ACP Agents") {
            // After a failed load the list is empty but the saved agents are unchanged, so the
            // failure note speaks instead of the empty-state text.
            if agents.isEmpty, loadFailure == nil {
                Text("No agents configured.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(agents) { agent in
                LabeledContent(agent.name) {
                    HStack(spacing: 8) {
                        Text(transportSummary(agent.transport))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Edit…") {
                            editingAgent = agent
                            isPresentingEditor = true
                        }
                        Button("Remove") { remove(agent) }
                    }
                }
            }
            Button("Add Agent…") {
                editingAgent = nil
                isPresentingEditor = true
            }
            if let loadFailure {
                FailureNote(failure: loadFailure)
            }
            if let actionFailure {
                FailureNote(failure: actionFailure)
            }
        }
    }

    /// `afterChange`: this reload follows a save or remove that succeeded (see
    /// `SettingsFailure.loadAgents`).
    private func reload(afterChange: Bool = false) {
        do {
            agents = try store.load()
            loadFailure = nil
        } catch {
            loadFailure = SettingsFailure.loadAgents(error, afterChange: afterChange)
        }
    }

    private func remove(_ agent: ACPAgentConnection) {
        do {
            try store.remove(id: agent.id)
            // Best-effort: clears a `.remote` agent's bearer token so removing the connection
            // doesn't leave it orphaned in the Keychain forever (no-op for `.stdio` agents, which
            // never write one — `SecretStore.delete` of a missing entry is defined as a no-op).
            // A Keychain failure here doesn't block the removal itself, which already succeeded.
            try? KeychainStore().clearACPAgentToken(id: agent.id)
            // Selecting Foundation Models back if the removed agent was active avoids leaving
            // `activeAssistantBackend` pointing at a now-nonexistent agent — `AssistantBackendResolver`
            // would already fall back gracefully, but resetting the picker keeps the UI honest.
            if activeAssistantBackend == "acp:\(agent.id.uuidString)" {
                activeAssistantBackend = "foundationModels"
            }
            actionFailure = nil
            reload(afterChange: true)
        } catch {
            actionFailure = SettingsFailure.removeAgent(agent.name, error)
        }
    }

    private func transportSummary(_ transport: ACPAgentConnection.Transport) -> String {
        switch transport {
        case .stdio(let command, _): return "Local · \(command)"
        case .remote(let url): return "Remote · \(url.absoluteString)"
        }
    }

    /// Thin mapping from `ExternalLLMVerifier`'s Core-level result to the App-side
    /// `KeychainTokenRow.VerifyOutcome` UI type (#1907 — step 3 of #1818's owner-approved plan).
    /// On success, persists the verified base URL + detail to `AppSettings` so
    /// `KeychainTokenRow`'s `cachedIdentity` can show "Connected" next time Settings opens
    /// without repeating this network call (#1482 review) — `ExternalLLMVerifier` itself stays
    /// free of `AppSettings` side effects so it's testable in isolation.
    private static func verifyExternalLLMEndpoint(baseURLText: String, apiKey: String) async -> KeychainTokenRow.VerifyOutcome {
        switch await ExternalLLMVerifier().verify(baseURLText: baseURLText, apiKey: apiKey) {
        case .success(let detail):
            return .success(.init(label: "Connected", detail: detail, avatarURL: nil), onSaved: {
                AppSettings.shared.externalLLMVerifiedBaseURL = baseURLText.trimmingCharacters(in: .whitespaces)
                AppSettings.shared.externalLLMVerifiedDetail = detail
            })
        case .failure(let message):
            return .failure(message)
        }
    }
}

/// Add/edit sheet for one `ACPAgentConnection`. `onSave` receives the fully-formed connection;
/// the remote credential (if any) is written directly to the Keychain here (not threaded back
/// through `onSave`) since it never belongs in the non-secret `ACPAgentStore` record.
private struct ACPAgentEditorSheet: View {
    enum TransportKind: String, CaseIterable { case local = "Local", remote = "Remote" }

    let existing: ACPAgentConnection?
    let onSave: (ACPAgentConnection) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var kind: TransportKind
    @State private var command: String
    @State private var argumentsText: String
    @State private var urlText: String
    // A fresh, STABLE id for a new agent — seeded once via `init` below, not a computed
    // `existing?.id ?? UUID()`. That looks equivalent but is a real bug: `UUID()` in the fallback
    // branch would mint a NEW random id every time the property is read, so the Keychain write
    // (`KeychainTokenRow`'s `write` closure, evaluated at Save time) and the
    // `ACPAgentConnection(id:...)` constructed a few lines later in `save()` would end up with two
    // DIFFERENT ids — silently orphaning the just-saved token.
    @State private var agentID: UUID

    /// Seeds every `@State` property synchronously from `existing` before the first render —
    /// deliberately NOT an `.onAppear { populate() }` pattern, because `KeychainTokenRow`'s own
    /// `.task { await refreshStatus() }` (which reads `agentID` to look up the stored token) has
    /// no guaranteed ordering against a parent's `.onAppear`. Seeding in `init` means `agentID` is
    /// already correct on the very first render, so there is no race to reason about.
    init(existing: ACPAgentConnection?, onSave: @escaping (ACPAgentConnection) -> Void, onCancel: @escaping () -> Void) {
        self.existing = existing
        self.onSave = onSave
        self.onCancel = onCancel

        var kind: TransportKind = .local
        var command = ""
        var argumentsText = ""
        var urlText = ""
        switch existing?.transport {
        case .stdio(let cmd, let arguments):
            kind = .local
            command = cmd
            argumentsText = arguments.joined(separator: " ")
        case .remote(let url):
            kind = .remote
            urlText = url.absoluteString
        case nil:
            break
        }

        _agentID = State(initialValue: existing?.id ?? UUID())
        _name = State(initialValue: existing?.name ?? "")
        _kind = State(initialValue: kind)
        _command = State(initialValue: command)
        _argumentsText = State(initialValue: argumentsText)
        _urlText = State(initialValue: urlText)
    }

    var body: some View {
        Form {
            TextField("Name", text: $name)
            Picker("Transport", selection: $kind) {
                ForEach(TransportKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if kind == .local {
                TextField("Command", text: $command, prompt: Text("claude-code-acp"))
                TextField("Arguments (space-separated)", text: $argumentsText)
            } else {
                TextField("URL", text: $urlText, prompt: Text("https://agent.example.com/acp"))
                KeychainTokenRow(
                    title: "Bearer token",
                    read: { try KeychainStore().readACPAgentToken(id: agentID) },
                    write: { try KeychainStore().writeACPAgentToken($0, id: agentID) },
                    clear: { try KeychainStore().clearACPAgentToken(id: agentID) }
                )
            }

            // Same disclosure as the External LLM section (#1965): an agent is an opt-in that
            // sees the owner's content. A `.stdio` agent execs inside the site's container with
            // `Source/` as its working directory; a `.remote` one receives the chat over the network.
            Text(kind == .local
                 ? "This agent runs alongside your site and can read and change its files while it works. Only add agents you trust with your site's content."
                 : "While the agent is the active model, your chat messages, the address of the page you're on, and the element you selected are sent to this address over the network. Only add agents you trust with your site's content.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Cancel", action: onCancel)
                Spacer()
                Button("Save") { save() }
                    .disabled(!isValid)
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 420)
    }

    private var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch kind {
        case .local: return !command.trimmingCharacters(in: .whitespaces).isEmpty
        case .remote: return URL(string: urlText) != nil
        }
    }

    private func save() {
        let transport: ACPAgentConnection.Transport
        switch kind {
        case .local:
            let args = argumentsText.split(separator: " ").map(String.init)
            transport = .stdio(command: command, arguments: args)
        case .remote:
            guard let url = URL(string: urlText) else { return }
            transport = .remote(url: url)
        }
        onSave(ACPAgentConnection(id: agentID, name: name, transport: transport))
    }
}

/// Where sites are published and where their copies go: Cloudflare, and GitHub as the alternative.
/// Both sign-ins are here, because an owner can't publish without one.
private struct HostingSettingsView: View {
    @AppStorage(AppSettings.Key.siteCopyHost) private var siteCopyHost: RepoHost = .cloudflareArtifacts
    /// Bumped when Sign Out removes Cloudflare access, so the legacy token row reads the Keychain
    /// again (#2309).
    @State private var cloudflareAccessRemovals = 0
    /// Bumped when the legacy token row saves or clears, so the Sign Out row reads it again.
    @State private var cloudflareLegacyTokenChanges = 0

    var body: some View {
        Form {
            Section("Cloudflare") {
                CloudflareOAuthStatusRow(
                    legacyTokenChanges: cloudflareLegacyTokenChanges,
                    onRemoved: { cloudflareAccessRemovals += 1 })
                Text("Anglesite publishes your sites to Cloudflare, unless you choose another host for a site. You sign in once, here or when you publish, for every part of Anglesite that uses Cloudflare. The sign-in stays in the Keychain on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                DisclosureGroup("Use an API Token Instead") {
                    CloudflareTokenRow(onChange: { cloudflareLegacyTokenChanges += 1 })
                        .id(cloudflareAccessRemovals)
                    Text("Anglesite uses this token only when you aren't signed in above. Sign Out removes it too. It stays in the Keychain on this Mac and is never written to logs. An exported `CLOUDFLARE_API_TOKEN` in the shell that launched Anglesite takes precedence over both.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("GitHub") {
                GitHubSignInStatusRow()
                Text("An alternative to Cloudflare, with its own account. Anglesite can keep the copies of your sites there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                KeychainTokenRow(
                    title: "GitHub personal access token",
                    read: { try KeychainStore().readGitHubPersonalAccessToken() },
                    write: { try KeychainStore().writeGitHubToken($0) },
                    clear: {
                        try KeychainStore().clearGitHubToken()
                        // A GitHub sign-in (#2310) still names the connected account.
                        if (try? KeychainStore().readGitHubOAuthCredential()) == nil {
                            AppSettings.shared.gitHubAccount = nil
                        }
                    },
                    verify: { token in
                        switch await GitHubAPITokenVerifier().verify(token: token) {
                        case .success(let account):
                            return .success(.init(label: account.login, detail: account.name, avatarURL: account.avatarURL),
                                            onSaved: { AppSettings.shared.gitHubAccount = account })
                        case .failure(let error):
                            return .failure(error.userMessage, detail: error.technicalDetail)
                        }
                    },
                    cachedIdentity: {
                        AppSettings.shared.gitHubAccount.map { .init(label: $0.login, detail: $0.name, avatarURL: $0.avatarURL) }
                    }
                )
                Text("Lets Anglesite back up your sites and publish them to your GitHub account. Create a fine-grained token at github.com/settings/tokens for All repositories with these permissions: Contents (read and write), Administration (read and write — lets Anglesite create a new project on GitHub when publishing), Pages (read and write — for publishing with GitHub Pages), Repository security advisories (read), and Dependabot alerts (read — both show a site's open security reports). Stored in the macOS Keychain and never written to logs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Copies of your sites") {
                Picker("Keep new copies on", selection: $siteCopyHost) {
                    Text("Cloudflare").tag(RepoHost.cloudflareArtifacts)
                    Text("GitHub").tag(RepoHost.github)
                }
                Text("Where Keep a Copy puts a site's private copy. A site that already has a copy stays where it is.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

/// Copy and formatting for the "Remote Development Server" section, pulled out of the private
/// view so it's directly testable (#858) — `Text` can't be introspected, and the view itself is
/// `private`, so these three literals previously had no test seam at all.
enum AdvancedSettingsCopy {
    static let sectionTitle = "Remote Development Server"
    static let hostPlaceholder = "my-mac.local"

    /// Plain digits, no locale grouping. `Text("\(port)")` interpolates through
    /// `LocalizedStringKey`, which applies locale grouping to the `Int` (`4321` → `4,321`) — the
    /// root cause of #858's comma bug. `Text(verbatim:)` with this plain `String` avoids it.
    static func portPlaceholder(_ port: Int) -> String { String(port) }
}

/// Development overrides and diagnostics — the sharp tools (#529).
private struct AdvancedSettingsView: View {
    @AppStorage(AppSettings.Key.sitesRootOverride) private var sitesRootOverride: String = ""
    @AppStorage(AppSettings.Key.debugPaneEnabled) private var debugPaneEnabled: Bool = false
    @AppStorage(AppSettings.Key.developerToolsEnabled) private var developerToolsEnabled: Bool = false
    @AppStorage(AppSettings.Key.workerIssuesEnabled) private var workerIssuesEnabled: Bool = false
    @AppStorage(AppSettings.Key.workerIssuesConsentVersion) private var workerIssuesConsentVersion: Int = 0
    @State private var workerIssuesConsentPresented = false

    /// The error-report toggle reads as on only under current consent (#2095 slice 5). Turning it
    /// on without that consent asks first, through `workerIssuesConsentPresented`.
    private var workerIssuesToggle: Binding<Bool> {
        Binding(
            get: { workerIssuesEnabled && WorkerIssuesConsent.isCurrent(workerIssuesConsentVersion) },
            set: { isOn in
                if isOn && !WorkerIssuesConsent.isCurrent(workerIssuesConsentVersion) {
                    workerIssuesConsentPresented = true
                } else {
                    workerIssuesEnabled = isOn
                }
            })
    }
    @AppStorage(AppSettings.Key.botPreferenceSyncUIEnabled) private var botPreferenceSyncUIEnabled: Bool = false
    @AppStorage(AppSettings.Key.lanRuntimeHost) private var lanRuntimeHost: String = ""
    @AppStorage(AppSettings.Key.lanRuntimePreviewPort) private var lanRuntimePreviewPort: String = ""
    @AppStorage(AppSettings.Key.lanRuntimeMCPPort) private var lanRuntimeMCPPort: String = ""
    @AppStorage(AppSettings.Key.safariMCPBridgePort) private var safariMCPBridgePortText: String = ""
    @StateObject private var lanScan = LANHostScanCoordinator()

    /// Same visibility rule as the Debug pane (`DebugPaneVisibility`): always present in Debug
    /// builds; in Release only after the diagnostics opt-in. The LAN runtime is dev/test
    /// infrastructure (#589/#601), not a user-facing feature.
    private var showsLANRuntimeSection: Bool {
        #if DEBUG
        return true
        #else
        return debugPaneEnabled
        #endif
    }

    /// The one gate every code editor and the Safari bridge section read (#1964, D1) — see
    /// `DeveloperToolsVisibility` for why, unlike `showsLANRuntimeSection`, Debug builds don't
    /// auto-reveal it.
    private var developerTools: DeveloperToolsVisibility {
        DeveloperToolsVisibility(settingEnabled: developerToolsEnabled)
    }

    /// The effective port for the Safari MCP Bridge section below — falls back to
    /// `SafariMCPBridgeDetector.defaultPort` for an empty or out-of-range field, via the shared
    /// `AppSettings.parsePort(_:default:)` rule so this and `AppSettings.safariMCPBridgePort`
    /// can never silently diverge.
    private var safariMCPBridgePort: Int {
        AppSettings.parsePort(safariMCPBridgePortText, default: SafariMCPBridgeDetector.defaultPort)
    }

    var body: some View {
        Form {
            Section("Sites root") {
                FolderPickerRow(
                    label: "Sites root override",
                    placeholder: "iCloud Drive → Anglesite",
                    path: $sitesRootOverride,
                    promptTitle: "Choose sites root directory"
                )
                Text("By default, Anglesite saves new and imported site packages to the Anglesite folder in iCloud Drive, falling back to `~/Sites/` when iCloud is unavailable. Override this for development or testing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Developer Tools") {
                Toggle("Show developer tools", isOn: $developerToolsEnabled)
                    .accessibilityIdentifier(AXID.settingsDeveloperToolsToggle)
                Text("Adds a Source tab and code-level Style and Metadata inspectors to the Component Editor, opens your site's other files as plain text, and shows the Safari bridge setup below. Off by default: Anglesite takes care of these files for you, and everything you publish works without them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // The first Developer feature (#2095): opts each site's Worker into Cloudflare
                // Workers Issues on its next publish. Rides the toggle above, and deploy reads
                // `AppSettings.tracksWorkerIssues`, so hiding developer tools also switches it off.
                if developerTools.showsWorkerIssuesSetting {
                    Toggle("Track errors in your site's Workers", isOn: workerIssuesToggle)
                        .accessibilityIdentifier(AXID.settingsWorkerIssuesToggle)
                        // #2095 slice 5: the owner agrees to exactly what is sent before anything is.
                        .alert("Send Worker errors to their authors?", isPresented: $workerIssuesConsentPresented) {
                            Button("Turn On") {
                                workerIssuesConsentVersion = WorkerIssuesConsent.currentVersion
                                workerIssuesEnabled = true
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("When a Worker on your site runs into an error in its own code, Anglesite reports it to the Worker's authors so they can fix it. The report is public and contains only the kind of error and where in the Worker's code it happened. The error text, your visitors' requests, and your site's address are never sent. You can turn this off at any time; it stops with your next publish.")
                        }
                    Text("Asks Cloudflare to group repeated errors from your site's Workers, and sends errors that come from a Worker's own code to its authors so they can fix them. Only the kind of error and where in the Worker's code it happened are sent — never the error text, your visitors' requests, or your site's address. Takes effect the next time you publish, and only on sites with Workers turned on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // The bridge's setup guidance is a Terminal command (#1910) — a developer tool by
            // definition (decision D1), so the whole section rides the toggle above rather than
            // the Debug-pane rule the LAN section uses.
            if developerTools.showsSafariBridgeSetup {
                Section("Safari MCP Bridge") {
                    LabeledContent("Bridge port") {
                        TextField("", text: $safariMCPBridgePortText,
                                  prompt: Text(verbatim: AdvancedSettingsCopy.portPlaceholder(SafariMCPBridgeDetector.defaultPort)))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 100)
                            .accessibilityLabel("Safari MCP bridge port")
                            .accessibilityIdentifier(AXID.settingsSafariMCPBridgePort)
                    }
                    SafariMCPBridgeStatusRow(port: safariMCPBridgePort)
                }
            }

            if showsLANRuntimeSection {
                Section(AdvancedSettingsCopy.sectionTitle) {
                    LabeledContent("Runtime host") {
                        TextField("", text: $lanRuntimeHost, prompt: Text(verbatim: AdvancedSettingsCopy.hostPlaceholder))
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 240)
                            .accessibilityLabel("LAN runtime host")
                    }
                    LabeledContent("Preview port") {
                        TextField("", text: $lanRuntimePreviewPort,
                                  prompt: Text(verbatim: AdvancedSettingsCopy.portPlaceholder(LANRuntimeConfiguration.defaultPreviewPort)))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 100)
                            .accessibilityLabel("LAN runtime preview port")
                    }
                    LabeledContent("MCP port") {
                        TextField("", text: $lanRuntimeMCPPort,
                                  prompt: Text(verbatim: AdvancedSettingsCopy.portPlaceholder(LANRuntimeConfiguration.defaultMCPPort)))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 100)
                            .accessibilityLabel("LAN runtime MCP port")
                    }

                    lanDiscoveryControls

                    Text("Dev/test only: when this Mac can't boot the local container runtime (e.g. inside a VM without nested virtualization), Anglesite connects preview and editing to a site preview already running on the named host over the trusted local network. Leave the host blank to disable. Takes effect the next time a site window opens.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Diagnostics") {
                Toggle("Show Debug Pane menu item", isOn: $debugPaneEnabled)
                #if DEBUG
                Text("Debug builds always show the Debug Pane (View → Show Debug Pane, ⌥⌘D) regardless of this setting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #else
                Text("Adds View → Show Debug Pane (⌥⌘D), a live tail of every subprocess. Takes effect on the next launch. You can also hold ⌥ while launching Anglesite to reveal it once.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
                Toggle("Show Cloudflare bot management option in Content Licensing", isOn: $botPreferenceSyncUIEnabled)
                Text("Lets you choose, per site, whether Anglesite's own AI-bot blocklist or Cloudflare's Bot Preference Sync (a Cloudflare dashboard setting) manages named-bot blocking in robots.txt. Off by default while this option is experimental.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    @ViewBuilder
    private var lanDiscoveryControls: some View {
        Button {
            lanScan.startScan()
        } label: {
            if lanScan.state == .scanning {
                ProgressView().controlSize(.small)
            } else {
                Text("Find on local network")
            }
        }
        .disabled(lanScan.state == .scanning)
        .accessibilityLabel("Find LAN runtime hosts on local network")
        .onChange(of: lanScan.state) { _, newState in
            if case .result(.autoPopulate(let host)) = newState {
                apply(host)
            }
        }

        switch lanScan.state {
        case .result(.chooseFrom(let hosts)):
            ForEach(Array(hosts.enumerated()), id: \.offset) { _, host in
                Button {
                    apply(host)
                } label: {
                    Text("\(host.dnsName) — \(host.ipAddress) — \(host.siteName)")
                }
                .buttonStyle(.plain)
            }
        case .result(.empty):
            Text("No anglesite-lan-host instances found on the local network.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .idle, .scanning, .result(.autoPopulate):
            EmptyView()
        }
    }

    private func apply(_ host: DiscoveredLANHost) {
        lanRuntimeHost = host.dnsName
        lanRuntimePreviewPort = String(host.previewPort)
        lanRuntimeMCPPort = String(host.mcpPort)
    }
}

/// Cloudflare OAuth connection status (#1211) — the sibling of `CloudflareTokenRow` for the
/// OAuth credential that every production Cloudflare call site now tries first (env var, then
/// this, then the legacy pasted token — see `CloudflareAPICredentials.resolve()`): status, sign-in
/// and sign-out. Signing in here publishes nothing, and also replaces a sign-in that Cloudflare
/// refuses (`CloudflareSettingsSignInModel`). The status is local-only (no network call) — whether
/// a credential is stored and whether it still carries a refresh token, not a live-verified
/// account name.
private struct CloudflareOAuthStatusRow: View {
    /// Changes when the legacy token row below saves or clears, so this row reads again.
    let legacyTokenChanges: Int
    /// Called after Sign Out removed the stored access, so the legacy token row reads again.
    let onRemoved: () -> Void

    /// Deliberately *not* the raw `CloudflareOAuthCredential` — this row only ever needs
    /// "what is stored?" and "has a refresh token?", so it derives those in `refreshStatus()`
    /// instead of retaining the credential's plaintext access/refresh tokens in view state,
    /// matching `KeychainTokenRow`'s existing "don't hold secret bytes you don't need" posture
    /// in this same file.
    @State private var access = CloudflareStoredAccess(hasSignIn: false, hasLegacyToken: false)
    @State private var canAutoRefresh = false
    @State private var errorMessage: String?
    @State private var confirmSignOutPresented = false
    @State private var signIn = CloudflareSettingsSignInModel()

    var body: some View {
        LabeledContent("Account") {
            VStack(alignment: .trailing, spacing: 6) {
                statusLabel
                // Available whenever any stored credential still gives Anglesite access (#2309),
                // including an old pasted token on its own.
                HStack(spacing: 8) {
                    // Two literals, not a ternary: a ternary makes a `String`, which isn't localized.
                    if access.hasSignIn {
                        Button("Sign In Again…") { signIn.present(replacingSignIn: true) }
                    } else {
                        Button("Sign In to Cloudflare…") { signIn.present(replacingSignIn: false) }
                    }
                    Button("Sign Out…") { confirmSignOutPresented = true }
                        .disabled(access.isEmpty)
                }
                if let errorMessage {
                    StatusLabel(errorMessage, tone: .danger)
                        .font(.caption)
                }
            }
        }
        .onAppear { refreshStatus() }
        .onChange(of: legacyTokenChanges) { refreshStatus() }
        // Every way the sheet closes ends the sign-in and shows what is stored now.
        .sheet(isPresented: $signIn.isPresented, onDismiss: {
            signIn.cancel()
            errorMessage = nil
            refreshStatus()
        }) {
            CloudflareOAuthSignInView(
                reason: String(localized: "Sign in once for every part of Anglesite that uses Cloudflare. This doesn't publish anything."),
                tokenVerification: signIn.verification,
                signInHint: signIn.hint,
                onSignIn: { signIn.begin() },
                onCancel: { signIn.cancel() })
        }
        .alert("Sign out of Cloudflare?", isPresented: $confirmSignOutPresented) {
            Button("Sign Out", role: .destructive) { signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if CloudflareStoredAccess.hasEnvironmentToken() {
                // Developer setup: the launching shell's token outranks everything stored, so
                // Sign Out doesn't end access. Say so instead of claiming it does (#2340 review).
                Text("Anglesite will remove the Cloudflare sign-in saved on this Mac. Publishing still works while CLOUDFLARE_API_TOKEN is set in the environment Anglesite was opened from.")
            } else {
                Text("Anglesite will no longer be able to publish your sites, manage their addresses and email, or back up a site kept on Cloudflare until you sign in to Cloudflare again.")
            }
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        if access.readFailed {
            // Sign Out stays enabled, but the row doesn't claim a connection it couldn't check.
            Label("Anglesite couldn't check your Cloudflare sign-in", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
        } else if access.hasSignIn {
            Label(
                canAutoRefresh ? "Connected" : "Connected (won't auto-refresh)",
                systemImage: "checkmark.circle.fill"
            )
            .font(.footnote)
            .labelStyle(.status(.success))
        } else if access.hasLegacyToken {
            Label("Connected with an older API token", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .labelStyle(.status(.success))
        } else {
            Text("Not connected")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func refreshStatus() {
        let store = KeychainStore()
        access = CloudflareStoredAccess.read(from: store)
        canAutoRefresh = (try? store.readCloudflareOAuthCredential())?.refreshToken != nil
    }

    private func signOut() {
        Task {
            do {
                try await CloudflareStoredAccess.removeAll(from: KeychainStore())
                errorMessage = nil
            } catch {
                errorMessage = String(localized: "Couldn't clear the stored credential.")
            }
            refreshStatus()
            // The cached account name belongs to the old token: clear it whenever that token is
            // gone, even if another slot couldn't be cleared (#2340 review).
            if !access.hasLegacyToken { AppSettings.shared.cloudflareAccount = nil }
            onRemoved()
        }
    }
}

/// Cloudflare API token row — the Keychain-token row bound to the Cloudflare slot. Verifies
/// against Cloudflare before persisting (same "verify then persist" shape `TokenOnboarding`
/// uses at deploy time) so the row can surface the connected account, not just "token stored".
private struct CloudflareTokenRow: View {
    /// Called after a save or clear, so the Sign Out row above reads the Keychain again (#2309).
    var onChange: () -> Void = {}

    var body: some View {
        KeychainTokenRow(
            title: "Cloudflare API token",
            read: { try KeychainStore().readCloudflareToken() },
            write: { try KeychainStore().writeCloudflareToken($0) },
            clear: {
                try KeychainStore().clearCloudflareToken()
                AppSettings.shared.cloudflareAccount = nil
            },
            verify: { token in
                // siteDirectory is vestigial on this protocol — verification is a pure API call.
                switch await CloudflareAPITokenVerifier().verify(token: token, siteDirectory: FileManager.default.homeDirectoryForCurrentUser) {
                case .success(let account):
                    return .success(.init(label: account.name ?? "Verified", detail: account.email, avatarURL: nil),
                                    onSaved: { AppSettings.shared.cloudflareAccount = account })
                case .failure(let error):
                    return .failure(error.userMessage, detail: error.technicalDetail)
                }
            },
            cachedIdentity: {
                AppSettings.shared.cloudflareAccount.map { .init(label: $0.name ?? "Verified", detail: $0.email, avatarURL: nil) }
            },
            onStoredChange: onChange
        )
    }
}

/// Generic Keychain-backed token row (Cloudflare, GitHub). Reads the current state from the
/// Keychain on appear; saves a new value on commit; clears the slot on "Clear". The field stays
/// a `SecureField` so the token doesn't appear in a screen share, but the actual secret bytes
/// only round-trip when the user edits the field — appearing only redacts.
///
/// When `verify` is supplied, `Save` checks the token against the provider's API first and, on
/// success, surfaces the connected account — "Signed in as octocat" with an avatar for GitHub,
/// a checkmark + account name for Cloudflare — instead of a bare "Saved." This mirrors Xcode's
/// Accounts pane, which shows who you're signed in as rather than just "credential stored".
/// `verify` defaults to `nil` — a future token slot with nothing to verify against just omits it
/// and keeps the plain "Saved."/"Token stored" behavior.
private struct KeychainTokenRow: View {
    /// The identity to display after a token verifies. `detail` is a secondary line (e.g. a
    /// GitHub display name, a Cloudflare account email) shown only when it differs from `label`.
    struct Identity: Equatable {
        let label: String
        let detail: String?
        let avatarURL: URL?
    }

    enum VerifyOutcome {
        /// `onSaved` runs only once the token is in the keychain, so a cached account (e.g.
        /// `AppSettings.gitHubAccount`) never describes a token that failed to save (#2439 review).
        case success(Identity, onSaved: () -> Void = {})
        /// `detail` is the provider's technical text (an HTTP status, #2473 review) for Show
        /// Details, `nil` when the message says everything.
        case failure(String, detail: String? = nil)
    }

    let title: String
    let read: () throws -> String?
    let write: (String) throws -> Void
    let clear: () throws -> Void
    /// A plain `String` failure message, not `Error` — the verify closures wrap already-classified
    /// provider errors (`GitHubTokenVerifyError.userMessage`, `TokenVerifyError.userMessage`, and
    /// their `technicalDetail`) that have nothing left to inspect, so there's no reason to make
    /// the row re-wrap a real `Error`.
    var verify: ((String) async -> VerifyOutcome)? = nil
    /// Reads back a previously verified identity (e.g. `AppSettings.shared.gitHubAccount`) so a
    /// stored token still shows "Signed in as …" on the next launch without re-verifying eagerly.
    var cachedIdentity: () -> Identity? = { nil }
    /// Called after a successful save or clear, for rows that show the same slot elsewhere.
    var onStoredChange: () -> Void = {}

    @State private var token: String = ""
    @State private var status: Status = .unknown
    @State private var savedMessage: String?
    @State private var isBusy = false

    private enum Status: Equatable {
        case unknown
        case present
        case connected(Identity)
        case absent
    }

    /// The last failed read, save, clear or verify (#2292): owner copy, with the keychain's raw
    /// status under Show Details. A verify failure is the provider's already-classified message,
    /// with its technical detail (such as an HTTP status) under Show Details. Kept apart from `status` (#2439 review): a failed save or clear leaves
    /// the stored token where it was, so the row stays in its stored state — Clear stays enabled
    /// and the prompt still says "(stored)" — while the note says what failed.
    @State private var failure: OwnerFacingCopy.Failure?

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 6) {
                if case .connected(let identity) = status {
                    connectedLabel(identity)
                }
                HStack(spacing: 8) {
                    SecureField("Token", text: $token, prompt: Text(promptText))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 240)
                        .disabled(isBusy)
                        .accessibilityLabel(title)
                        .accessibilityValue(failure?.summary ?? statusDescription)
                    Button("Save") { Task { await save() } }
                        .disabled(token.isEmpty || isBusy)
                    Button("Clear") { doClear() }
                        .disabled(!isStored || isBusy)
                }
                if isBusy {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else if let failure {
                    FailureNote(failure: failure)
                } else if let savedMessage {
                    Text(savedMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task { await refreshStatus() }
    }

    private var isStored: Bool {
        switch status {
        case .present, .connected: return true
        case .unknown, .absent: return false
        }
    }

    @ViewBuilder
    private func connectedLabel(_ identity: Identity) -> some View {
        HStack(spacing: 6) {
            if let avatarURL = identity.avatarURL {
                AsyncImage(url: avatarURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Circle().fill(Color.secondary.opacity(0.2))
                    }
                }
                .frame(width: 18, height: 18)
                .clipShape(Circle())
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Signed in as \(identity.label)")
                    .font(.caption)
                if let detail = identity.detail, detail != identity.label {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var promptText: String {
        switch status {
        case .present, .connected: return "•••••••• (stored)"
        case .absent:  return "Required"
        case .unknown: return ""
        }
    }

    /// Spoken status for VoiceOver — the redacted `SecureField` prompt isn't announced clearly.
    private var statusDescription: String {
        switch status {
        case .present:                  return "Token stored"
        case .connected(let identity):  return "Signed in as \(identity.label)"
        case .absent:                   return "No token stored"
        case .unknown:                  return "Checking…"
        }
    }

    private func refreshStatus() async {
        let stored: String?
        do {
            stored = try read()
        } catch {
            // Whether a token is stored is unknown, so the row stays `.unknown`.
            failure = SettingsFailure.readToken(error)
            return
        }
        guard let stored else {
            status = .absent
            return
        }
        if let cached = cachedIdentity() {
            status = .connected(cached)
            return
        }
        status = .present
        guard let verify else { return }
        // A token exists but nothing's cached yet — saved before this feature shipped, or via an
        // env-var override some callers use. Best-effort silent backfill: a failure here just
        // leaves the generic "stored" wording rather than surfacing a scary error for an ambient
        // background check the user didn't ask for.
        isBusy = true
        if case .success(let identity, let onSaved) = await verify(stored) {
            status = .connected(identity)
            onSaved() // the token is already in the keychain
        }
        isBusy = false
    }

    private func save() async {
        let candidate = token
        // Clear the last outcome first, so a stale "Saved." / "Cleared." can't hide a new failure
        // (#2439 review). A failed save leaves `status` as it was: the token saved before is
        // still in the keychain.
        savedMessage = nil
        failure = nil
        guard let verify else {
            do {
                try write(candidate)
                token = ""
                status = .present
                savedMessage = "Saved."
                onStoredChange()
            } catch {
                failure = SettingsFailure.saveToken(error)
            }
            return
        }
        isBusy = true
        let outcome = await verify(candidate)
        isBusy = false
        switch outcome {
        case .success(let identity, let onSaved):
            do {
                try write(candidate)
                token = ""
                status = .connected(identity)
                savedMessage = nil
                onStoredChange()
                onSaved()
            } catch {
                failure = SettingsFailure.saveToken(error)
            }
        case .failure(let message, let detail):
            failure = OwnerFacingCopy.Failure(summary: message, detail: detail)
        }
    }

    private func doClear() {
        savedMessage = nil
        failure = nil
        do {
            try clear()
            token = ""
            status = .absent
            savedMessage = "Cleared."
            onStoredChange()
        } catch {
            // The token is still stored, so `status` stays as it was and Clear stays enabled —
            // the copy's "Click Clear to try again." names a button the owner can click.
            failure = SettingsFailure.clearToken(error)
        }
    }
}

/// Reachability status + setup guidance for a user-launched Safari MCP bridge (#1910). Probes
/// `port` with `SafariMCPBridgeDetector` on appear and whenever the port changes; shows the two
/// Safari Technology Preview toggles and the exact bridge command only while unreachable, so a
/// working connection doesn't stay cluttered with setup instructions. The app never spawns the
/// bridge itself — this row can only observe, never fix, the connection.
private struct SafariMCPBridgeStatusRow: View {
    let port: Int

    @State private var status: Status = .checking

    private enum Status: Equatable {
        case checking
        case reachable(String)
        case unreachable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Connection") {
                HStack(spacing: 8) {
                    statusLabel
                    Button("Check Again") { Task { await check() } }
                        .disabled(status == .checking)
                }
            }
            .accessibilityIdentifier(AXID.settingsSafariMCPBridgeStatus)

            if case .unreachable = status {
                setupGuidance
            }

            Text("Safari MCP runs locally on this Mac. Once bridged, it can expose the active Safari tab's page content, screenshots, and console logs to whatever is listening on that port — only run the bridge command when you trust what's on the other end.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: port) { await check() }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch status {
        case .checking:
            ProgressView().controlSize(.small)
        case .reachable(let name):
            Label("Connected to \(name)", systemImage: "checkmark.circle.fill")
                .labelStyle(.status(.success))
                .font(.caption)
        case .unreachable:
            Label("Not reachable", systemImage: "xmark.circle")
                .foregroundStyle(.secondary)
                .font(.caption)
        }
    }

    @ViewBuilder
    private var setupGuidance: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Requires Safari Technology Preview with two settings enabled: Settings ▸ Advanced ▸ \u{201C}Show features for web developers\u{201D}, then Settings ▸ Developer ▸ \u{201C}Enable remote automation and external agents.\u{201D} Then run this in Terminal:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: "npx -y mcp-proxy --port \(port) -- safaridriver --mcp")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(6)
                .background(Color(NSColor.textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    private func check() async {
        status = .checking
        let probedPort = port
        let result = await SafariMCPBridgeDetector().checkReachability(port: probedPort)
        // Guard against both a torn-down `.task(id:)` (Task.isCancelled) and a stale in-flight
        // check from the manual "Check Again" button, whose bare `Task { await check() }` isn't
        // tied to `.task(id:)`'s cancellation — if the port field changed while this probe was
        // in flight, its result is for a port that's no longer current, so don't let it clobber
        // whatever the newer automatic check already wrote.
        guard !Task.isCancelled, probedPort == port else { return }
        switch result.state {
        case .reachable(let name): status = .reachable(name)
        case .unreachable: status = .unreachable
        }
    }
}

private struct FolderPickerRow: View {
    let label: String
    let placeholder: String
    @Binding var path: String
    let promptTitle: String

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 8) {
                Text(displayValue)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // The path is middle-truncated for layout; expose the full value to VoiceOver.
                    .accessibilityLabel(label)
                    .accessibilityValue(path.isEmpty ? "Default — \(placeholder)" : path)
                Button("Choose…") { chooseFolder() }
                    .accessibilityLabel("Choose \(label)")
                Button("Clear") { path = "" }
                    .disabled(path.isEmpty)
                    .accessibilityLabel("Clear \(label)")
            }
        }
    }

    private var displayValue: String {
        path.isEmpty ? placeholder : path
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = promptTitle
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if !path.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            path = url.path
        }
    }
}

#Preview {
    SettingsView()
}

/// Settings ▸ Hosting: who is signed in to GitHub through the Anglesite GitHub App
/// (#2310), with Sign Out. Hidden when there is no sign-in.
private struct GitHubSignInStatusRow: View {
    @State private var signedIn = GitHubSignInStatusRow.hasSignIn()
    @State private var confirmingSignOut = false
    @State private var signOutError: String?

    private static func hasSignIn() -> Bool {
        (try? KeychainStore().readGitHubOAuthCredential()) != nil
    }

    var body: some View {
        content
            // Settings can be open while the owner signs in from a Publish sheet.
            .onAppear { signedIn = Self.hasSignIn() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                signedIn = Self.hasSignIn()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                signedIn = Self.hasSignIn()
            }
    }

    @ViewBuilder
    private var content: some View {
        if signedIn {
            LabeledContent("GitHub") {
                HStack {
                    if let login = AppSettings.shared.gitHubAccount?.login {
                        Text("Signed in as \(login)")
                    } else {
                        Text("Signed in")
                    }
                    Button("Sign Out…") { confirmingSignOut = true }
                }
            }
            .alert("Sign out of GitHub?", isPresented: $confirmingSignOut) {
                Button("Sign Out", role: .destructive) { signOut() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Anglesite can't publish or back up your sites to GitHub until you sign in again. Your sites and their GitHub repositories don't change. To remove Anglesite's access on GitHub too, go to GitHub's Settings ▸ Applications.")
            }
            Text("While you're signed in, Anglesite uses the sign-in, not the personal access token below.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let signOutError {
                Text(signOutError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func signOut() {
        do {
            let keychain = KeychainStore()
            try keychain.clearGitHubOAuthCredential()
            if (try? keychain.readGitHubPersonalAccessToken()) == nil {
                AppSettings.shared.gitHubAccount = nil
            }
            signOutError = nil
        } catch {
            signOutError = String(localized: "Anglesite couldn't remove the GitHub sign-in from the Keychain. Try again.")
        }
        signedIn = Self.hasSignIn()
    }
}
