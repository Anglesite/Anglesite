import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("The Site Owner Password box (#2707)")
@MainActor
struct OwnerPasswordModelTests {
    @Test("it shows this Mac's password, and a new one that waits for a publish")
    func showAndReplace() throws {
        let store = InMemorySecretStore()
        let model = OwnerPasswordModel(siteID: "s", store: store)
        model.load()
        #expect(model.password == nil)

        try OwnerSignIn.didSend(password: "published", siteID: "s", secretStore: store)
        model.load()
        #expect(model.password == .init(value: "published", isPublished: true))

        model.makeNew()
        let made = try #require(model.password)
        #expect(made.value != "published")
        #expect(!made.isPublished)
        #expect(model.failure == nil)
        #expect(try OwnerSignIn.password(siteID: "s", secretStore: store) == made)
        #expect(try OwnerSignIn.password(siteID: "another", secretStore: store) == nil)
    }

    @Test("a store that can't save says so, and shows no password that the site won't get")
    func cannotSave() {
        let model = OwnerPasswordModel(siteID: "s", store: UnavailableSecretStore())
        model.makeNew()
        #expect(model.password == nil)
        #expect(model.failure != nil)
    }

    @Test("the box shows while the site's sign-in is on, also when only another feature needs it", arguments: [
        ([], false),
        ([WorkerComposition.indieauthWorkerID], true),
        ([WorkerComposition.micropubWorkerID], true),
        ([WorkerComposition.webmentionWorkerID], false),
    ] as [([String], Bool)])
    func visibility(active: [String], isShown: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OwnerPasswordModelTests-\(UUID().uuidString)", isDirectory: true)
        let config = directory.appendingPathComponent("Config")
        for folder in [directory, config] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        try await SiteConfigStore(configDirectory: config).save(SiteSettings(activeWorkerIDs: active))
        let worker = { (id: String, requires: [String]) in
            WorkerDescriptor(
                id: id, displayName: id, description: "", group: "social", binding: .settingsActivated,
                resources: .init(needsD1: true, needsKV: false, needsR2: false), requires: requires)
        }
        let catalog = [
            worker(WorkerComposition.indieauthWorkerID, []),
            worker(WorkerComposition.micropubWorkerID, [WorkerComposition.indieauthWorkerID]),
            worker(WorkerComposition.webmentionWorkerID, []),
        ]
        let model = PlistEditorModel(
            file: FileRef(url: directory.appendingPathComponent("Info.plist"), group: .metadata, name: "Info.plist"),
            websiteTitle: "My Test Site", sourceDirectory: directory, configDirectory: config, siteID: "s",
            workerCatalogProvider: { catalog },
            ownerPassword: OwnerPasswordModel(siteID: "s", store: InMemorySecretStore()))

        await model.loadWorkers()

        #expect(model.ownerSignInActive == isShown)
    }
}
