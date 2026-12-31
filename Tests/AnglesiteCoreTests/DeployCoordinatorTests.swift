import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

/// Tests the deploy-orchestration business logic extracted from `DeployModel.runDeploy` (#825):
/// worker-activation planning, worker-name resolution precedence, provisioned-resource
/// persistence, and post-deploy webmention/POSSE sequencing — none of it previously had coverage
/// because it was trapped inside an app-target `@MainActor` view model that only a hosted
/// `xcodebuild test` can exercise, and that doesn't run on CI (see this repo's CLAUDE.md build
/// notes). Mirrors `TokenOnboardingTests`'s approach of driving the extracted type directly.
@Suite("DeployCoordinator")
struct DeployCoordinatorTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func descriptor(
        id: String, group: String = "social", binding: WorkerDescriptor.Binding
    ) -> WorkerDescriptor {
        WorkerDescriptor(
            id: id, displayName: id, description: "d", group: group, binding: binding,
            resources: .init(needsD1: false, needsKV: false, needsR2: false)
        )
    }

    // MARK: - planWorkerActivation

    @Test("a headless/unpopulated content graph contributes no component-tied workers, but settings-activated ones still apply")
    func planWorkerActivationWithoutPopulatedGraph() async throws {
        let catalog = [
            descriptor(id: "webmention", binding: .componentTied(componentIDs: ["webmention-form"])),
            descriptor(id: "indieauth", binding: .settingsActivated)
        ]
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"])
        let dir = try temporaryDirectory()
        let contentGraph = SiteContentGraph()

        let plan = await DeployCoordinator.planWorkerActivation(
            siteID: "site-1", siteDirectory: dir, settings: settings, catalog: catalog, contentGraph: contentGraph
        )

        #expect(plan.effectiveActiveIDs == ["indieauth"])
        #expect(plan.workers.map(\.id) == ["indieauth"])
        #expect(plan.unresolvedIDs.isEmpty)
    }

    @Test("a populated content graph activates a component-tied worker whose component a page imports")
    func planWorkerActivationWithPopulatedGraph() async throws {
        // `SiteGraphExplorer.build` ids a discovered component file as "<siteID>:file:<relative
        // path>" (see its `kind(for:)`/`resolveImport` — anything under `src/components/` is a
        // `.component` node) — the catalog's componentIDs must match that scheme exactly.
        let componentID = "site-1:file:src/components/webmention-form.astro"
        let catalog = [descriptor(id: "webmention", binding: .componentTied(componentIDs: [componentID]))]
        let dir = try temporaryDirectory()
        let contentGraph = SiteContentGraph()
        let page = SiteContentGraph.Page(
            id: "site-1:page:/", siteID: "site-1", route: "/",
            filePath: "src/pages/index.astro", title: "Home", lastModified: .now
        )
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("src/pages"), withIntermediateDirectories: true)
        try "import WebmentionForm from '../components/webmention-form.astro';\n".write(
            to: dir.appendingPathComponent("src/pages/index.astro"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("src/components"), withIntermediateDirectories: true)
        try "<div></div>\n".write(
            to: dir.appendingPathComponent("src/components/webmention-form.astro"), atomically: true, encoding: .utf8)
        await contentGraph.load(siteID: "site-1", pages: [page], posts: [], images: [])

        let plan = await DeployCoordinator.planWorkerActivation(
            siteID: "site-1", siteDirectory: dir, settings: SiteSettings(), catalog: catalog, contentGraph: contentGraph
        )

        #expect(plan.effectiveActiveIDs == ["webmention"])
    }

    @Test("an active id with no catalog entry resolves to an empty workers list and is reported as unresolved")
    func planWorkerActivationReportsUnresolvedIDs() async throws {
        // Empty catalog: `WorkerActivation.effectiveActiveIDs` trusts `activeWorkerIDs` verbatim
        // in this case (no successful fetch/cache — see its doc comment), so the id is still
        // "active" but has nothing to resolve a `WorkerDescriptor` against.
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"])
        let dir = try temporaryDirectory()
        let contentGraph = SiteContentGraph()

        let plan = await DeployCoordinator.planWorkerActivation(
            siteID: "site-1", siteDirectory: dir, settings: settings, catalog: [], contentGraph: contentGraph
        )

        #expect(plan.effectiveActiveIDs == ["indieauth"])
        #expect(plan.workers.isEmpty)
        #expect(plan.unresolvedIDs == ["indieauth"])
    }

    @Test("removedIDs reports the last-deployed baseline minus the new effective set")
    func planWorkerActivationComputesRemovedIDs() async throws {
        let catalog = [descriptor(id: "indieauth", binding: .settingsActivated)]
        let settings = SiteSettings(activeWorkerIDs: [], lastDeployedWorkerIDs: ["indieauth", "websub"])
        let dir = try temporaryDirectory()
        let contentGraph = SiteContentGraph()

        let plan = await DeployCoordinator.planWorkerActivation(
            siteID: "site-1", siteDirectory: dir, settings: settings, catalog: catalog, contentGraph: contentGraph
        )

        #expect(plan.effectiveActiveIDs.isEmpty)
        #expect(plan.removedIDs == ["indieauth", "websub"])
    }

    // MARK: - resolveWorkerSiteName

    @Test("an established CF_PROJECT_NAME wins over the siteName/siteID derivation")
    func resolveWorkerSiteNamePrefersEstablishedName() throws {
        let dir = try temporaryDirectory()
        try "CF_PROJECT_NAME=already-taken-name\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        let name = DeployCoordinator.resolveWorkerSiteName(siteDirectory: dir, siteID: "site-1", siteName: "My Cool Site")

        #expect(name == "already-taken-name")
    }

    @Test("with no established name, the site's display name is derived into a slug")
    func resolveWorkerSiteNameDerivesFromSiteName() throws {
        let dir = try temporaryDirectory()

        let name = DeployCoordinator.resolveWorkerSiteName(siteDirectory: dir, siteID: "site-1", siteName: "My Cool Site")

        #expect(name == SiteSlug.derive(from: "My Cool Site"))
    }

    @Test("with no established name and no siteName, the siteID is derived into a slug")
    func resolveWorkerSiteNameFallsBackToSiteID() throws {
        let dir = try temporaryDirectory()

        let name = DeployCoordinator.resolveWorkerSiteName(siteDirectory: dir, siteID: "site-1", siteName: nil)

        #expect(name == SiteSlug.derive(from: "site-1"))
    }

    @Test("a stock UUID siteID falls back to the shared WorkerSiteName derivation, not the raw id (#1750)")
    func resolveWorkerSiteNameDerivesUUIDSiteID() throws {
        let dir = try temporaryDirectory()
        let siteID = "F0EF6A17-9948-4157-98CE-A6D8234BA0AF"

        let name = DeployCoordinator.resolveWorkerSiteName(siteDirectory: dir, siteID: siteID, siteName: nil)

        #expect(name == WorkerSiteName.derive(from: siteID))
        #expect(name == "f0ef6a17-9948-4157-98ce-a6d8234ba0af")
        #expect(WorkerSiteName.isValidWorkerName(name))
    }

    @Test("an over-long display name is derived through the shared length budget")
    func resolveWorkerSiteNameCapsLength() throws {
        let dir = try temporaryDirectory()
        let longName = String(repeating: "Very Long Site Name ", count: 10)

        let name = DeployCoordinator.resolveWorkerSiteName(siteDirectory: dir, siteID: "site-1", siteName: longName)

        #expect(name == WorkerSiteName.derive(from: longName))
        #expect(name.count <= WorkerSiteName.maxLength)
    }

    // MARK: - resolveIsHostedCommunity (#907)

    @Test("resolveIsHostedCommunity reads SITE_TYPE=community from .site-config")
    func resolveIsHostedCommunityReadsSiteType() throws {
        let dir = try temporaryDirectory()
        try "SITE_TYPE=community\n".write(to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        #expect(DeployCoordinator.resolveIsHostedCommunity(siteDirectory: dir))
    }

    @Test("resolveIsHostedCommunity is false for every other site kind, including no .site-config at all")
    func resolveIsHostedCommunityFalseOtherwise() throws {
        let dir = try temporaryDirectory()
        #expect(!DeployCoordinator.resolveIsHostedCommunity(siteDirectory: dir))
        try "SITE_TYPE=business\n".write(to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        #expect(!DeployCoordinator.resolveIsHostedCommunity(siteDirectory: dir))
    }

    // MARK: - resolveRunningExperiments (#1515)

    @Test("resolveRunningExperiments returns only status == running entries")
    func resolveRunningExperimentsFiltersStatus() throws {
        let dir = try temporaryDirectory()
        let store = DomainConfigStore(sourceDirectory: dir)
        try store.save(DomainConfig(experiments: .init(active: [
            .init(
                id: "draft-one", name: "Draft", page: "/about",
                variant: .init(id: "b", name: "B", page: "/x/draft-one/b/"),
                split: 0.5, goal: .init(kind: "pageview", path: "/thanks/"), status: "draft"
            ),
            .init(
                id: "homepage-hero", name: "Homepage headline", page: "/",
                variant: .init(id: "b", name: "Fresh eggs headline", page: "/x/homepage-hero/b/"),
                split: 0.5, goal: .init(kind: "pageview", path: "/contact/thanks/"), status: "running"
            ),
        ])))
        let result = DeployCoordinator.resolveRunningExperiments(sourceDirectory: dir)
        #expect(result.map(\.id) == ["homepage-hero"])
    }

    @Test("resolveRunningExperiments is empty with no anglesite.json at all")
    func resolveRunningExperimentsEmptyByDefault() throws {
        let dir = try temporaryDirectory()
        #expect(DeployCoordinator.resolveRunningExperiments(sourceDirectory: dir).isEmpty)
    }

    // MARK: - resolveMCPEnabled (#1576)

    @Test("resolveMCPEnabled is true only when anglesite.json declares experimental.mcp: true")
    func resolveMCPEnabledReadsFlag() throws {
        let dir = try temporaryDirectory()
        #expect(!DeployCoordinator.resolveMCPEnabled(sourceDirectory: dir))
        let store = DomainConfigStore(sourceDirectory: dir)
        try store.save(DomainConfig(experimental: .init(mcp: true)))
        #expect(DeployCoordinator.resolveMCPEnabled(sourceDirectory: dir))
    }

    @Test("resolveMCPEnabled is false with no anglesite.json at all")
    func resolveMCPEnabledEmptyByDefault() throws {
        let dir = try temporaryDirectory()
        #expect(!DeployCoordinator.resolveMCPEnabled(sourceDirectory: dir))
    }

    // MARK: - resolveInboxForwardEmail (#1570)

    @Test("resolveInboxForwardEmail reads email.inboxForwardAddress from anglesite.json")
    func resolveInboxForwardEmailReadsInboxForwardAddress() throws {
        let dir = try temporaryDirectory()
        let store = DomainConfigStore(sourceDirectory: dir)
        try store.save(DomainConfig(email: .init(provider: "fastmail", inboxForwardAddress: "owner@example.com")))
        #expect(DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: dir) == "owner@example.com")
    }

    @Test("resolveInboxForwardEmail is nil with no anglesite.json at all")
    func resolveInboxForwardEmailNilByDefault() throws {
        let dir = try temporaryDirectory()
        #expect(DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: dir) == nil)
    }

    @Test("resolveInboxForwardEmail is nil when a dmarcReportEmail is set but no inboxForwardAddress was — reusing one for the other would be a silent behavior change")
    func resolveInboxForwardEmailIgnoresDmarcReportEmail() throws {
        let dir = try temporaryDirectory()
        let store = DomainConfigStore(sourceDirectory: dir)
        try store.save(DomainConfig(email: .init(provider: "fastmail", dmarcReportEmail: "dmarc@example.com")))
        #expect(DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: dir) == nil)
    }

    @Test("resolveInboxForwardEmail is nil when email setup was run but no forward address was set")
    func resolveInboxForwardEmailNilWithoutForwardAddress() throws {
        let dir = try temporaryDirectory()
        let store = DomainConfigStore(sourceDirectory: dir)
        try store.save(DomainConfig(email: .init(provider: "fastmail", inboxForwardAddress: nil)))
        #expect(DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: dir) == nil)
    }

    @Test("resolveInboxForwardEmail trims whitespace and treats an all-whitespace value as nil")
    func resolveInboxForwardEmailTrimsWhitespace() throws {
        let dir = try temporaryDirectory()
        let store = DomainConfigStore(sourceDirectory: dir)
        try store.save(DomainConfig(email: .init(inboxForwardAddress: "  owner@example.com  ")))
        #expect(DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: dir) == "owner@example.com")

        let dir2 = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir2).save(DomainConfig(email: .init(inboxForwardAddress: "   ")))
        #expect(DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: dir2) == nil)
    }

    // MARK: - deployLogSources

    @Test("deployLogSources includes worker-provision:<siteID> so SocialWorkerProvisionCommand's cf output reaches the drawer")
    func deployLogSourcesIncludesWorkerProvision() {
        let sources = DeployCoordinator.deployLogSources(siteID: "site-1")

        #expect(sources.contains("worker-provision:site-1"))
        #expect(sources.contains("emdash-provision:site-1"))
        #expect(sources.contains("deploy:site-1"))
        #expect(sources.contains("deploy:site-1:build"))
    }

    @Test("deployLogSources scopes each source to the given siteID, not a different one")
    func deployLogSourcesScopedToSiteID() {
        let sources = DeployCoordinator.deployLogSources(siteID: "site-1")

        #expect(!sources.contains("worker-provision:site-2"))
        #expect(!sources.contains("deploy:site-2"))
    }

    // MARK: - resolveSiteURL

    @Test("resolveSiteURL prefers the persisted SITE_URL over an unverified custom domain (#1085)")
    func resolveSiteURLPrefersSiteURLOverDomain() throws {
        let dir = try temporaryDirectory()
        try "DOMAIN=example.com\nSITE_URL=https://my-site.workers.dev\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveSiteURL(siteDirectory: dir) == "https://my-site.workers.dev")
    }

    @Test("resolveSiteURL uses the custom domain once it's confirmed, whatever SITE_URL still says (#2602)")
    func resolveSiteURLPrefersConfirmedDomain() throws {
        let dir = try temporaryDirectory()
        try "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\nSITE_URL=https://my-site.workers.dev\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveSiteURL(siteDirectory: dir) == "https://example.com")
    }

    @Test("resolveSiteURL falls back to DOMAIN before any deploy has ever persisted SITE_URL")
    func resolveSiteURLFallsBackToDomain() throws {
        let dir = try temporaryDirectory()
        try "DOMAIN=example.com\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveSiteURL(siteDirectory: dir) == "https://example.com")
    }

    @Test("resolveSiteURL returns nil before any deploy has ever persisted a host")
    func resolveSiteURLNilBeforeFirstDeploy() throws {
        let dir = try temporaryDirectory()

        #expect(DeployCoordinator.resolveSiteURL(siteDirectory: dir) == nil)
    }

    // MARK: - persistProvisionedResources

    @Test("persists the sorted effective active set and the provisioned resources")
    func persistProvisionedResourcesWritesSettings() async throws {
        let dir = try temporaryDirectory()
        let configStore = SiteConfigStore(configDirectory: dir)
        let resources = WorkerComposition.ProvisionedResources(d1DatabaseID: "d1-1", kvNamespaceID: "kv-1", r2BucketName: nil)
        try await configStore.save(SiteSettings(displayName: "Keep Me"))

        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore,
            effectiveActiveIDs: ["websub", "indieauth"],
            resources: resources
        )

        let saved = try await configStore.load()
        #expect(saved.lastDeployedWorkerIDs == ["indieauth", "websub"])
        #expect(saved.provisionedWorkerResources == resources)
        // Unrelated fields are preserved, not clobbered.
        #expect(saved.displayName == "Keep Me")
    }

    @Test("persistProvisionedResources keeps a field another writer set after the caller's snapshot (#1960)")
    func persistProvisionedResourcesDoesNotClobberConcurrentWrites() async throws {
        // `CloudflareDeployTarget.persistWorkerDeployed` writes `workerDeployed` into the same
        // plist while the deploy runs, after `DeployModel` loaded its own settings — the old
        // save-the-deploy-start-snapshot implementation dropped the marker.
        let dir = try temporaryDirectory()
        let configStore = SiteConfigStore(configDirectory: dir)
        try await configStore.save(SiteSettings(displayName: "Keep Me"))
        try await SiteConfigStore(configDirectory: dir).update { $0.workerDeployed = true }

        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore, effectiveActiveIDs: [], resources: .init()
        )

        let saved = try await configStore.load()
        #expect(saved.workerDeployed == true)
        #expect(saved.displayName == "Keep Me")
    }

    @Test("persistProvisionedResources writes communityActorURL when given one")
    func persistProvisionedResourcesWritesCommunityActorURL() async throws {
        let dir = try temporaryDirectory()
        let configStore = SiteConfigStore(configDirectory: dir)
        let actorURL = URL(string: "https://my-community.example/users/site")!

        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore, effectiveActiveIDs: [],
            resources: .init(), communityActorURL: actorURL
        )

        let saved = try await configStore.load()
        #expect(saved.communityActorURL == actorURL)
    }

    // MARK: - ActivityPub handle resolution (#1239)

    @Test("defaultActivityPubUsername strips a leading www. from the resolved site URL's host")
    func defaultActivityPubUsernameStripsWWW() throws {
        let dir = try temporaryDirectory()
        try "SITE_URL=https://www.example.com\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.defaultActivityPubUsername(siteDirectory: dir) == "example.com")
    }

    @Test("defaultActivityPubUsername is nil before any deploy has ever persisted a host")
    func defaultActivityPubUsernameNilBeforeFirstDeploy() throws {
        let dir = try temporaryDirectory()

        #expect(DeployCoordinator.defaultActivityPubUsername(siteDirectory: dir) == nil)
    }

    @Test("isValidActivityPubUsername accepts the RFC 7565 ∩ Mastodon grammar and rejects everything else")
    func isValidActivityPubUsernameGrammar() {
        for valid in ["example.com", "alice", "alice_bob", "a", "a.b-c_d9"] {
            #expect(DeployCoordinator.isValidActivityPubUsername(valid), "expected \(valid) to be valid")
        }
        for invalid in ["", "-alice", "alice-", ".alice", "alice.", "ali ce", "alice!", "@lice"] {
            #expect(!DeployCoordinator.isValidActivityPubUsername(invalid), "expected \(invalid) to be invalid")
        }
    }

    @Test("resolveEffectiveActivityPubUsername prefers a valid override over the hostname default")
    func resolveEffectiveActivityPubUsernamePrefersValidOverride() throws {
        let dir = try temporaryDirectory()
        try "SITE_URL=https://example.com\nAP_USERNAME=alice\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: dir) == "alice")
    }

    @Test("resolveEffectiveActivityPubUsername lowercases a mixed-case override, matching worker.ts's case-insensitive grammar")
    func resolveEffectiveActivityPubUsernameLowercasesOverride() throws {
        let dir = try temporaryDirectory()
        try "SITE_URL=https://example.com\nAP_USERNAME=Alice\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: dir) == "alice")
    }

    @Test("resolveEffectiveActivityPubUsername falls back to the hostname default when the override is invalid")
    func resolveEffectiveActivityPubUsernameFallsBackOnInvalidOverride() throws {
        let dir = try temporaryDirectory()
        try "SITE_URL=https://example.com\nAP_USERNAME=-not valid-\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: dir) == "example.com")
    }

    @Test("resolveEffectiveActivityPubUsername falls back to the hostname default when no override is set")
    func resolveEffectiveActivityPubUsernameFallsBackWhenUnset() throws {
        let dir = try temporaryDirectory()
        try "SITE_URL=https://example.com\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: dir) == "example.com")
    }

    // resolveActivityPubIcon (#1771): `.site-config`'s AP_ICON override, else the site's
    // apple-touch-icon when it ships one, else nil.

    @Test("resolveActivityPubIcon prefers a .site-config AP_ICON override over the apple-touch-icon default")
    func resolveActivityPubIconPrefersOverride() throws {
        let dir = try temporaryDirectory()
        try "AP_ICON=/images/me.jpg\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let publicDir = dir.appendingPathComponent("public")
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: publicDir.appendingPathComponent("apple-touch-icon.png"))

        #expect(DeployCoordinator.resolveActivityPubIcon(siteDirectory: dir) == "/images/me.jpg")
    }

    @Test("resolveActivityPubIcon defaults to /apple-touch-icon.png when the site's public/ ships one")
    func resolveActivityPubIconDefaultsToAppleTouchIcon() throws {
        let dir = try temporaryDirectory()
        let publicDir = dir.appendingPathComponent("public")
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: publicDir.appendingPathComponent("apple-touch-icon.png"))

        #expect(DeployCoordinator.resolveActivityPubIcon(siteDirectory: dir) == "/apple-touch-icon.png")
    }

    @Test("resolveActivityPubIcon is nil when neither an override nor an apple-touch-icon exists")
    func resolveActivityPubIconNilWithoutAnyImage() throws {
        let dir = try temporaryDirectory()
        try "SITE_URL=https://example.com\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        #expect(DeployCoordinator.resolveActivityPubIcon(siteDirectory: dir) == nil)
    }

    @Test("resolveActivityPubIcon ignores a 0-byte apple-touch-icon rather than advertising an unrenderable avatar")
    func resolveActivityPubIconIgnoresEmptyAppleTouchIcon() throws {
        let dir = try temporaryDirectory()
        let publicDir = dir.appendingPathComponent("public")
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        try Data().write(to: publicDir.appendingPathComponent("apple-touch-icon.png"))

        #expect(DeployCoordinator.resolveActivityPubIcon(siteDirectory: dir) == nil)
    }

    @Test("resolveActivityPubIcon treats a blank AP_ICON as unset and falls back to the default")
    func resolveActivityPubIconBlankOverrideFallsBack() throws {
        let dir = try temporaryDirectory()
        try "AP_ICON=   \n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let publicDir = dir.appendingPathComponent("public")
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: publicDir.appendingPathComponent("apple-touch-icon.png"))

        #expect(DeployCoordinator.resolveActivityPubIcon(siteDirectory: dir) == "/apple-touch-icon.png")
    }

    @Test("activityPubHandleRenameNeedsConfirmation is false when the actor isn't locked, even if the handle changed")
    func activityPubHandleRenameNeedsConfirmationFalseWhenUnlocked() {
        #expect(!DeployCoordinator.activityPubHandleRenameNeedsConfirmation(
            lastDeployedUsername: "site", resolvedUsername: "example.com", isLocked: false))
    }

    @Test("activityPubHandleRenameNeedsConfirmation is false on a first-ever deploy (no baseline yet)")
    func activityPubHandleRenameNeedsConfirmationFalseWithNoBaseline() {
        #expect(!DeployCoordinator.activityPubHandleRenameNeedsConfirmation(
            lastDeployedUsername: nil, resolvedUsername: "example.com", isLocked: true))
    }

    @Test("activityPubHandleRenameNeedsConfirmation is false when the handle hasn't actually changed")
    func activityPubHandleRenameNeedsConfirmationFalseWhenUnchanged() {
        #expect(!DeployCoordinator.activityPubHandleRenameNeedsConfirmation(
            lastDeployedUsername: "example.com", resolvedUsername: "example.com", isLocked: true))
    }

    @Test("activityPubHandleRenameNeedsConfirmation is true when a locked actor's resolved handle changed")
    func activityPubHandleRenameNeedsConfirmationTrueWhenLockedAndChanged() {
        #expect(DeployCoordinator.activityPubHandleRenameNeedsConfirmation(
            lastDeployedUsername: "site", resolvedUsername: "example.com", isLocked: true))
    }

    @Test("activityPubHandleRenameNeedsConfirmation is false once the owner has acknowledged switching to this exact handle")
    func activityPubHandleRenameNeedsConfirmationFalseWhenAcknowledged() {
        #expect(!DeployCoordinator.activityPubHandleRenameNeedsConfirmation(
            lastDeployedUsername: "site", resolvedUsername: "example.com", isLocked: true,
            acknowledgedUsername: "example.com"))
    }

    @Test("activityPubHandleRenameNeedsConfirmation is true again for a different handle even after an earlier one was acknowledged")
    func activityPubHandleRenameNeedsConfirmationTrueForADifferentHandleThanAcknowledged() {
        #expect(DeployCoordinator.activityPubHandleRenameNeedsConfirmation(
            lastDeployedUsername: "site", resolvedUsername: "bob.example.com", isLocked: true,
            acknowledgedUsername: "example.com"))
    }

    @Test("isActivityPubHandleLocked is true from a non-empty outbox ledger even with no resolvable site URL")
    func isActivityPubHandleLockedTrueFromLedgerWithNoSiteURL() async throws {
        let dir = try temporaryDirectory()
        var ledger = ActivityPubOutboxLedger()
        ledger.record(.init(canonicalURL: "https://example.com/posts/1", activityID: "https://example.com/activity/1", syncedAt: .now))
        try ledger.save(to: dir)

        let locked = await DeployCoordinator.isActivityPubHandleLocked(actorURL: nil, configDirectory: dir)

        #expect(locked)
    }

    @Test("isActivityPubHandleLocked is false when the outbox ledger is empty and there's no site URL to check followers")
    func isActivityPubHandleLockedFalseWithNoLedgerAndNoSiteURL() async throws {
        let dir = try temporaryDirectory()

        let locked = await DeployCoordinator.isActivityPubHandleLocked(actorURL: nil, configDirectory: dir)

        #expect(!locked)
    }

    // MARK: - activityPubActorAddressProblem (#2684)

    /// Runs the check on a site whose live actor has `followers`; `nil` means that it doesn't
    /// answer. Returns the problem and the addresses that were asked.
    private func actorAddressProblem(
        siteConfig: String, settings: SiteSettings, followers: Int?
    ) async throws -> (problem: String?, asked: [String]) {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try ("SITE_URL=https://example.com\n" + siteConfig).write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let live = FakeTransport(
            status: followers == nil ? 503 : 200,
            body: #"{"type":"OrderedCollection","totalItems":\#(followers ?? 0)}"#)
        let problem = await DeployCoordinator.activityPubActorAddressProblem(
            settings: settings, siteDirectory: dir, followersTransport: live.transport)
        return (problem, await live.requestedURLs.map(\.absoluteString))
    }

    @Test("a first publish can use any address, and the same address needs no lookup")
    func actorAddressUnchanged() async throws {
        for (config, settings) in [
            ("", SiteSettings()),
            ("AP_ACTOR_SLUG=dwk\n", SiteSettings()),
            ("AP_ACTOR_SLUG=dwk\n", SiteSettings(lastDeployedAPUsername: "dwk", lastDeployedAPActorSlug: "dwk")),
            // Last published before the address could change.
            ("", SiteSettings(lastDeployedAPUsername: "example.com")),
        ] {
            let result = try await actorAddressProblem(siteConfig: config, settings: settings, followers: 5)
            #expect(result.problem == nil)
            #expect(result.asked.isEmpty)
        }
    }

    @Test("a changed address stops the publish when the actor has followers or doesn't answer")
    func actorAddressChanged() async throws {
        let settings = SiteSettings(lastDeployedAPUsername: "dwk", lastDeployedAPActorSlug: "dwk")
        // Losing the line altogether is a change too.
        let followed = try await actorAddressProblem(siteConfig: "", settings: settings, followers: 5)
        #expect(followed.problem?.contains("from /users/dwk to /users/site") == true)
        #expect(followed.problem?.contains("Set AP_ACTOR_SLUG in .site-config to dwk") == true)
        #expect(followed.asked == ["https://example.com/users/dwk/followers"])

        let silent = try await actorAddressProblem(siteConfig: "AP_ACTOR_SLUG=other\n", settings: settings, followers: nil)
        #expect(silent.problem?.contains("couldn't check whether anyone follows") == true)

        let olderSite = try await actorAddressProblem(
            siteConfig: "AP_ACTOR_SLUG=dwk\n", settings: SiteSettings(lastDeployedAPUsername: "example.com"), followers: 1)
        #expect(olderSite.problem?.contains("from /users/site to /users/dwk") == true)
    }

    @Test("a changed address can be published while nobody follows the actor")
    func actorAddressChangedWithoutFollowers() async throws {
        let settings = SiteSettings(lastDeployedAPUsername: "example.com", lastDeployedAPActorSlug: "site")
        let result = try await actorAddressProblem(siteConfig: "AP_ACTOR_SLUG=dwk\n", settings: settings, followers: 0)
        #expect(result.problem == nil)
    }

    @Test("an address the Worker can't serve stops the publish", arguments: ["users/dwk", "d wk", "-dwk"])
    func actorAddressUnusable(slug: String) async throws {
        let result = try await actorAddressProblem(
            siteConfig: "AP_ACTOR_SLUG=\(slug)\n", settings: SiteSettings(), followers: 0)
        #expect(result.problem?.contains(slug) == true)
        #expect(result.problem?.contains("must start and end with") == true)
    }

    @Test("persistProvisionedResources advances the actor address baseline only when one is supplied (#2684)")
    func persistProvisionedResourcesAdvancesActorSlugBaseline() async throws {
        let configStore = SiteConfigStore(configDirectory: try temporaryDirectory())
        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore, effectiveActiveIDs: [], resources: .init(), apActorSlug: "dwk")
        #expect(try await configStore.load().lastDeployedAPActorSlug == "dwk")
        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore, effectiveActiveIDs: [], resources: .init())
        #expect(try await configStore.load().lastDeployedAPActorSlug == "dwk")
    }

    @Test("persistProvisionedResources advances the ActivityPub handle baseline when a handle is supplied")
    func persistProvisionedResourcesAdvancesAPUsernameBaseline() async throws {
        let dir = try temporaryDirectory()
        let configStore = SiteConfigStore(configDirectory: dir)
        let resources = WorkerComposition.ProvisionedResources()

        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore,
            effectiveActiveIDs: [],
            resources: resources,
            apUsername: "example.com"
        )

        let saved = try await configStore.load()
        #expect(saved.lastDeployedAPUsername == "example.com")
    }

    @Test("persistProvisionedResources leaves the ActivityPub handle baseline unchanged when no handle is supplied")
    func persistProvisionedResourcesLeavesAPUsernameBaselineUnchangedWhenNil() async throws {
        let dir = try temporaryDirectory()
        let configStore = SiteConfigStore(configDirectory: dir)
        let resources = WorkerComposition.ProvisionedResources()
        try await configStore.save(SiteSettings(lastDeployedAPUsername: "example.com"))

        await DeployCoordinator.persistProvisionedResources(
            configStore: configStore,
            effectiveActiveIDs: [],
            resources: resources
        )

        let saved = try await configStore.load()
        #expect(saved.lastDeployedAPUsername == "example.com")
    }

    // MARK: - resolveActiveWorkerIDs (#1172)

    @Test("with no anglesite.json, falls back to Config/'s activeWorkerIDs")
    func resolveActiveWorkerIDsFallsBackWhenFileAbsent() throws {
        let dir = try temporaryDirectory()
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"])

        let resolved = DeployCoordinator.resolveActiveWorkerIDs(settings: settings, sourceDirectory: dir)

        #expect(resolved.ids == ["indieauth"])
        #expect(resolved.source == .configFallback(reason: .notDeclared))
    }

    @Test("with anglesite.json present but no workers section, falls back to Config/")
    func resolveActiveWorkerIDsFallsBackWhenWorkersNotDeclared() throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(domain: .init(hostname: "example.com")))
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"])

        let resolved = DeployCoordinator.resolveActiveWorkerIDs(settings: settings, sourceDirectory: dir)

        #expect(resolved.ids == ["indieauth"])
        #expect(resolved.source == .configFallback(reason: .notDeclared))
    }

    @Test("with anglesite.json unparsable, falls back to Config/")
    func resolveActiveWorkerIDsFallsBackWhenUnparsable() throws {
        let dir = try temporaryDirectory()
        try "not json".write(to: dir.appendingPathComponent("anglesite.json"), atomically: true, encoding: .utf8)
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"])

        let resolved = DeployCoordinator.resolveActiveWorkerIDs(settings: settings, sourceDirectory: dir)

        #expect(resolved.ids == ["indieauth"])
        #expect(resolved.source == .configFallback(reason: .unparsable))
    }

    @Test("with a declared set in sync with Config/'s recorded migration snapshot, the declaration wins")
    func resolveActiveWorkerIDsUsesDeclaredWhenInSync() throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["websub"])))
        let settings = SiteSettings(activeWorkerIDs: ["websub"], activeWorkerIDsMigratedToAnglesiteJSON: ["websub"])

        let resolved = DeployCoordinator.resolveActiveWorkerIDs(settings: settings, sourceDirectory: dir)

        #expect(resolved.ids == ["websub"])
        #expect(resolved.source == .declared)
    }

    @Test("with Config/'s activeWorkerIDs changed since the last successful sync, falls back to Config/ as stale")
    func resolveActiveWorkerIDsFallsBackWhenStaleRelativeToConfig() throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["websub"])))
        // Config/'s activeWorkerIDs has moved on to ["indieauth"] since the recorded sync snapshot
        // (["websub"]) — e.g. the write-through failed partway, or an older build wrote Config/
        // directly.
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"], activeWorkerIDsMigratedToAnglesiteJSON: ["websub"])

        let resolved = DeployCoordinator.resolveActiveWorkerIDs(settings: settings, sourceDirectory: dir)

        #expect(resolved.ids == ["indieauth"])
        #expect(resolved.source == .configFallback(reason: .staleRelativeToConfig))
    }

    // MARK: - setWorkers (#1172)

    @Test("turning workers on saves them, declares them in anglesite.json and records the snapshot")
    func setWorkersWritesSettingsAndDeclaration() async throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(domain: .init(hostname: "example.com")))
        try await SiteConfigStore(configDirectory: dir).update { $0.workerDeployed = true }

        let updated = try await DeployCoordinator.setWorkers(
            ["websub", "indieauth"], isOn: true, configDirectory: dir, sourceDirectory: dir)

        #expect(updated.activeWorkerIDs == ["indieauth", "websub"])
        #expect(updated.activeWorkerIDsMigratedToAnglesiteJSON == ["indieauth", "websub"])
        #expect(updated.workerDeployed == true)
        #expect(try SiteConfigStore.read(from: dir) == updated)
        let declared = try DomainConfigStore(sourceDirectory: dir).load()
        #expect(declared.workers?.active == ["indieauth", "websub"])
        #expect(declared.domain?.hostname == "example.com")
    }

    @Test("a worker that was declared by hand stays off when another switch follows")
    func setWorkersKeepsHandDeclaredWorkerOff() async throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["a", "hand"])))
        try await SiteConfigStore(configDirectory: dir).update {
            $0.activeWorkerIDs = ["a"]
            $0.activeWorkerIDsMigratedToAnglesiteJSON = ["a"]
        }

        async let off = DeployCoordinator.setWorkers(["hand"], isOn: false, configDirectory: dir, sourceDirectory: dir)
        async let on = DeployCoordinator.setWorkers(["b"], isOn: true, configDirectory: dir, sourceDirectory: dir)
        _ = try await (off, on)

        let settings = try SiteConfigStore.read(from: dir)
        #expect(settings.activeWorkerIDs == ["a", "b"])
        #expect(DeployCoordinator.resolveActiveWorkerIDs(settings: settings, sourceDirectory: dir).ids == ["a", "b"])
        #expect(try DomainConfigStore(sourceDirectory: dir).load().workers?.active == ["a", "b"])
    }

    @Test("when anglesite.json can't be written, the saved switch still decides")
    func setWorkersWithoutDeclaration() async throws {
        let dir = try temporaryDirectory()
        // No `Source/` directory, so the declaration can't be written.
        let missing = dir.appendingPathComponent("Source", isDirectory: true)
        try await SiteConfigStore(configDirectory: dir).update {
            $0.activeWorkerIDs = ["a"]
            $0.activeWorkerIDsMigratedToAnglesiteJSON = ["a"]
        }
        let updated = try await DeployCoordinator.setWorkers(["a"], isOn: true, configDirectory: dir, sourceDirectory: missing)
        #expect(updated.activeWorkerIDs == ["a"])
        #expect(updated.activeWorkerIDsMigratedToAnglesiteJSON == nil)
    }

    @Test("when the settings can't be saved, the declaration goes back to what it was")
    func setWorkersRestoresDeclaration() async throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["a"])))
        // A file where `Config/` should be, so the settings can't be saved.
        let blocked = dir.appendingPathComponent("Config")
        try Data().write(to: blocked)
        await #expect(throws: (any Error).self) {
            try await DeployCoordinator.setWorkers(["b"], isOn: true, configDirectory: blocked, sourceDirectory: dir)
        }
        #expect(try DomainConfigStore(sourceDirectory: dir).load().workers?.active?.contains("b") != true)
    }

    // MARK: - toggledActiveWorkerIDs (#1172 review follow-up)

    @Test("toggling on preserves a hand-added id that's only in the trusted declaration, not yet in Config/")
    func toggledActiveWorkerIDsPreservesHandAddedDeclaredID() throws {
        let dir = try temporaryDirectory()
        // A hand edit added "newsletter" to the declaration; Config/'s own activeWorkerIDs and its
        // migration snapshot are still both ["indieauth"] (untouched, so nothing looks stale) —
        // resolveActiveWorkerIDs trusts the declaration in this state.
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["indieauth", "newsletter"])))
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"], activeWorkerIDsMigratedToAnglesiteJSON: ["indieauth"])

        let ids = DeployCoordinator.toggledActiveWorkerIDs(
            workerID: "websub", isOn: true, settings: settings, sourceDirectory: dir
        )

        #expect(ids == ["indieauth", "newsletter", "websub"])
    }

    @Test("toggling off a hand-added declared id actually removes it, rather than being resurrected")
    func toggledActiveWorkerIDsCanRemoveAHandAddedDeclaredID() throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["indieauth", "newsletter"])))
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"], activeWorkerIDsMigratedToAnglesiteJSON: ["indieauth"])

        let ids = DeployCoordinator.toggledActiveWorkerIDs(
            workerID: "newsletter", isOn: false, settings: settings, sourceDirectory: dir
        )

        #expect(ids == ["indieauth"])
    }

    @Test("toggling off a normal (non-hand-edited) worker still deactivates it — guards against a naive union fix")
    func toggledActiveWorkerIDsDeactivatesNormally() throws {
        let dir = try temporaryDirectory()
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["indieauth", "websub"])))
        let settings = SiteSettings(activeWorkerIDs: ["indieauth", "websub"], activeWorkerIDsMigratedToAnglesiteJSON: ["indieauth", "websub"])

        let ids = DeployCoordinator.toggledActiveWorkerIDs(
            workerID: "websub", isOn: false, settings: settings, sourceDirectory: dir
        )

        #expect(ids == ["indieauth"])
    }

    @Test("with no anglesite.json declared, toggling behaves exactly as it did against Config/ alone")
    func toggledActiveWorkerIDsFallsBackWhenNotDeclared() throws {
        let dir = try temporaryDirectory()
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"])

        let ids = DeployCoordinator.toggledActiveWorkerIDs(
            workerID: "websub", isOn: true, settings: settings, sourceDirectory: dir
        )

        #expect(ids == ["indieauth", "websub"])
    }

    // MARK: - planWorkerActivation reads through anglesite.json (#1172)

    @Test("planWorkerActivation prefers a synced anglesite.json declaration over Config/'s activeWorkerIDs")
    func planWorkerActivationPrefersDeclaredWhenSynced() async throws {
        let catalog = [
            descriptor(id: "websub", binding: .settingsActivated),
            descriptor(id: "indieauth", binding: .settingsActivated),
        ]
        let dir = try temporaryDirectory()
        // A hand edit added "indieauth" to the file after the last successful sync — Config/'s
        // own activeWorkerIDs ("websub") hasn't moved since that sync, so the declaration (not
        // Config/'s raw value) is what should win.
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(workers: .init(active: ["websub", "indieauth"])))
        let settings = SiteSettings(activeWorkerIDs: ["websub"], activeWorkerIDsMigratedToAnglesiteJSON: ["websub"])
        let contentGraph = SiteContentGraph()

        let plan = await DeployCoordinator.planWorkerActivation(
            siteID: "site-1", siteDirectory: dir, settings: settings, catalog: catalog, contentGraph: contentGraph
        )

        #expect(plan.effectiveActiveIDs == ["indieauth", "websub"])
        #expect(plan.activeWorkerIDsSource == .declared)
    }

    @Test("planWorkerActivation reports the fallback source when anglesite.json has no declaration")
    func planWorkerActivationReportsFallbackSource() async throws {
        let catalog = [descriptor(id: "indieauth", binding: .settingsActivated)]
        let dir = try temporaryDirectory()
        let settings = SiteSettings(activeWorkerIDs: ["indieauth"])
        let contentGraph = SiteContentGraph()

        let plan = await DeployCoordinator.planWorkerActivation(
            siteID: "site-1", siteDirectory: dir, settings: settings, catalog: catalog, contentGraph: contentGraph
        )

        #expect(plan.effectiveActiveIDs == ["indieauth"])
        #expect(plan.activeWorkerIDsSource == .configFallback(reason: .notDeclared))
    }

    // MARK: - runPostDeploySequencing

    /// Not an actor: `runPostDeploySequencing` calls `onMilestone` synchronously and awaits
    /// `sendWebmentions`/`syndicate` in sequence on the calling task, with no concurrent access —
    /// a plain recorder keeps the assertion a simple, unambiguous array equality instead of an
    /// actor hop whose Task-scheduling order isn't guaranteed to match call order.
    private final class CallRecorder: @unchecked Sendable {
        private(set) var calls: [String] = []
        func record(_ name: String) { calls.append(name) }
    }

    @Test("runs webmention-send, standard-site publish, syndication, then subscriber notify in order, with a milestone immediately before each")
    func postDeploySequencingRunsInOrder() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { progress in recorder.record("milestone:\(progress.phase)") },
            sendWebmentions: { recorder.record("send") },
            publishStandardSite: { recorder.record("standardsite") },
            publishStandardSiteGraph: { recorder.record("standardsitegraph") },
            syndicate: { recorder.record("syndicate") },
            notifySubscribers: { recorder.record("notify") }
        )
        #expect(recorder.calls == [
            "milestone:webmentions", "send",
            "milestone:standardSitePublishing", "standardsite",
            "milestone:standardSiteGraphPublishing", "standardsitegraph",
            "milestone:syndicating", "syndicate",
            "milestone:websubPing", "notify",
            "milestone:activityPubBackfill",
            "milestone:contactsAllowlistPush",
            "milestone:vouchTrustListPush",
        ])
    }

    @Test("all passes still run even when the caller's onMilestone closure does nothing observable")
    func postDeploySequencingRunsBothPassesRegardless() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { _ in },
            sendWebmentions: { recorder.record("send") },
            publishStandardSite: { recorder.record("standardsite") },
            publishStandardSiteGraph: { recorder.record("standardsitegraph") },
            syndicate: { recorder.record("syndicate") },
            notifySubscribers: { recorder.record("notify") }
        )
        #expect(recorder.calls == ["send", "standardsite", "standardsitegraph", "syndicate", "notify"])
    }

    @Test("publishStandardSite and publishStandardSiteGraph default to no-ops so callers without those passes change nothing")
    func postDeploySequencingDefaultsStandardSitePassesToNoOp() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { progress in recorder.record("milestone:\(progress.phase)") },
            sendWebmentions: { recorder.record("send") },
            syndicate: { recorder.record("syndicate") },
            notifySubscribers: { recorder.record("notify") }
        )
        #expect(recorder.calls == [
            "milestone:webmentions", "send",
            "milestone:standardSitePublishing",
            "milestone:standardSiteGraphPublishing",
            "milestone:syndicating", "syndicate",
            "milestone:websubPing", "notify",
            "milestone:activityPubBackfill",
            "milestone:contactsAllowlistPush",
            "milestone:vouchTrustListPush",
        ])
    }

    @Test("notifySubscribers defaults to a no-op so callers without a hub change nothing")
    func postDeploySequencingDefaultsNotifyToNoOp() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { progress in recorder.record("milestone:\(progress.phase)") },
            sendWebmentions: { recorder.record("send") },
            syndicate: { recorder.record("syndicate") }
        )
        #expect(recorder.calls == [
            "milestone:webmentions", "send",
            "milestone:standardSitePublishing",
            "milestone:standardSiteGraphPublishing",
            "milestone:syndicating", "syndicate",
            "milestone:websubPing",
            "milestone:activityPubBackfill",
            "milestone:contactsAllowlistPush",
            "milestone:vouchTrustListPush",
        ])
    }

    @Test("backfillActivityPubOutbox runs last, after webmention-send, standard-site publish, syndication, and subscriber notify, with a milestone immediately before it")
    func postDeploySequencingRunsBackfillLast() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { progress in recorder.record("milestone:\(progress.phase)") },
            sendWebmentions: { recorder.record("send") },
            publishStandardSite: { recorder.record("standardsite") },
            publishStandardSiteGraph: { recorder.record("standardsitegraph") },
            syndicate: { recorder.record("syndicate") },
            notifySubscribers: { recorder.record("notify") },
            backfillActivityPubOutbox: { recorder.record("backfill") }
        )
        #expect(recorder.calls == [
            "milestone:webmentions", "send",
            "milestone:standardSitePublishing", "standardsite",
            "milestone:standardSiteGraphPublishing", "standardsitegraph",
            "milestone:syndicating", "syndicate",
            "milestone:websubPing", "notify",
            "milestone:activityPubBackfill", "backfill",
            "milestone:contactsAllowlistPush",
            "milestone:vouchTrustListPush",
        ])
    }

    @Test("backfillActivityPubOutbox defaults to a no-op, so existing call sites without it still compile and run")
    func postDeploySequencingDefaultsBackfillToNoOp() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { _ in },
            sendWebmentions: { recorder.record("send") },
            syndicate: { recorder.record("syndicate") }
        )
        #expect(recorder.calls == ["send", "syndicate"])
    }

    @Test("pushContactsAllowlist runs after backfillActivityPubOutbox, before pushVouchTrustList, with a milestone immediately before it")
    func postDeploySequencingRunsContactsAllowlistPushLast() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { progress in recorder.record("milestone:\(progress.phase)") },
            sendWebmentions: { recorder.record("send") },
            publishStandardSite: { recorder.record("standardsite") },
            publishStandardSiteGraph: { recorder.record("standardsitegraph") },
            syndicate: { recorder.record("syndicate") },
            notifySubscribers: { recorder.record("notify") },
            backfillActivityPubOutbox: { recorder.record("backfill") },
            pushContactsAllowlist: { recorder.record("allowlist") }
        )
        #expect(recorder.calls == [
            "milestone:webmentions", "send",
            "milestone:standardSitePublishing", "standardsite",
            "milestone:standardSiteGraphPublishing", "standardsitegraph",
            "milestone:syndicating", "syndicate",
            "milestone:websubPing", "notify",
            "milestone:activityPubBackfill", "backfill",
            "milestone:contactsAllowlistPush", "allowlist",
            "milestone:vouchTrustListPush",
        ])
    }

    @Test("pushContactsAllowlist defaults to a no-op, so existing call sites without it still compile and run")
    func postDeploySequencingDefaultsContactsAllowlistPushToNoOp() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { _ in },
            sendWebmentions: { recorder.record("send") },
            syndicate: { recorder.record("syndicate") }
        )
        #expect(recorder.calls == ["send", "syndicate"])
    }

    @Test("pushVouchTrustList runs last, after pushContactsAllowlist, with a milestone immediately before it")
    func postDeploySequencingRunsVouchTrustListPushLast() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { progress in recorder.record("milestone:\(progress.phase)") },
            sendWebmentions: { recorder.record("send") },
            publishStandardSite: { recorder.record("standardsite") },
            publishStandardSiteGraph: { recorder.record("standardsitegraph") },
            syndicate: { recorder.record("syndicate") },
            notifySubscribers: { recorder.record("notify") },
            backfillActivityPubOutbox: { recorder.record("backfill") },
            pushContactsAllowlist: { recorder.record("allowlist") },
            pushVouchTrustList: { recorder.record("vouch") }
        )
        #expect(recorder.calls == [
            "milestone:webmentions", "send",
            "milestone:standardSitePublishing", "standardsite",
            "milestone:standardSiteGraphPublishing", "standardsitegraph",
            "milestone:syndicating", "syndicate",
            "milestone:websubPing", "notify",
            "milestone:activityPubBackfill", "backfill",
            "milestone:contactsAllowlistPush", "allowlist",
            "milestone:vouchTrustListPush", "vouch",
        ])
    }

    @Test("pushVouchTrustList defaults to a no-op, so existing call sites without it still compile and run")
    func postDeploySequencingDefaultsVouchTrustListPushToNoOp() async {
        let recorder = CallRecorder()
        await DeployCoordinator.runPostDeploySequencing(
            onMilestone: { _ in },
            sendWebmentions: { recorder.record("send") },
            syndicate: { recorder.record("syndicate") }
        )
        #expect(recorder.calls == ["send", "syndicate"])
    }
}
