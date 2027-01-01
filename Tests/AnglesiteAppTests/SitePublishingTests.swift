import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// A window that shows one site, without a preview, an editor or a container.
@MainActor
private final class FakeWindow: SitePublishingHost {
    var site: SiteStore.Site?
    // Not signed in, so a publish stops before it needs a container.
    let deploy = DeployModel(logCenter: LogCenter(), tokenAvailabilityOverride: { false })
    var canRunDeploy = true
    var publishRefusal: String?
    var otherWorkRuns = false
    var hasUnsavedEdits = false
    private(set) var saves = 0
    private(set) var routeRequests: [String] = []
    /// Holds a publish while the window reads the page addresses.
    var whileReadingRoutes: () async -> Void = {}

    var containerControlProvider: DeployModel.ContainerControlProvider { { nil } }
    var isBackupOrCheckRunning: @MainActor () -> Bool { { [weak self] in self?.otherWorkRuns == true } }

    func currentRoutes(of siteID: String) async -> [String] {
        routeRequests.append(siteID)
        await whileReadingRoutes()
        return ["/"]
    }
    /// The edits can't be saved: ``hasUnsavedEdits`` stays as it is.
    func saveAllEdits() async { saves += 1 }
    func syncContentFromHost() async {}
    func showRestoredFiles(of siteID: String) async {}
    var hasTeam = false
    private(set) var teamPublishes = 0
    func opensTeamPublish() -> Bool {
        if hasTeam { teamPublishes += 1 }
        return hasTeam
    }
}

/// What `SitePublishing` decides before `DeployModel` starts, with no window behind it.
/// `PublishSiteAfterGoingBackTests` covers the question about newer work, through a real window.
@Suite("Publishing an open site", .timeLimit(.minutes(1)))
@MainActor
struct SitePublishingTests {
    private func withOpenSite(_ body: @MainActor (SitePublishing, FakeWindow, SiteStore.Site) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("site-publishing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("News.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "News")
        let site = SiteStore.Site(
            id: "news", name: "News", packageURL: packageURL, isValid: true, missingSentinels: [])
        let window = FakeWindow()
        window.site = site
        let publishing = SitePublishing()
        publishing.host = window
        try await body(publishing, window, site)
    }

    @Test("on a site with a team, Publish Site opens the team's publish, and nothing else")
    func team() async throws {
        try await withOpenSite { publishing, window, _ in
            window.hasTeam = true
            publishing.deploySite()
            #expect(window.teamPublishes == 1)
            #expect(!publishing.isStartingPublish && !window.deploy.tokenPromptPresented)
        }
    }

    @Test("pausing and earlier versions need a site that has been published")
    func commandsNeedAPublish() async throws {
        try await withOpenSite { publishing, window, site in
            #expect(publishing.canShareDraft)
            #expect(!publishing.canPauseAutomaticPublishing)
            #expect(!publishing.canShowEarlierVersions)

            try await SiteConfigStore(configDirectory: site.configDirectory).update { @Sendable in $0.workerDeployed = true }
            await window.deploy.loadLastPublished(configDirectory: site.configDirectory)
            #expect(publishing.canPauseAutomaticPublishing)
            #expect(publishing.canShowEarlierVersions)
            #expect(!publishing.canResumePublishing, "nothing is paused")

            window.site = nil
            #expect(!publishing.canShareDraft)
            #expect(!publishing.canPauseAutomaticPublishing)
            #expect(!publishing.canShowEarlierVersions)
        }
    }

    @Test("a publish asked for outside the window is refused in the owner's words, or runs for the open site")
    func publishOnRequest() async throws {
        try await withOpenSite { publishing, window, _ in
            #expect(await publishing.publishOnRequest(siteID: "another", onProgress: nil) == nil)

            window.publishRefusal = "This site can't be published."
            #expect(await publishing.publishOnRequest(siteID: "news", onProgress: nil)
                == .failed(reason: "This site can't be published.", exitCode: nil))
            window.publishRefusal = nil

            window.otherWorkRuns = true
            #expect(await publishing.publishOnRequest(siteID: "news", onProgress: nil)
                == .failed(reason: DeployModel.NotReady.operationRunning.ownerReason, exitCode: nil))
            window.otherWorkRuns = false
            #expect(window.routeRequests.isEmpty, "nothing has reached the deploy model")

            #expect(await publishing.publishOnRequest(siteID: "news", onProgress: nil)
                == .failed(reason: DeployModel.NotReady.signInMissing.ownerReason, exitCode: nil))
            #expect(window.routeRequests == ["news"])
        }
    }

    @Test("Publish Site does nothing while the window can't publish")
    func publishSite() async throws {
        try await withOpenSite { publishing, window, _ in
            window.canRunDeploy = false
            publishing.deploySite()
            #expect(!publishing.isStartingPublish)

            window.canRunDeploy = true
            publishing.deploySite()
            #expect(publishing.isStartingPublish, "a site check must not start in between (#2616)")
            try await waitUntil("the publish to reach the sign-in prompt") { window.deploy.tokenPromptPresented }
            #expect(!publishing.isStartingPublish)
            #expect(window.routeRequests == ["news"])
        }
    }

    @Test("the first Publish Site opens the setup wizard, and goes on by itself once only the publish is left")
    func firstPublishOpensTheWizard() async throws {
        try await withOpenSite { publishing, window, site in
            let wizardWindow = FakeSetupWizardWindow(site: site)
            let wizard = SetupWizardModel()
            wizard.host = wizardWindow
            publishing.setupWizard = wizard
            wizard.windowDidAppear()

            publishing.deploySite()
            try await waitUntil("the wizard to open") { wizard.isPresented && !publishing.isStartingPublish }
            #expect(wizard.step == .cloudflare)
            #expect(!window.deploy.tokenPromptPresented)
            #expect(window.routeRequests.isEmpty)
            #expect(publishing.experimentPublishUnavailableReason(sourceDirectory: site.sourceDirectory)?.contains("isn't online yet") == true)
            wizard.isPresented = false

            wizardWindow.isSignedIn = true
            try LicensingStore(sourceDirectory: site.sourceDirectory).choose(nil)
            try await SiteConfigStore(configDirectory: site.configDirectory).update { @Sendable in $0.answeredSetupSteps = ["name"] }
            publishing.deploySite()
            try await waitUntil("the publish to reach the sign-in prompt") { window.deploy.tokenPromptPresented }
            #expect(!wizard.isPresented)
            #expect(wizardWindow.started.isEmpty)
        }
    }

    @Test("a draft isn't made of a site whose edits couldn't be saved")
    func draftNeedsSavedEdits() async throws {
        try await withOpenSite { publishing, window, _ in
            window.hasUnsavedEdits = true
            publishing.showShareDraft()
            await publishing.shareDraft.share()
            #expect(publishing.shareDraft.failure == .unsavedChanges)
            #expect(window.saves == 1)
        }
    }

    @Test("going back needs a pause first, so it fails while automatic publishing hasn't started")
    func goingBackNeedsThePause() async throws {
        try await withOpenSite { publishing, _, _ in
            let version = PublishHistoryEntry(
                versionID: "v1", deploymentID: "d1", publishedAt: .now, origin: .edit, restoredFrom: nil)
            #expect(await publishing.goBack(to: version) == .failed)
        }
    }

    @Test("a publish that has begun runs to its end after its window closes (#526)")
    func publishOutlivesItsWindow() async throws {
        let publishing = SitePublishing()
        var window: FakeWindow? = FakeWindow()
        weak let openWindow = window
        window?.site = SiteStore.Site(
            id: "news", name: "News", packageURL: URL(fileURLWithPath: "/News.anglesite"), isValid: true, missingSentinels: [])
        let (closed, closing) = AsyncStream.makeStream(of: Void.self)
        window?.whileReadingRoutes = { for await _ in closed {} }
        publishing.host = window

        let publish = Task { await publishing.publishOnRequest(siteID: "news", onProgress: nil) }
        try await waitUntil("the publish to begin") { openWindow?.routeRequests == ["news"] }
        window = nil
        closing.finish()

        #expect(await publish.value == .failed(reason: DeployModel.NotReady.signInMissing.ownerReason, exitCode: nil))
        try await waitUntil("the window to be let go") { openWindow == nil }
    }

    @Test("without a window, nothing is offered or published")
    func withoutWindow() async throws {
        let publishing = SitePublishing()
        #expect(!publishing.canShareDraft)
        #expect(publishing.experimentPublishUnavailableReason(sourceDirectory: URL(fileURLWithPath: "/")) != nil)
        #expect(await publishing.publishOnRequest(siteID: "news", onProgress: nil) == nil)
        publishing.deploySite()
        #expect(!publishing.isStartingPublish)
    }
}
