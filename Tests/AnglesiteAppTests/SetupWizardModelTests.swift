import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// A window that shows one site and records what the setup wizard asks it to start.
@MainActor
final class FakeSetupWizardWindow: SetupWizardHost {
    var site: SiteStore.Site?
    var isEmDashSite = false
    var canRunDeploy = true
    var isSheetShowing = false
    var isSignedIn = false
    var titleError: (any Error)?
    private(set) var titles: [String] = []
    private(set) var started: [SetupWizardModel.Handoff] = []

    init(site: SiteStore.Site?) { self.site = site }

    func hasCloudflareAccess() -> Bool { isSignedIn }
    func saveWebsiteTitle(_ title: String) async -> (any Error)? {
        if let titleError { return titleError }
        titles.append(title)
        return nil
    }
    func start(_ handoff: SetupWizardModel.Handoff) { started.append(handoff) }
}

/// The setup wizard, with a site on disk and no window. `SetupWizardStepTests` covers which step
/// comes next. `.timeLimit`: see #1349.
@Suite("Setup wizard", .timeLimit(.minutes(1)))
@MainActor
struct SetupWizardModelTests {
    private struct Failure: Error {}

    private func withWizard(
        _ body: @MainActor (SetupWizardModel, FakeSetupWizardWindow, SiteStore.Site) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("setup-wizard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("News.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "News")
        let site = SiteStore.Site(
            id: "news", name: "News", packageURL: packageURL, isValid: true, missingSentinels: [])
        let window = FakeSetupWizardWindow(site: site)
        let wizard = SetupWizardModel(signIn: CloudflareSettingsSignInModel(isInSettings: false, signIn: { _ in
            window.isSignedIn = true
            return .signedIn
        }))
        wizard.host = window
        wizard.windowDidAppear()
        try await body(wizard, window, site)
    }

    private func setHostname(_ hostname: String, in site: SiteStore.Site) throws {
        let store = DomainConfigStore(sourceDirectory: site.sourceDirectory)
        var config = (try? store.load()) ?? DomainConfig()
        config.domain = DomainConfig.Domain(hostname: hostname)
        try store.save(config)
    }

    private func recordPublish(of site: SiteStore.Site) async throws {
        let published = SiteSettings.LastPublished(url: URL(string: "https://news.someone.workers.dev/")!, date: .now)
        try await SiteConfigStore(configDirectory: site.configDirectory).update { @Sendable in
            $0.workerDeployed = true
            $0.lastPublished = published
        }
    }

    @Test("a new site goes from the sign-in to the publish in the sheet")
    func stepsBeforeThePublish() async throws {
        try await withWizard { wizard, window, site in
            #expect(await wizard.opensBeforeFirstPublish())
            #expect(wizard.isPresented)
            #expect(wizard.step == .cloudflare)

            wizard.beginSignIn()
            try await waitUntil("the title step") { wizard.step == .name }
            #expect(wizard.title == "News")

            wizard.title = "  "
            #expect(!wizard.canSaveName)
            wizard.title = "Daily News"
            wizard.language = "fr"
            await wizard.saveName()
            #expect(window.titles == ["Daily News"])
            let config = try WebsiteAnalyticsAsset.loadConfig(siteDirectory: site.sourceDirectory)
            #expect(SiteLanguageAsset.parseSettings(from: config).lang == "fr")
            #expect(wizard.step == .license)

            wizard.license.choice = .custom
            wizard.license.customURL = "javascript:alert(1)"
            await wizard.saveLicense()
            #expect(wizard.failure != nil)
            #expect(wizard.step == .license)
            wizard.license.choice = .allRightsReserved
            await wizard.saveLicense()
            #expect(wizard.failure == nil)
            #expect(wizard.step == .publish)

            #expect(await wizard.opensBeforeFirstPublish(), "it is on screen already")
            #expect(window.started.isEmpty)
        }
    }

    @Test("a title that can't be saved keeps the step, with the reason")
    func titleFails() async throws {
        try await withWizard { wizard, window, _ in
            window.isSignedIn = true
            #expect(await wizard.opensBeforeFirstPublish())
            window.titleError = Failure()
            wizard.title = "Daily News"
            await wizard.saveName()
            #expect(wizard.step == .name)
            #expect(wizard.failure != nil)
            #expect(wizard.title == "Daily News")
        }
    }

    @Test("the publish runs after the sheet has closed, and the wizard comes back for the address and email")
    func publishAddressEmail() async throws {
        try await withWizard { wizard, window, site in
            window.isSignedIn = true
            await wizard.open()
            wizard.handOff(to: .publish)
            #expect(!wizard.isPresented)
            #expect(window.started.isEmpty, "a sheet can't show over this one")
            wizard.sheetDidClose()
            #expect(window.started == [.publish])

            await wizard.didFinish(.email)
            #expect(!wizard.isPresented, "the wizard didn't start that one")
            try await recordPublish(of: site)
            try LicensingStore(sourceDirectory: site.sourceDirectory).choose(nil)
            await wizard.didFinish(.publish)
            #expect(wizard.isPresented)
            #expect(wizard.step == .address)

            wizard.handOff(to: .connectDomain)
            wizard.sheetDidClose()
            try setHostname("example.com", in: site)
            await wizard.didFinish(.connectDomain)
            #expect(wizard.step == .email)

            await wizard.skip()
            #expect(wizard.step == nil)
            #expect(SetupWizardStep.email.state(for: wizard.facts) == .skipped)

            // The last publish puts the site at its address. Nothing is left to come back for.
            wizard.handOff(to: .publish)
            wizard.sheetDidClose()
            #expect(window.started == [.publish, .connectDomain, .publish])
            await wizard.didFinish(.publish)
            #expect(!wizard.isPresented)
        }
    }

    @Test("Continue Setup asks again about what the owner went on without")
    func continueSetup() async throws {
        try await withWizard { wizard, window, site in
            window.isSignedIn = true
            try await recordPublish(of: site)
            try LicensingStore(sourceDirectory: site.sourceDirectory).choose(nil)
            try await SiteConfigStore(configDirectory: site.configDirectory).update { @Sendable in
                $0.answeredSetupSteps = ["name", "address"]
            }
            await wizard.open()
            #expect(wizard.step == nil)
            wizard.isPresented = false

            await wizard.continueSetup()
            #expect(wizard.isPresented)
            #expect(wizard.step == .address)
            #expect(wizard.facts.answered == [.name])
        }
    }

    @Test("a later publish doesn't open the wizard, and neither does closing it")
    func laterPublishes() async throws {
        try await withWizard { wizard, window, site in
            #expect(await wizard.opensBeforeFirstPublish())
            wizard.cancelSignIn()
            wizard.sheetDidClose()
            #expect(!wizard.isPresented)
            #expect(window.started.isEmpty)

            try await recordPublish(of: site)
            #expect(!(await wizard.opensBeforeFirstPublish()))
            #expect(!wizard.isPresented)
        }
    }

    @Test("the wizard leaves EmDash sites, other hosts and a window with a sheet alone")
    func notForThisSite() async throws {
        try await withWizard { wizard, window, site in
            window.isEmDashSite = true
            #expect(!(await wizard.opensBeforeFirstPublish()))
            window.isEmDashSite = false

            window.isSheetShowing = true
            await wizard.open()
            #expect(!wizard.isPresented)
            window.isSheetShowing = false

            var config = DomainConfig()
            config.deployTarget = GitHubPagesDeployTarget.id
            try DomainConfigStore(sourceDirectory: site.sourceDirectory).save(config)
            #expect(!(await wizard.opensBeforeFirstPublish()))
        }
    }

    @Test("every language in the list has a name, and an unusual one stays")
    func languages() {
        let english = Locale(identifier: "en_US")
        let choices = SetupLanguages.choices(including: "gsw-CH", locale: english)
        #expect(choices.count == SetupLanguages.common.count + 1)
        #expect(choices.allSatisfy { !$0.name.isEmpty })
        #expect(choices.first { $0.id == "fr" }?.name == "French")
        #expect(SetupLanguages.choices(including: "fr", locale: english).count == SetupLanguages.common.count)
    }
}
