import Testing
import Foundation
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// A runtime that is ready as soon as it starts, so Publish Site is available.
private actor ReadySiteRuntime: SiteRuntime {
    let mcpClient = MCPClient(supervisor: ProcessSupervisor(), logCenter: LogCenter())
    private let (stream, continuation) = AsyncStream<SiteRuntimeState>.makeStream()

    func start(siteID: String, siteDirectory: URL) async {
        continuation.yield(.ready(siteID: siteID, url: URL(string: "http://127.0.0.1:1")!, workersDevURL: nil))
    }
    func stop() async {}
    func observe() -> AsyncStream<SiteRuntimeState> { stream }
}

private struct ReadySiteRuntimeFactory: SiteRuntimeFactory {
    func makeRuntime(
        contentGraph: SiteContentGraph?,
        knowledgeIndex: SiteKnowledgeIndex?,
        semanticRanker: SemanticRanker?,
        conventionsEngine: ProjectConventionsEngine?
    ) -> any SiteRuntime { ReadySiteRuntime() }
}

/// #2486: after going back to an earlier version, Publish Site asks before it publishes newer
/// work over that version. Nothing is published here: the deploy model has no sign-in, so a
/// publish that goes ahead stops at the sign-in prompt, which is what these tests look for.
/// `.timeLimit`: see #1349.
@Suite("Publish Site after going back (#2486)", .timeLimit(.minutes(1)))
@MainActor
struct PublishSiteAfterGoingBackTests {
    private static let monday = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(
        _ id: String, _ origin: PublishHistoryEntry.Origin = .edit, restoredFrom: String? = nil, at date: Date = Self.monday
    ) -> PublishHistoryEntry {
        // No recorded commit: whether there's newer work can't be checked, so the question asks.
        PublishHistoryEntry(versionID: id, deploymentID: "d-\(id)", publishedAt: date, origin: origin, restoredFrom: restoredFrom)
    }

    private var wentBack: [PublishHistoryEntry] {
        [entry("v1"), entry("v2", at: Self.monday + 60), entry("v3", .wentBack, restoredFrom: "v1", at: Self.monday + 120)]
    }

    /// Runs `body` with a model whose site is open, ready to publish, and paused, with `history`
    /// as its publishes.
    private func withPausedSite(_ history: [PublishHistoryEntry], _ body: @MainActor (SiteWindowModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("publish-after-going-back-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("Test.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "Test")
        let site = SiteStore.Site(
            id: "publish-after-going-back-\(UUID().uuidString)", name: "Test", packageURL: packageURL,
            isValid: true, missingSentinels: [], lastSeen: Date(), bookmarkData: nil)
        let store = PublishHistoryStore(configDirectory: site.configDirectory)
        for entry in history { try await store.append(entry) }
        // The pause as an earlier session left it.
        let queue = InvisiblePublishQueue(
            configDirectory: site.configDirectory, publisher: { .deferred(reason: "not in this test") })
        await queue.start(isOnline: false)
        await queue.pause()

        let model = SiteWindowModel(
            contentGraph: SiteContentGraph(),
            knowledgeIndex: SiteKnowledgeIndex(),
            semanticRanker: nil,
            conventionsEngine: ProjectConventionsEngine(),
            runtimeFactory: ReadySiteRuntimeFactory(),
            contentIndexerStore: ContentIndexerStore())
        model.deploy = DeployModel(logCenter: LogCenter(), tokenAvailabilityOverride: { false })
        model.site = site
        model.preview.open(site: CurrentSite(site))
        model.startInvisiblePublishing(for: CurrentSite(site))
        defer { model.stopInvisiblePublishing() }
        try await waitUntil("the site to be ready and paused") { model.canRunDeploy && model.isPublishingPaused }

        try await body(model)
    }

    @Test("Publish Site asks first, and publishes when the owner chooses their newer changes")
    func asksFirst() async throws {
        try await withPausedSite(wentBack) { model in
            model.deploySite()
            try await waitUntil("the question") { model.resumeQuestion != nil }

            let question = try #require(model.resumeQuestion)
            #expect(question.liveVersionDate == Self.monday, "names the version visitors see, not the copy")
            #expect(question.publishesSite)
            #expect(!model.deploy.tokenPromptPresented, "nothing is published before the answer")

            model.publishNewerChanges(question)
            try await waitUntil("the publish") { model.deploy.tokenPromptPresented }
            #expect(model.resumeQuestion == nil)
        }
    }

    @Test("a plain pause publishes without asking")
    func plainPause() async throws {
        try await withPausedSite([entry("v1"), entry("v2")]) { model in
            model.deploySite()
            try await waitUntil("the publish") { model.deploy.tokenPromptPresented }
            #expect(model.resumeQuestion == nil)
        }
    }

    @Test("a publish asked for from a sheet asks once the sheet has closed")
    func waitsForSheet() async throws {
        try await withPausedSite(wentBack) { model in
            try await waitUntil("the go-back to be read") { model.publishSiteMayAskFirst }
            model.quickCapturePresented = true
            model.deploySite()
            #expect(model.resumeQuestion == nil)

            model.quickCapturePresented = false
            model.sheetDidClose()
            try await waitUntil("the question") { model.resumeQuestion != nil }
            #expect(!model.deploy.tokenPromptPresented)
        }
    }
}
