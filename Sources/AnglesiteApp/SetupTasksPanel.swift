import AppKit
import SwiftUI
import AnglesiteCore

/// The setup task list (#2312), in the site window's trailing panel (View ▸ Show Setup Tasks,
/// ⌥⌘K): Hosting, Address and Email, each with its status, a hint about what it does for the
/// owner, and a button that opens the sheet that already does the work. The tasks can be done in any
/// order, over days, and finished ones can be opened again. Continue Setup opens the setup wizard,
/// which leads through what is left.
///
/// The statuses come from `SiteSetupTasks` (`AnglesiteCore`), read from the site's real state —
/// the last publish, the chosen address, the email records Anglesite added. This view only puts
/// them into words and reloads them when that state may have changed.
struct SetupTasksPanel: View {
    let model: SiteWindowModel

    @State private var facts = SiteSetupTasks.Facts()

    /// Changes whenever a sheet that can change a task's status opens or closes, or a publish
    /// starts or ends, so the list reloads then.
    private var reloadKey: [Bool] {
        [
            model.deploy.isChangingLiveSite,
            model.domainTools.domain.isRunning,
            model.domainTools.domain.sheetPresented,
            model.domainTools.connectDomain.sheetPresented,
            model.domainTools.emailSetupModel == nil,
            model.setupWizard.isPresented,
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set Up Your Website")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("Do these in any order. Anglesite checks each one for you.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if offersWizard {
                    Button("Continue Setup…") { Task { await model.setupWizard.continueSetup() } }
                        .accessibilityHint("Leads you through the steps that are left, one at a time")
                }
                ForEach(SiteSetupTasks.statuses(facts: facts)) { entry in
                    row(entry.task, entry.status)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: reloadKey) { await reload() }
        // Changes made outside this window (another window's sheet, a background publish).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    /// The wizard has something to show: a task that hasn't started, on a site that it can set up.
    private var offersWizard: Bool {
        guard model.site?.isValid == true, !model.isEmDashSite, !facts.isPublishing else { return false }
        return SiteSetupTasks.statuses(facts: facts).contains { $0.status == .notStarted }
    }

    // MARK: - Row

    private func row(_ task: SiteSetupTasks.Task, _ status: SiteSetupTasks.Status) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.name(task)).font(.body.weight(.semibold))
                    Text(Self.hint(task)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                statusBadge(status)
            }
            // VoiceOver reads the task as one element: name, status, hint, then the reason.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(Self.name(task)))
            .accessibilityValue(Text(Self.statusWord(status)))
            .accessibilityHint(Text(Self.hint(task)))

            if let reason = Self.reason(status) {
                Text(reason)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action(task, status)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The status as a word and a symbol, never color alone.
    private func statusBadge(_ status: SiteSetupTasks.Status) -> some View {
        Label(Self.statusWord(status), systemImage: Self.symbol(status))
            .font(.caption.weight(.medium))
            .foregroundStyle(Self.tint(status))
            .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private func action(_ task: SiteSetupTasks.Task, _ status: SiteSetupTasks.Status) -> some View {
        switch (task, status) {
        case (_, .cannotStart), (.hosting, .inProgress(.publishing)):
            EmptyView()
        case (.hosting, .done):
            Button("Publish Again…") { model.publishing.deploySite() }
                .disabled(!model.canRunDeploy)
        case (.hosting, _):
            Button("Publish Site…") { model.publishing.deploySite() }
                .disabled(!model.canRunDeploy)
        case (.address, .notStarted):
            Button("Connect a Domain…") { model.domainTools.connectDomain.openSheet() }
                .disabled(model.site == nil)
        case (.address, .done):
            Button("Change Address…") { model.domainTools.domain.openSheet() }
                .disabled(!model.domainTools.canOpenDomain)
        case (.address, _):
            Button("Finish Address Setup…") { model.domainTools.domain.openSheet() }
                .disabled(!model.domainTools.canOpenDomain)
        case (.email, .notStarted):
            Button("Set Up Email…") { model.domainTools.presentEmailSetup() }
                .disabled(!model.domainTools.canOpenEmailSetup)
        case (.email, .done):
            Button("Change Email…") { model.domainTools.presentEmailSetup() }
                .disabled(!model.domainTools.canOpenEmailSetup)
        case (.email, _):
            Button("Finish Email Setup…") { model.domainTools.presentEmailSetup() }
                .disabled(!model.domainTools.canOpenEmailSetup)
        }
    }

    // MARK: - State

    /// Reads the two stores off the main actor: the package is in iCloud Drive by default (#865),
    /// and a file that isn't downloaded yet can block a read.
    private func reload() async {
        guard let site = model.site else {
            facts = SiteSetupTasks.Facts()
            return
        }
        let sourceDirectory = site.sourceDirectory
        let isPublishing = model.deploy.isChangingLiveSite
        // `SiteConfigStore` is an actor, so its load already runs off the main actor.
        let settings = try? await SiteConfigStore(configDirectory: site.configDirectory).load()
        let config = await Task.detached { try? DomainConfigStore(sourceDirectory: sourceDirectory).load() }.value
        guard !Task.isCancelled else { return }
        facts = SiteSetupTasks.Facts(settings: settings, config: config, isPublishing: isPublishing)
    }

    // MARK: - Words

    static func name(_ task: SiteSetupTasks.Task) -> String {
        switch task {
        case .hosting: return String(localized: "Hosting")
        case .address: return String(localized: "Address")
        case .email: return String(localized: "Email")
        }
    }

    /// What the task does for the owner, not what it is technically.
    static func hint(_ task: SiteSetupTasks.Task) -> String {
        switch task {
        case .hosting: return String(localized: "Puts your website online")
        case .address: return String(localized: "Lets people find you at your own name")
        case .email: return String(localized: "Keeps your email working at your own name")
        }
    }

    static func statusWord(_ status: SiteSetupTasks.Status) -> String {
        switch status {
        case .done: return String(localized: "Done")
        case .inProgress: return String(localized: "In progress")
        case .notStarted: return String(localized: "Not started")
        case .cannotStart: return String(localized: "Can't start yet")
        }
    }

    static func reason(_ status: SiteSetupTasks.Status) -> String? {
        switch status {
        case .done, .notStarted:
            return nil
        case .inProgress(.publishing):
            return String(localized: "Publishing now…")
        case .inProgress(.addressNotLiveYet):
            return String(localized: "Your address is chosen, but your website isn't live there yet.")
        case .inProgress(.emailMailboxNotConfirmed):
            return String(localized: "Open the link in Cloudflare's email, then open Email Setup to finish.")
        case .inProgress(.emailRecordsMissing):
            return String(localized: "Some email settings weren't added. Open Email Setup to add them again.")
        case .inProgress(.emailSignatureMissing):
            return String(localized: "One more setting from your email provider keeps your email out of spam folders.")
        case .cannotStart(.needsAddress):
            return String(localized: "Needs an address first.")
        }
    }

    private static func symbol(_ status: SiteSetupTasks.Status) -> String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .inProgress: return "circle.lefthalf.filled"
        case .notStarted: return "circle"
        case .cannotStart: return "lock"
        }
    }

    private static func tint(_ status: SiteSetupTasks.Status) -> Color {
        switch status {
        case .done: return .green
        case .inProgress: return .orange
        case .notStarted, .cannotStart: return .secondary
        }
    }
}
