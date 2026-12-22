import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// The window's side of a publish from Siri, Shortcuts or AppleScript (#2616). `DeployModelTests`
/// covers the publish itself. `.timeLimit`: see #1349.
@Suite("Publish on request (#2616)", .timeLimit(.minutes(1)))
@MainActor
struct PublishOnRequestTests {
    @Test("the window answers for its open site until it stops, without asking anything")
    func answersForItsSite() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("publish-on-request-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("Test.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "Test")
        let site = SiteStore.Site(
            id: "open", name: "Test", packageURL: packageURL, isValid: true, missingSentinels: [])

        let model = SiteWindowModel(
            contentGraph: SiteContentGraph(),
            knowledgeIndex: SiteKnowledgeIndex(),
            semanticRanker: nil,
            conventionsEngine: ProjectConventionsEngine(),
            runtimeFactory: NeverStartedSiteRuntimeFactory(),
            contentIndexerStore: ContentIndexerStore())
        // Not signed in, so the publish stops before it needs a container.
        model.deploy = DeployModel(logCenter: LogCenter(), tokenAvailabilityOverride: { false })
        model.site = site
        let registry = OpenSitePublisherRegistry()
        model.startAnsweringPublishRequests(for: site.id, in: registry)

        let answer = await registry.publish(siteID: site.id, onProgress: nil)
        #expect(answer == .failed(reason: DeployModel.NotReady.signInMissing.ownerReason, exitCode: nil))
        let tokenPromptPresented = model.deploy.tokenPromptPresented
        #expect(!tokenPromptPresented)

        // The window now shows another site, but the old registration is still there.
        model.site = SiteStore.Site(
            id: "another", name: "Another", packageURL: packageURL, isValid: true, missingSentinels: [])
        #expect(await registry.publish(siteID: site.id, onProgress: nil) == nil)

        model.site = site
        model.stopAnsweringPublishRequests()
        #expect(await registry.publish(siteID: site.id, onProgress: nil) == nil)
    }
}
