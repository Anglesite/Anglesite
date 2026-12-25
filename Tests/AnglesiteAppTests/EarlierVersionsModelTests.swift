import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteAppCore

/// The Earlier Versions sheet while a version has to be built again (#2483).
@Suite("EarlierVersionsModel")
@MainActor
struct EarlierVersionsModelTests {
    private func openModel() async throws -> (EarlierVersionsModel, URL) {
        let config = FileManager.default.temporaryDirectory
            .appendingPathComponent("earlier-versions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let store = PublishHistoryStore(configDirectory: config)
        for (id, seconds) in [("v1", 0.0), ("v2", 60)] {
            try await store.append(
                PublishHistoryEntry(versionID: id, deploymentID: "d-\(id)", publishedAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), origin: .edit),
                manifest: ["/index.html": .init(hash: id, size: 1)])
        }
        let model = EarlierVersionsModel()
        await model.open(configDirectory: config)
        model.selection = "v1"
        return (model, config)
    }

    @Test("the sheet says that a version is being built again while that runs, and that it was once it's live")
    func rebuilds() async throws {
        let (model, config) = try await openModel()
        defer { try? FileManager.default.removeItem(at: config) }
        var states: [EarlierVersion.ID?] = []
        model.performGoBack = { entry, _, onRebuild in
            states.append(model.rebuildingID)
            onRebuild()
            // The list stays usable, and the note stays with the row it is about.
            model.selection = "v2"
            states.append(model.rebuildingID)
            _ = try? await PublishHistoryStore(configDirectory: config).append(
                PublishHistoryEntry(
                    versionID: "v3", deploymentID: "d-v3", publishedAt: Date(timeIntervalSince1970: 1_800_000_120),
                    origin: .wentBack, restoredFrom: entry.versionID),
                manifest: ["/index.html": .init(hash: "rebuilt", size: 1)])
            return nil
        }

        await model.goBackToSelection()

        #expect(states == [nil, "v1"])
        #expect(model.rebuildingID == nil)
        #expect(!model.isGoingBack)
        #expect(model.liveRow?.id == "v1")
        #expect(model.liveRow?.isRebuilt == true)
    }

    @Test("a build that fails clears the note, and says why beside the version it was for")
    func rebuildFails() async throws {
        let (model, config) = try await openModel()
        defer { try? FileManager.default.removeItem(at: config) }
        model.performGoBack = { _, _, onRebuild in
            onRebuild()
            model.selection = "v2"
            return .rebuildFailed
        }

        await model.goBackToSelection()

        #expect(model.rebuildingID == nil)
        #expect(model.failure == .rebuildFailed)
        #expect(model.failedID == "v1")
        #expect(model.selection == "v1")
        #expect(model.liveRow?.id == "v2")
        #expect(model.liveRow?.isRebuilt == false)
    }

    @Test("a failure shows the sheet again when the owner closed it meanwhile")
    func failsWhileClosed() async throws {
        let (model, config) = try await openModel()
        defer { try? FileManager.default.removeItem(at: config) }
        model.performGoBack = { _, _, onRebuild in
            onRebuild()
            model.close()
            return .rebuildRefused
        }

        await model.goBackToSelection()

        #expect(model.sheetPresented)
        #expect(model.failure == .rebuildRefused)
        #expect(model.selection == "v1")

        // Seen, so opening the sheet another time starts fresh.
        model.close()
        await model.open(configDirectory: config)
        #expect(model.failure == nil)
        #expect(model.selection == "v2")
    }

    @Test("opening the sheet during a rebuild shows the version that is being built")
    func opensDuringRebuild() async throws {
        let (model, config) = try await openModel()
        defer { try? FileManager.default.removeItem(at: config) }
        model.performGoBack = { _, _, onRebuild in
            onRebuild()
            model.close()
            await model.open(configDirectory: config)
            #expect(model.selection == "v1")
            #expect(model.rebuildingID == "v1")
            return .rebuildFailed
        }

        await model.goBackToSelection()

        #expect(model.failedID == "v1")
    }
}
