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

    /// Makes `directory` a repository with one commit, and returns that commit.
    private func commitFiles(in directory: URL) throws -> String {
        func git(_ arguments: String...) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
            process.currentDirectoryURL = directory
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try Data("home".utf8).write(to: directory.appendingPathComponent("index.txt"))
        _ = try git("init", "-q", "-b", "main")
        _ = try git("add", "-A")
        _ = try git("commit", "-q", "-m", "v1")
        return try git("rev-parse", "HEAD")
    }

    /// Runs `body` with a model whose site is open, ready to publish, and paused, with `history`
    /// as its publishes. With `builtFromCurrentFiles`, the newest publish was built from the commit
    /// the site's files are at, so there's no newer work.
    private func withPausedSite(
        _ history: [PublishHistoryEntry], builtFromCurrentFiles: Bool = false,
        _ body: @MainActor (SiteWindowModel) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("publish-after-going-back-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("Test.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "Test")
        let site = SiteStore.Site(
            id: "publish-after-going-back-\(UUID().uuidString)", name: "Test", packageURL: packageURL,
            isValid: true, missingSentinels: [], lastSeen: Date(), bookmarkData: nil)
        var history = history
        if builtFromCurrentFiles {
            history[history.count - 1].sourceCommit = try commitFiles(in: site.sourceDirectory)
        }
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
        model.publishing.start(for: CurrentSite(site))
        defer { model.publishing.stop() }
        try await waitUntil("the site to be ready and paused") { model.canRunDeploy && model.publishing.isPublishingPaused }

        try await body(model)
    }

    @Test("Publish Site asks first, and publishes when the owner chooses their newer changes")
    func asksFirst() async throws {
        try await withPausedSite(wentBack) { model in
            model.publishing.deploySite()
            try await waitUntil("the question") { model.publishing.resumeQuestion != nil }

            let question = try #require(model.publishing.resumeQuestion)
            #expect(question.liveVersionDate == Self.monday, "names the version visitors see, not the copy")
            #expect(question.publishesSite)
            #expect(!model.deploy.tokenPromptPresented, "nothing is published before the answer")

            model.publishing.publishNewerChanges(question)
            try await waitUntil("the publish") { model.deploy.tokenPromptPresented }
            #expect(model.publishing.resumeQuestion == nil)
        }
    }

    @Test("a plain pause publishes without asking")
    func plainPause() async throws {
        try await withPausedSite([entry("v1"), entry("v2")]) { model in
            model.publishing.deploySite()
            try await waitUntil("the publish") { model.deploy.tokenPromptPresented }
            #expect(model.publishing.resumeQuestion == nil)
        }
    }

    @Test("gone back, but with no newer work, publishes without asking")
    func noNewerWork() async throws {
        try await withPausedSite(wentBack, builtFromCurrentFiles: true) { model in
            model.publishing.deploySite()
            try await waitUntil("the publish") { model.deploy.tokenPromptPresented }
            #expect(model.publishing.resumeQuestion == nil)
        }
    }

    @Test("with a sheet open, the question waits until it closes", arguments: [true, false])
    func waitsForSheet(publishesSite: Bool) async throws {
        try await withPausedSite(wentBack) { model in
            var sheetShowing = true
            var checked = false
            model.publishing.isSheetShowing = { checked = true; return sheetShowing }
            if publishesSite { model.publishing.deploySite() } else { model.publishing.resumePublishing() }
            try await waitUntil("the sheet check") { checked }
            #expect(model.publishing.resumeQuestion == nil)
            #expect(!model.deploy.tokenPromptPresented)

            sheetShowing = false
            // Again on each pass: the command that is still finishing ignores a repeat.
            try await waitUntil("the question") {
                model.publishing.sheetDidClose()
                return model.publishing.resumeQuestion != nil
            }
            #expect(model.publishing.resumeQuestion?.publishesSite == publishesSite)
            #expect(!model.deploy.tokenPromptPresented)
        }
    }

    @Test("an A/B test can't start its publish while the question might be asked")
    func experimentStart() async throws {
        try await withPausedSite(wentBack) { model in
            let source = try #require(model.site).sourceDirectory
            #expect(model.publishing.publishSiteMayAskFirst, "also before the history has been read")
            let reason = try #require(model.publishing.experimentPublishUnavailableReason(sourceDirectory: source))
            #expect(reason.contains("earlier version"))
        }
        try await withPausedSite([entry("v1"), entry("v2")]) { model in
            try await waitUntil("the history to be read") { !model.publishing.publishSiteMayAskFirst }
        }
    }
}
