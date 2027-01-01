import Foundation
import Observation
import AnglesiteCore

/// What ``SetupWizardModel`` needs from the window that shows the site. `SiteWindowModel` is the one
/// implementation in the app.
@MainActor
protocol SetupWizardHost: AnyObject {
    /// The site the window shows now.
    var site: SiteStore.Site? { get }
    /// Whether the site's text is kept in EmDash, which has its own setup.
    var isEmDashSite: Bool { get }
    /// Whether a publish can start now.
    var canRunDeploy: Bool { get }
    /// Whether a sheet is showing on the window. A second one can't show over it.
    var isSheetShowing: Bool { get }
    /// Whether a Cloudflare sign-in or token is stored. May ask for the Keychain password.
    func hasCloudflareAccess() -> Bool
    /// Renames the site. Returns the error when that failed.
    func saveWebsiteTitle(_ title: String) async -> (any Error)?
    /// Starts the window's own command for a step that isn't in the wizard's sheet.
    func start(_ handoff: SetupWizardModel.Handoff)
}

/// The setup wizard: one sheet that takes the owner from the first Publish Site to a site with an
/// address and email. `SetupWizardStep` decides which step comes next, from the site's real state.
///
/// Publish, Connect a Domain and Set Up Email keep their own windows and questions, so buying a
/// domain asks exactly as it does from the menu. The wizard closes for them and comes back after.
@MainActor
@Observable
final class SetupWizardModel {
    /// A step that the window does with a command of its own, after the wizard's sheet has closed.
    enum Handoff: Equatable {
        case publish, connectDomain, email
    }

    /// Set by the window as soon as both exist.
    @ObservationIgnored weak var host: (any SetupWizardHost)?
    /// Bound to the sheet.
    var isPresented = false
    private(set) var facts = SetupWizardStep.Facts()
    /// The step on screen, or `nil` for the last page, when nothing is left.
    private(set) var step: SetupWizardStep?
    /// A save is running, so the buttons wait.
    private(set) var isSaving = false
    private(set) var failure: OwnerFacingCopy.Failure?

    var title = ""
    var language = SiteLanguageAsset.Settings().lang
    var license = LicenseGateSheetView.Selection()
    let signIn: CloudflareSettingsSignInModel

    /// The window can show the sheet. Until then Publish Site asks with its own sheets, one by one.
    @ObservationIgnored private var isOnScreen = false
    /// What to start once the sheet has closed.
    @ObservationIgnored private var handoff: Handoff?
    /// The command after which the wizard comes back.
    @ObservationIgnored private(set) var returnsAfter: Handoff?
    @ObservationIgnored private var savedLanguage = ""

    /// - Parameter signIn: The Cloudflare sign-in. `nil` means the real one; optional rather than a
    ///   default value per #1990.
    init(signIn: CloudflareSettingsSignInModel? = nil) {
        self.signIn = signIn ?? CloudflareSettingsSignInModel(isInSettings: false)
    }

    // MARK: - Opening

    /// The window is on screen and can show the sheet from now on.
    func windowDidAppear() { isOnScreen = true }

    /// The window shows another site now, so what was started for the last one ends.
    func siteDidChange() {
        isPresented = false
        handoff = nil
        returnsAfter = nil
    }

    /// Publish Site, for a site that hasn't been online. Shows the wizard when something comes
    /// before the publish.
    ///
    /// - Returns: `false` when the publish can go on without the wizard.
    func opensBeforeFirstPublish() async -> Bool {
        guard isOnScreen else { return false }
        if isPresented { return true }
        guard await readFacts(), !facts.isPublished, let next = SetupWizardStep.next(for: facts), next != .publish
        else { return false }
        show()
        return true
    }

    /// Whether Publish Site may show the wizard, for a caller that can't wait for the site's files.
    var mayOpenBeforeFirstPublish: Bool { isOnScreen && host?.isEmDashSite == false }

    /// The way back from a step that ran outside the sheet.
    func open() async {
        // Asked last: a sheet that has just closed leaves the window a moment later.
        guard !isPresented, await readFacts(), host?.isSheetShowing == false else { return }
        show()
    }

    /// Continue Setup in the setup task list. Asks again about an address and email that the owner
    /// went on without: that is what the list still shows as not started.
    func continueSetup() async {
        guard let host, let site = host.site, !isPresented else { return }
        // Asking again is only a convenience, so a file that can't be written doesn't stop the wizard.
        try? await SiteConfigStore(configDirectory: site.configDirectory).update { @Sendable in
            $0.answeredSetupSteps?.subtract([SetupWizardStep.address.rawValue, SetupWizardStep.email.rawValue])
        }
        await open()
    }

    private func show() {
        failure = nil
        step = SetupWizardStep.next(for: facts)
        isPresented = true
    }

    /// Reads the site's state. The files can be in iCloud Drive and not on this Mac yet, so they are
    /// read off the main actor.
    ///
    /// - Returns: `false` when the wizard isn't for this site: no site, EmDash, or a host other than
    ///   Cloudflare.
    private func readFacts() async -> Bool {
        guard let host, let site = host.site, !host.isEmDashSite else { return false }
        let source = site.sourceDirectory
        let settings = try? await SiteConfigStore(configDirectory: site.configDirectory).load()
        let (config, policy, language) = await Task.detached(priority: .userInitiated) {
            (try? DomainConfigStore(sourceDirectory: source).load(),
             try? LicensingStore(sourceDirectory: source).load(),
             (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: source)).map { SiteLanguageAsset.parseSettings(from: $0).lang })
        }.value
        guard host.site?.id == site.id,
              DeployTargetSelection.canonicalID(forDeclared: config?.deployTarget) == CloudflareDeployTarget.id
        else { return false }
        facts = SetupWizardStep.Facts(
            settings: settings, config: config,
            hasCloudflareAccess: host.hasCloudflareAccess(), hasChosenLicense: policy?.licenseChosen ?? false)
        if step != .name || !isPresented {
            title = site.name
            savedLanguage = language ?? SiteLanguageAsset.Settings().lang
            self.language = savedLanguage
        }
        if step != .license || !isPresented {
            license = LicenseGateSheetView.Selection(existing: policy?.defaultLicense)
        }
        return true
    }

    /// Goes to the next step that has something to do.
    private func goOn() async {
        guard await readFacts() else {
            isPresented = false
            return
        }
        failure = nil
        step = SetupWizardStep.next(for: facts)
    }

    // MARK: - The steps in the sheet

    /// Signs in, and goes on when that worked. The sign-in view shows anything else.
    func beginSignIn() {
        guard signIn.task == nil else { return }
        signIn.present(replacingSignIn: false)
        signIn.begin()
        let running = signIn.task
        Task {
            await running?.value
            if signIn.hasSignedIn { await goOn() }
        }
    }

    /// The Cancel button beside the sign-in: ends one that is running, and otherwise closes the wizard.
    func cancelSignIn() {
        guard signIn.task != nil else {
            isPresented = false
            return
        }
        signIn.cancel()
    }

    var canSaveName: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Saves the title and the language, and doesn't ask for them again.
    func saveName() async {
        guard canSaveName else { return }
        await save { host, site in
            if title != site.name, let error = await host.saveWebsiteTitle(title) {
                throw error
            }
            if language != savedLanguage {
                let settings = SiteLanguageAsset.Settings(lang: language)
                let source = site.sourceDirectory
                try await Task.detached(priority: .userInitiated) {
                    try SiteLanguageAsset.install(settings, siteDirectory: source)
                }.value
                await SettingsCommitter.run(
                    [WebsiteAnalyticsAsset.configRelativePath], in: source,
                    message: "anglesite: update website language")
                savedLanguage = language
            }
            try await answer(.name, for: site)
        } failure: { error in
            OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save these settings."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Saves the license choice.
    func saveLicense() async {
        guard license.isContinueEnabled else { return }
        let choice = license.resolvedLicense()
        await save { _, site in
            try LicensingStore(sourceDirectory: site.sourceDirectory).choose(choice)
        } failure: { LicenseGateSheetView.saveFailure($0) }
    }

    /// Goes on without the step on screen. The setup task list keeps it.
    func skip() async {
        guard let step else { return }
        await save { _, site in
            try await answer(step, for: site)
        } failure: { error in
            OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your answer."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    private func save(
        _ work: @MainActor (any SetupWizardHost, SiteStore.Site) async throws -> Void,
        failure words: (any Error) -> OwnerFacingCopy.Failure
    ) async {
        guard !isSaving, let host, let site = host.site else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await work(host, site)
            await goOn()
        } catch {
            await LogCenter.shared.append(
                source: "setup-wizard:\(site.id)", stream: .stderr,
                text: "Saving a setup step failed: \(OwnerPhrasing.technicalDetail(for: error))")
            failure = words(error)
        }
    }

    private func answer(_ step: SetupWizardStep, for site: SiteStore.Site) async throws {
        let answered = step.rawValue
        try await SiteConfigStore(configDirectory: site.configDirectory).update { @Sendable in
            $0.answeredSetupSteps = ($0.answeredSetupSteps ?? []).union([answered])
        }
    }

    // MARK: - The steps outside the sheet

    /// Closes the wizard and starts the window's command. A sheet can't show over this one, so the
    /// command waits for ``sheetDidClose()``.
    func handOff(to handoff: Handoff) {
        self.handoff = handoff
        // After the last publish nothing is left to come back for.
        returnsAfter = handoff == .publish && step == nil ? nil : handoff
        isPresented = false
    }

    /// The sheet has closed, by a button or any other way.
    func sheetDidClose() {
        signIn.cancel()
        guard let handoff else { return }
        self.handoff = nil
        host?.start(handoff)
    }

    /// A command that the wizard may have started has ended. Comes back at the next step.
    func didFinish(_ handoff: Handoff) async {
        guard returnsAfter == handoff else { return }
        returnsAfter = nil
        await open()
    }
}
