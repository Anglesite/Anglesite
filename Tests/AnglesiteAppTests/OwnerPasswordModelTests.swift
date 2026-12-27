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
        #expect(!model.couldNotRead)
    }

    @Test("a password that can't be read isn't shown as a missing one, and the owner can try again")
    func cannotRead() throws {
        final class Lockable: SecretStore, @unchecked Sendable {
            struct Locked: Error {}
            let store = InMemorySecretStore()
            var isLocked = true
            func read(account: String) throws -> String? {
                if isLocked { throw Locked() }
                return try store.read(account: account)
            }
            func write(_ value: String, account: String) throws { try store.write(value, account: account) }
            func delete(account: String) throws { try store.delete(account: account) }
        }
        let store = Lockable()
        try OwnerSignIn.didSend(password: "published", siteID: "s", secretStore: store.store)
        let model = OwnerPasswordModel(siteID: "s", store: store)
        model.load()
        #expect(model.couldNotRead)
        #expect(model.failure != nil)

        store.isLocked = false
        model.load()
        #expect(!model.couldNotRead)
        #expect(model.failure == nil)
        #expect(model.password?.value == "published")
    }

    @Test("the box shows while the site's sign-in is on, also when only another feature needs it", arguments: [
        ([], false),
        ([WorkerComposition.indieauthWorkerID], true),
        ([WorkerComposition.micropubWorkerID], true),
        ([WorkerComposition.webmentionWorkerID], false),
    ] as [([String], Bool)])
    func visibility(active: [String], isShown: Bool) async throws {
        let (model, directory) = try await makeSettings(active: active, store: InMemorySecretStore())
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(model.ownerSignInActive == isShown)
    }

    @Test("the setting for posting apps shows while they can sign in, also when only another feature brings Micropub (#1237)", arguments: [
        ([], false),
        ([WorkerComposition.micropubWorkerID], true),
        ([WorkerComposition.atprotoSignInWorkerID], true),
        ([WorkerComposition.webmentionWorkerID], false),
    ] as [([String], Bool)])
    func postingAppsVisibility(active: [String], isShown: Bool) async throws {
        let (model, directory) = try await makeSettings(active: active, store: InMemorySecretStore())
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(model.postingAppsActive == isShown)
    }

    @Test("the box has this Mac's password when the owner turns on a feature that needs it")
    func turnedOnWithTheTabOpen() async throws {
        let store = InMemorySecretStore()
        try OwnerSignIn.didSend(password: "published", siteID: "s", secretStore: store)
        let (model, directory) = try await makeSettings(active: [], store: store)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!model.ownerSignInActive)

        await model.setWorkerActive(WorkerComposition.micropubWorkerID, isOn: true)

        #expect(model.ownerSignInActive)
        #expect(model.ownerPassword.password == .init(value: "published", isPublished: true))
    }

    @Test("the box follows a publish that ends while it shows")
    func followsPublish() async throws {
        let store = InMemorySecretStore()
        let (settings, directory) = try await makeSettings(
            active: [WorkerComposition.indieauthWorkerID], store: store)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(settings.ownerPassword.password == nil)
        let window = SiteWindowModel(
            contentGraph: SiteContentGraph(), knowledgeIndex: SiteKnowledgeIndex(), semanticRanker: nil,
            conventionsEngine: ProjectConventionsEngine(), runtimeFactory: NeverStartedSiteRuntimeFactory(),
            contentIndexerStore: ContentIndexerStore())
        window.activeEditor = .plist(settings)

        try OwnerSignIn.didSend(password: "published", siteID: "s", secretStore: store)
        window.publishDidEnd()

        #expect(settings.ownerPassword.password == .init(value: "published", isPublished: true))
    }

    /// The settings of a site with the workers `active` on, as the Workers tab has just loaded them.
    private func makeSettings(
        active: [String], store: any SecretStore
    ) async throws -> (model: PlistEditorModel, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OwnerPasswordModelTests-\(UUID().uuidString)", isDirectory: true)
        let config = directory.appendingPathComponent("Config")
        for folder in [directory, config] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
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
            worker(WorkerComposition.atprotoSignInWorkerID, []),
        ]
        let model = PlistEditorModel(
            file: FileRef(url: directory.appendingPathComponent("Info.plist"), group: .metadata, name: "Info.plist"),
            websiteTitle: "My Test Site", sourceDirectory: directory, configDirectory: config, siteID: "s",
            workerCatalogProvider: { catalog },
            ownerPassword: OwnerPasswordModel(siteID: "s", store: store))

        await model.loadWorkers()
        return (model, directory)
    }
}
