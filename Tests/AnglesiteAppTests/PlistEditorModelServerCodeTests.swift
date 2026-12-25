import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// #2773: turning on a feature that needs a Worker, on a site that has none.
@Suite("PlistEditorModel server code (#2773)")
@MainActor
struct PlistEditorModelServerCodeTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    private static let pod = WorkerDescriptor(
        id: "solid-pod", displayName: "Solid Pod", description: "Personal data store",
        group: "storage", binding: .settingsActivated,
        resources: WorkerDescriptor.Resources(needsD1: false, needsKV: true, needsR2: true))

    @MainActor private final class Calls {
        var names: [String] = []
    }

    private struct Fixture {
        let model: PlistEditorModel
        let source: URL
        let config: URL
        let calls: Calls

        @MainActor var podIsOn: Bool {
            model.workerGroups.flatMap(\.rows).first { $0.id == "solid-pod" }?.status == .settingsActivated(isOn: true)
        }
    }

    /// A site with today's packages and settings and a `worker/tsconfig.json` of its own, less
    /// what `changes` replaces.
    private func makeFixture(_ changes: [String: String] = [:]) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelServerCodeTests-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let config = root.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("worker"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        var files = ["Info.plist": "<plist version=\"1.0\"><dict/></plist>\n", "worker/tsconfig.json": "{}\n"]
        for name in ["package.json", "tsconfig.json"] {
            files[name] = try String(contentsOf: Self.template.appendingPathComponent(name), encoding: .utf8)
        }
        files.merge(changes) { _, new in new }
        for (path, text) in files {
            try text.write(to: source.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try CommittedFiles.start(in: source)
        let calls = Calls()
        let model = PlistEditorModel(
            file: FileRef(url: source.appendingPathComponent("Info.plist"), group: .metadata, name: "Info.plist"),
            websiteTitle: "Blog", sourceDirectory: source, configDirectory: config,
            workerCatalogProvider: { [pod = Self.pod] in [pod] },
            onActiveWorkersChanged: { _ in calls.names.append("workers") },
            templateDirectory: Self.template,
            onServerCodeAdded: { calls.names.append("code") })
        await model.loadWorkers()
        return Fixture(model: model, source: source, config: config, calls: calls)
    }

    private func activeWorkers(_ fixture: Fixture) async throws -> [String]? {
        try await SiteConfigStore(configDirectory: fixture.config).load().activeWorkerIDs
    }

    @Test("the feature waits for the owner's answer, and a yes adds the code and turns it on")
    func yes() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.source.deletingLastPathComponent()) }
        #expect(fixture.model.needsServerCode)

        await fixture.model.setFeature(.worker(id: "solid-pod"), isOn: true)

        let offer = try #require(fixture.model.serverCodeOffer)
        #expect(offer == .init(feature: .worker(id: "solid-pod"), replacing: ["worker/tsconfig.json"]))
        #expect(PlistEditorModel.serverCodeMessage(for: offer).contains("worker/tsconfig.json"))
        #expect(!fixture.podIsOn)
        #expect(try await activeWorkers(fixture) == nil)

        await fixture.model.addServerCode(offer)

        #expect(fixture.model.workersError == nil)
        #expect(fixture.model.serverCodeOffer == nil)
        #expect(!fixture.model.needsServerCode)
        #expect(fixture.podIsOn)
        #expect(try await activeWorkers(fixture) == ["solid-pod"])
        // The preview gets the code before it starts the Worker.
        #expect(fixture.calls.names == ["code", "workers"])
        #expect(StaticSiteWorker.addition(sourceDirectory: fixture.source, templateDirectory: Self.template) == .notNeeded)
    }

    @Test("a no leaves the site and the feature as they are")
    func no() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.source.deletingLastPathComponent()) }

        await fixture.model.setFeature(.inboxCapture, isOn: true)
        #expect(fixture.model.serverCodeOffer?.feature == .inboxCapture)
        fixture.model.dismissServerCodeOffer()

        #expect(fixture.model.serverCodeOffer == nil)
        #expect(!fixture.model.inboxCaptureEnabled)
        #expect(fixture.model.needsServerCode)
        #expect(!FileManager.default.fileExists(atPath: fixture.source.appendingPathComponent("worker/worker.ts").path))
        #expect(fixture.calls.names.isEmpty)
    }

    @Test("a site that can't run the code gets the reason in place of the question")
    func blocked() async throws {
        let fixture = try await makeFixture(["tsconfig.json": "{ \"exclude\": \"packs\" }\n"])
        defer { try? FileManager.default.removeItem(at: fixture.source.deletingLastPathComponent()) }

        await fixture.model.setFeature(.worker(id: "solid-pod"), isOn: true)

        #expect(fixture.model.serverCodeOffer == nil)
        #expect(fixture.model.workersError?.contains("build settings") == true)
        #expect(fixture.model.workersErrorDetail?.contains("tsconfig.json") == true)
        #expect(!fixture.podIsOn)
        // Off always works.
        await fixture.model.setFeature(.worker(id: "solid-pod"), isOn: false)
        #expect(fixture.model.workersError == nil)
    }

    @Test("the button adds the code for a feature that is on already")
    func button() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.source.deletingLastPathComponent()) }

        fixture.model.offerServerCode()
        let offer = try #require(fixture.model.serverCodeOffer)
        #expect(offer.feature == nil)
        await fixture.model.addServerCode(offer)

        #expect(!fixture.model.needsServerCode)
        // The preview starts the features that couldn't run before.
        #expect(fixture.calls.names == ["code", "workers"])
    }
}
