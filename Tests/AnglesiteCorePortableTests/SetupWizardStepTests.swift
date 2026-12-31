import Foundation
import Testing
@testable import AnglesiteCore

/// Which step the setup wizard shows, from the site's real state.
@Suite("Setup wizard steps") struct SetupWizardStepTests {
    private typealias Facts = SetupWizardStep.Facts

    private static let published = SiteSetupTasks.Facts(hasPublishedBefore: true)
    private static let withAddress = SiteSetupTasks.Facts(hasPublishedBefore: true, hostname: "example.com")

    @Test("a new site goes through the steps in order, and only email waits")
    func newSite() {
        var facts = Facts()
        #expect(SetupWizardStep.entries(for: facts).map(\.step) == [.cloudflare, .name, .license, .publish, .address, .email])
        #expect(SetupWizardStep.next(for: facts) == .cloudflare)
        facts.hasCloudflareAccess = true
        #expect(SetupWizardStep.next(for: facts) == .name)
        facts.answered = [.name]
        #expect(SetupWizardStep.next(for: facts) == .license)
        facts.hasChosenLicense = true
        #expect(SetupWizardStep.next(for: facts) == .publish)
        #expect(SetupWizardStep.email.state(for: facts) == .needsAddress)
        facts.tasks = Self.published
        #expect(SetupWizardStep.next(for: facts) == .address)
        facts.tasks = Self.withAddress
        #expect(SetupWizardStep.next(for: facts) == .email)
        facts.tasks.emailProvider = "fastmail"
        #expect(SetupWizardStep.next(for: facts) == nil, "email that is started is in the setup task list")
    }

    @Test("steps that are done already don't show")
    func doneSteps() {
        let facts = Facts(hasCloudflareAccess: true, hasChosenLicense: true, answered: [.name])
        #expect(SetupWizardStep.next(for: facts) == .publish)
        // A published site has a title that visitors know, so the wizard doesn't ask for one.
        #expect(SetupWizardStep.name.state(for: Facts(tasks: Self.published)) == .done)
    }

    @Test("the free address ends the wizard, and a later address brings email back")
    func freeAddress() {
        var facts = Facts(hasCloudflareAccess: true, hasChosenLicense: true, answered: [.address], tasks: Self.published)
        #expect(SetupWizardStep.address.state(for: facts) == .skipped)
        #expect(SetupWizardStep.next(for: facts) == nil)
        facts.tasks = Self.withAddress
        #expect(SetupWizardStep.address.state(for: facts) == .done)
        #expect(SetupWizardStep.next(for: facts) == .email)
        facts.answered.insert(.email)
        #expect(SetupWizardStep.email.state(for: facts) == .skipped)
        #expect(SetupWizardStep.next(for: facts) == nil)
    }

    @Test("answers survive in the settings file, and an unknown one doesn't break it")
    func answersInSettings() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("setup-wizard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SiteConfigStore(configDirectory: directory)
        try await store.update { @Sendable in $0.answeredSetupSteps = ["name", "from-a-newer-version"] }
        let settings = try await store.load()
        let facts = Facts(settings: settings, config: nil, hasCloudflareAccess: false, hasChosenLicense: false)
        #expect(facts.answered == [.name])
    }

    @Test("choosing a license keeps the rest of the policy")
    func chooseLicense() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("setup-wizard-license-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = LicensingStore(sourceDirectory: directory)
        let license = try #require(LicenseCatalog.entries.first?.ref)
        try store.save(LicensingPolicy(collections: [.blog: .license(license)]))

        try store.choose(nil)
        var policy = try store.load()
        #expect(policy.licenseChosen)
        #expect(policy.defaultLicense == nil)
        #expect(policy.collections[.blog] == .license(license))

        try store.choose(license)
        policy = try store.load()
        #expect(policy.defaultLicense == license)
    }
}
