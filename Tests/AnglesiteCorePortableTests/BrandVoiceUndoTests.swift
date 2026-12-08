import Foundation
import Testing
@testable import AnglesiteCore

/// #2358: an accepted assistant brand-voice save is one Undo step. The answers live in app state
/// (the conventions engine and `Config/conventions.json`), so the undo snapshots both.
@Suite("BrandVoiceUndo")
struct BrandVoiceUndoTests {
    private actor Steps {
        private(set) var recorded: [(before: BrandVoiceUndo.Snapshot, after: BrandVoiceUndo.Snapshot)] = []
        func add(_ before: BrandVoiceUndo.Snapshot, _ after: BrandVoiceUndo.Snapshot) { recorded.append((before, after)) }
    }

    private let answers = BrandVoiceAnswers(
        audience: "home cooks", toneWords: ["warm"], brandTerms: ["Anglesite"], avoidPhrases: [])

    private func makeConfig() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brand-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("a first save undoes to no conventions at all, and redoes to the saved answers")
    func firstSaveUndoesToNothing() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let steps = Steps()
        let apply = BrandVoiceUndo.wrap(
            { _ in await BrandVoiceWriter.save(self.answers, engine: engine, store: store, siteID: "s") },
            engine: engine, store: store, siteID: "s",
            register: { before, after in await steps.add(before, after) })

        #expect(await apply(""))

        let recorded = await steps.recorded
        #expect(recorded.count == 1)
        let step = try #require(recorded.first)
        #expect(step.before == BrandVoiceUndo.Snapshot(engine: nil, stored: nil))
        #expect(step.after.stored != nil)

        await BrandVoiceUndo.restore(step.before, engine: engine, store: store, siteID: "s")
        #expect(await engine.conventions(siteID: "s") == nil)
        #expect(await store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: config.appendingPathComponent("conventions.json").path))

        await BrandVoiceUndo.restore(step.after, engine: engine, store: store, siteID: "s")
        #expect(await BrandVoiceUndo.capture(engine: engine, store: store, siteID: "s") == step.after)
    }

    @Test("undo puts back the earlier conventions, even with the engine already loaded")
    func undoRestoresEarlierConventions() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let earlier = BrandVoiceAnswers(audience: "students", toneWords: [], brandTerms: [], avoidPhrases: [])
        await BrandVoiceWriter.save(earlier, engine: engine, store: store, siteID: "s")
        let before = await BrandVoiceUndo.capture(engine: engine, store: store, siteID: "s")
        let steps = Steps()
        let apply = BrandVoiceUndo.wrap(
            { _ in await BrandVoiceWriter.save(self.answers, engine: engine, store: store, siteID: "s") },
            engine: engine, store: store, siteID: "s",
            register: { before, after in await steps.add(before, after) })

        _ = await apply("")
        let step = try #require(await steps.recorded.first)
        #expect(step.before == before)

        await BrandVoiceUndo.restore(step.before, engine: engine, store: store, siteID: "s")
        #expect(await BrandVoiceUndo.capture(engine: engine, store: store, siteID: "s") == before)
    }

    @Test("a save that changes nothing records no step")
    func unchangedRecordsNothing() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let steps = Steps()
        let apply = BrandVoiceUndo.wrap(
            { _ in false }, engine: engine, store: store, siteID: "s",
            register: { before, after in await steps.add(before, after) })

        #expect(await apply("") == false)
        #expect(await steps.recorded.isEmpty)
    }
}
