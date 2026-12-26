import AnglesiteCore
import AnglesiteSiteModel
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore

/// The Share a Draft sheet (#2781).
@Suite("ShareDraftModel (#2781)", .timeLimit(.minutes(1)))
@MainActor
struct ShareDraftModelTests {
    private static func draft(_ id: String) -> SharedDraft {
        SharedDraft(id: id, url: URL(string: "https://\(id)-site.example.workers.dev"), sharedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private static func actions(
        list: Result<[SharedDraft], DraftSharing.Failure> = .success([draft("old")]),
        share: @escaping @MainActor () async -> Result<SharedDraft, DraftSharing.Failure> = { .success(draft("new")) },
        delete: @escaping @MainActor (SharedDraft.ID) async -> DraftSharing.Failure? = { _ in nil }
    ) -> ShareDraftModel.Actions {
        .init(list: { list }, share: share, delete: delete)
    }

    private func openModel(_ actions: ShareDraftModel.Actions) async throws -> ShareDraftModel {
        let model = ShareDraftModel()
        model.open(actions: actions)
        try await waitUntil("the drafts to be read") { !model.isLoading && (model.drafts != nil || model.failure != nil) }
        return model
    }

    @MainActor
    private final class Connection {
        var isOnline = false
    }

    @Test("a new draft comes first in the list, and the sheet is there to show it")
    func shares() async throws {
        let model = ShareDraftModel()
        model.open(actions: Self.actions(share: {
            #expect(model.isSharing)
            #expect(!model.canShare)
            model.sheetPresented = false
            return .success(Self.draft("new"))
        }))
        try await waitUntil("the drafts to be read") { model.drafts != nil }

        await model.share()

        #expect(model.drafts?.map(\.id) == ["new", "old"])
        #expect(model.newDraft?.id == "new")
        #expect(model.sheetPresented)
        #expect(model.canShare)
    }

    @Test("a failure says why and keeps the list, and the next attempt clears it")
    func fails() async throws {
        let connection = Connection()
        let model = try await openModel(Self.actions(share: {
            connection.isOnline ? .success(Self.draft("new")) : .failure(.offline)
        }))
        await model.share()
        #expect(model.failure == .offline)
        #expect(model.drafts?.map(\.id) == ["old"])
        connection.isOnline = true
        await model.share()
        #expect(model.failure == nil)
        #expect(model.newDraft?.id == "new")
    }

    @Test("a new draft isn't shown as the only one when the older ones couldn't be read")
    func sharesWithAnUnreadList() async throws {
        let connection = Connection()
        let model = ShareDraftModel()
        model.open(actions: .init(
            list: { connection.isOnline ? .success([Self.draft("new"), Self.draft("old")]) : .failure(.offline) },
            share: { .success(Self.draft("new")) }, delete: { _ in nil }))
        try await waitUntil("the drafts to be asked for") { model.failure == .offline }
        await model.share()
        #expect(model.newDraft?.id == "new")
        #expect(model.drafts == nil)
        #expect(model.failure == .offline)

        connection.isOnline = true
        await model.share()
        #expect(model.drafts?.map(\.id) == ["new", "old"])
        #expect(model.newDraft?.id == "new")
    }

    @Test("a site that moved away from Cloudflare can still delete its old drafts, and make no new one")
    func movedAway() async throws {
        let model = ShareDraftModel()
        model.open(actions: Self.actions(), newDraftRefusal: .notOnCloudflare)
        try await waitUntil("the drafts to be read") { model.drafts != nil }
        #expect(model.unavailable == nil)
        #expect(!model.canShare)
        await model.delete(Self.draft("old"))
        #expect(model.unavailable == .notOnCloudflare)

        let never = ShareDraftModel()
        never.open(actions: Self.actions(list: .failure(.notPublished)), newDraftRefusal: .notOnCloudflare)
        try await waitUntil("the drafts to be asked for") { never.failure != nil }
        #expect(never.unavailable == .notOnCloudflare)
    }

    @Test("Stop works until the upload starts, and a stopped draft is no failure")
    func stops() async throws {
        let model = try await openModel(Self.actions(share: {
            let gate = PublishCancellation.current
            gate?.openForCancel()
            try? await waitUntil("Stop") { gate?.isCanceled == true }
            #expect(Task.isCancelled)
            return .failure(.canceled)
        }))
        let sharing = Task { await model.share() }
        try await waitUntil("the draft to start") { model.isSharing }
        #expect(model.canStop)
        model.stop()
        await sharing.value
        #expect(model.failure == nil)
        #expect(!model.isSharing)

        let committed = ShareDraftModel()
        committed.open(actions: Self.actions(share: {
            #expect(PublishCancellation.current?.commitToPublish() == true)
            try? await waitUntil("Stop to go away") { !committed.canStop }
            committed.stop()
            #expect(!Task.isCancelled)
            return .success(Self.draft("new"))
        }))
        try await waitUntil("the drafts to be read") { committed.drafts != nil }
        await committed.share()
        #expect(committed.newDraft?.id == "new")
    }

    @Test("a deleted draft leaves the list, and one that couldn't be deleted stays")
    func deletes() async throws {
        let deleting = try await openModel(Self.actions())
        await deleting.delete(Self.draft("old"))
        #expect(deleting.drafts == [])

        let failing = try await openModel(Self.actions(delete: { _ in .signInNeeded }))
        await failing.delete(Self.draft("old"))
        #expect(failing.drafts?.map(\.id) == ["old"])
        #expect(failing.failure == .signInNeeded)
        #expect(failing.deletingID == nil)
    }

    @Test("a site that can't have drafts says so, and offers none",
          arguments: [DraftSharing.Failure.emDashSite, .notOnCloudflare, .notPublished])
    func unavailable(failure: DraftSharing.Failure) async throws {
        let model = try await openModel(Self.actions(list: .failure(failure), share: {
            Issue.record("nothing may be shared")
            return .failure(.offline)
        }))
        #expect(model.unavailable == failure)
        #expect(!model.canShare)
        await model.share()
    }

    // MARK: DeployModel

    /// A published site that `model` would share, whose sign-in is read by `token`.
    private func deployModel(
        token: @escaping CloudflareDeployTarget.TokenSource
    ) async throws -> (DeployModel, DraftSharing.Site) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-draft-\(UUID().uuidString)", isDirectory: true)
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: directory.appendingPathExtension("anglesite"), displayName: "News", kind: .anglesite)
        try CloudflareConfigFile.write("    name: \"news\",\n", configDirectory: package.configURL)
        try await SiteConfigStore(configDirectory: package.configURL).update { @Sendable in $0.workerDeployed = true }
        let model = DeployModel(
            command: DeployCommand(target: CloudflareDeployTarget(tokenSource: token)), logCenter: LogCenter(),
            tokenAvailabilityOverride: { true }, workerCatalog: { [] })
        return (model, .init(id: "s", sourceDirectory: package.sourceURL, configDirectory: package.configURL))
    }

    @Test("a draft waits for the preview and for other work")
    func notReady() async throws {
        let (model, site) = try await deployModel(token: {
            Issue.record("the sign-in isn't needed yet")
            return nil
        })
        let control = FakeLocalContainerControl()
        #expect(await model.shareDraft(of: site, containerControlProvider: { nil }, isOtherWorkRunning: { false })
            == .failure(.notReady))
        #expect(await model.shareDraft(
            of: site, containerControlProvider: { (siteID: "s", control: control) }, isOtherWorkRunning: { true }) == .failure(.notReady))
        #expect(!model.isRunning)
    }

    /// Looks at the model in the middle of its work.
    @MainActor
    private final class Probe {
        var model: DeployModel?
        private(set) var wasRunning: Bool?
        private(set) var wasChangingLiveSite: Bool?

        func look() {
            wasRunning = model?.isRunning
            wasChangingLiveSite = model?.isChangingLiveSite
        }
    }

    @Test("while a draft is made, a publish waits, and the site doesn't read as publishing")
    func holdsOffPublishing() async throws {
        let probe = Probe()
        let (model, site) = try await deployModel(token: {
            await probe.look()
            return nil
        })
        probe.model = model
        let control = FakeLocalContainerControl()

        let result = await model.shareDraft(
            of: site, containerControlProvider: { (siteID: "s", control: control) }, isOtherWorkRunning: { false })

        #expect(result == .failure(.signInNeeded))
        #expect(probe.wasRunning == true)
        #expect(probe.wasChangingLiveSite == false)
        #expect(!model.isRunning)
    }
}
