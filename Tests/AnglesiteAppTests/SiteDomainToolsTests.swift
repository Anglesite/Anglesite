import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// Never reached: a scan stops at the token, which these tests don't have.
private struct NoScanner: AgentReadinessScanning {
    func submitAgentReadinessScan(url: URL, apiToken: String) async throws -> UUID { throw CancellationError() }
    func agentReadinessResult(scanID: UUID, apiToken: String) async throws -> AgentReadinessReport? { nil }
}

/// What `SiteDomainTools` decides for the commands it owns, with no window behind it. The commands'
/// own work is covered by the tests of each command's model.
@Suite("Setting up an open site's address", .timeLimit(.minutes(1)))
@MainActor
struct SiteDomainToolsTests {
    private func withSite(
        isValid: Bool = true, _ body: @MainActor (SiteDomainTools, SiteStore.Site) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("site-domain-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("News.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "News")
        let site = SiteStore.Site(
            id: "news", name: "News", packageURL: packageURL, isValid: isValid, missingSentinels: [])
        let tools = SiteDomainTools()
        tools.openSite = { site }
        tools.configure(site: CurrentSite(site))
        try body(tools, site)
    }

    /// The commands that need a site whose files are all there.
    private func cloudflareCommands(_ tools: SiteDomainTools) -> [Bool] {
        [
            tools.canRunHarden, tools.canRunAISearch, tools.canRunDomainConfigAudit,
            tools.canRunAgentReadiness, tools.canRunOnionRouting,
        ]
    }

    @Test("nothing can start before the window has a site")
    func noSite() {
        let tools = SiteDomainTools()

        #expect(cloudflareCommands(tools).allSatisfy { !$0 })
        #expect(!tools.canOpenDomain)
        #expect(!tools.canOpenEmailSetup)

        tools.presentEmailSetup()
        #expect(tools.emailSetupModel == nil)
    }

    @Test("a site with missing files can still set up its address and email, and nothing else")
    func invalidSite() throws {
        try withSite(isValid: false) { tools, _ in
            #expect(tools.canOpenDomain)
            #expect(tools.canOpenEmailSetup)
            #expect(cloudflareCommands(tools).allSatisfy { !$0 })
        }
        try withSite { tools, _ in
            #expect(cloudflareCommands(tools).allSatisfy { $0 })
        }
    }

    @Test("a command that runs can't start again, and doesn't hold up the others")
    func runningCommand() throws {
        try withSite { tools, site in
            try "SITE_URL=https://example.com\n".write(
                to: site.sourceDirectory.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
            tools.agentReadiness = AgentReadinessModel(scanner: NoScanner(), tokenSource: { nil })
            tools.configure(site: CurrentSite(site))

            tools.agentReadiness.runScan()
            #expect(!tools.canRunAgentReadiness)
            #expect(tools.canRunHarden)
            #expect(tools.canOpenDomain)

            tools.agentReadiness.dismissSheet()
            #expect(tools.canRunAgentReadiness)
        }
    }

    @Test("Email Setup starts with the site's own address, and a second press keeps what the owner typed")
    func emailSetupPrefill() throws {
        try withSite { tools, site in
            var config = DomainConfig()
            config.domain = DomainConfig.Domain(hostname: "example.com")
            try DomainConfigStore(sourceDirectory: site.sourceDirectory).save(config)

            tools.presentEmailSetup()
            let wizard = try #require(tools.emailSetupModel)
            #expect(wizard.domain == "example.com")

            wizard.domain = "other.example"
            tools.presentEmailSetup()
            #expect(tools.emailSetupModel === wizard)
        }
    }

    @Test("Set Up Email in the Domain sheet opens the wizard once that sheet has closed")
    func domainToEmail() throws {
        try withSite { tools, _ in
            tools.domainSheetDidClose()
            #expect(tools.emailSetupModel == nil)

            tools.domain.openEmailSetup()
            #expect(tools.emailSetupModel == nil)
            tools.domainSheetDidClose()
            #expect(tools.emailSetupModel != nil)

            // Closing the Domain sheet again later doesn't bring the wizard back.
            tools.emailSetupModel = nil
            tools.domainSheetDidClose()
            #expect(tools.emailSetupModel == nil)
        }
    }

    @Test("Buy a Domain in the Connect a Domain sheet opens its own sheet once that one has closed")
    func connectToBuy() throws {
        try withSite { tools, _ in
            tools.connectDomainSheetDidClose()
            #expect(!tools.buyDomain.sheetPresented)

            tools.connectDomain.chooseBuy()
            #expect(!tools.buyDomain.sheetPresented)
            tools.connectDomainSheetDidClose()
            #expect(tools.buyDomain.sheetPresented)

            tools.buyDomain.dismissSheet()
            tools.connectDomainSheetDidClose()
            #expect(!tools.buyDomain.sheetPresented)
        }
    }
}
