import Foundation
import Testing
@testable import AnglesiteCore

/// #2358/#2398: an accepted assistant brand-voice save is one Undo step. The answers live in app
/// state (the conventions engine and `Config/conventions.json`). The undo puts back only the
/// brand-voice fields the save changed, so later changes to other fields are kept.
@Suite("BrandVoiceUndo")
struct BrandVoiceUndoTests {
    private actor Changes {
        private(set) var recorded: [BrandVoiceUndo.Change] = []
        func add(_ change: BrandVoiceUndo.Change) { recorded.append(change) }
    }

    private let answers = BrandVoiceAnswers(
        audience: "home cooks", toneWords: ["warm"], brandTerms: [], avoidPhrases: [])

    private func makeConfig() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brand-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func wrapSave(
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, changes: Changes
    ) -> @Sendable (String) async -> Bool {
        let answers = self.answers
        return BrandVoiceUndo.wrap(
            { _ in await BrandVoiceWriter.save(answers, engine: engine, store: store, siteID: "s") },
            engine: engine, store: store, siteID: "s",
            register: { change in await changes.add(change) })
    }

    @Test("a save records only the fields it changed")
    func recordsChangedFields() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let changes = Changes()

        #expect(await wrapSave(engine: engine, store: store, changes: changes)(""))

        let change = try #require(await changes.recorded.first)
        #expect(change.fields == [.audience, .toneDescriptors])
        #expect(change.before.audience.value == "")
        #expect(change.after.audience.value == "home cooks")
        #expect(change.after.audience.isOverridden)
    }

    @Test("undo puts back the changed fields and keeps a later change to another field")
    func undoKeepsLaterChanges() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let changes = Changes()
        _ = await wrapSave(engine: engine, store: store, changes: changes)("")
        let change = try #require(await changes.recorded.first)

        // The owner sets brand terms in the Style Guide after the save.
        await engine.applyOverride(siteID: "s", value: .brandTerms(["Anglesite"]))

        #expect(await BrandVoiceUndo.restore(
            change.before, expecting: change.after, fields: change.fields, engine: engine, store: store, siteID: "s"))
        let undone = try #require(await engine.conventions(siteID: "s"))
        #expect(undone.writing.audience == change.before.audience)
        #expect(undone.writing.toneDescriptors == change.before.toneDescriptors)
        #expect(undone.writing.brandTerms.value == ["Anglesite"])
        #expect(await store.load() == undone)

        #expect(await BrandVoiceUndo.restore(
            change.after, expecting: change.before, fields: change.fields, engine: engine, store: store, siteID: "s"))
        let redone = try #require(await engine.conventions(siteID: "s"))
        #expect(redone.writing.audience.value == "home cooks")
        #expect(redone.writing.brandTerms.value == ["Anglesite"])
    }

    @Test("a restore whose write fails reports it, so ⌘Z re-arms")
    func failedWriteReported() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        // A file where the Config folder should be: the store can't write under it.
        let blocked = config.appendingPathComponent("blocked")
        try "x".write(to: blocked, atomically: true, encoding: .utf8)
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: blocked)
        let fields = BrandVoiceUndo.Fields(.empty)

        #expect(await BrandVoiceUndo.restore(
            fields, expecting: fields, fields: [.audience], engine: engine, store: store, siteID: "s") == false)
    }

    @Test("undo and redo keep a later change to the same field (#2403 review)")
    func laterSameFieldChangeKept() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let changes = Changes()
        _ = await wrapSave(engine: engine, store: store, changes: changes)("")
        let change = try #require(await changes.recorded.first)

        // The owner changes the tone words in the Style Guide after the save.
        await engine.applyOverride(siteID: "s", value: .toneDescriptors(["direct"]))

        #expect(await BrandVoiceUndo.restore(
            change.before, expecting: change.after, fields: change.fields, engine: engine, store: store, siteID: "s"))
        let undone = try #require(await engine.conventions(siteID: "s"))
        #expect(undone.writing.audience == change.before.audience)
        #expect(undone.writing.toneDescriptors.value == ["direct"])

        // After Undo, the owner sets the audience; Redo must not overwrite it.
        await engine.applyOverride(siteID: "s", value: .audience("bakers"))
        #expect(await BrandVoiceUndo.restore(
            change.after, expecting: change.before, fields: change.fields, engine: engine, store: store, siteID: "s"))
        let redone = try #require(await engine.conventions(siteID: "s"))
        #expect(redone.writing.audience.value == "bakers")
        #expect(redone.writing.toneDescriptors.value == ["direct"])
    }

    @Test("a change outside the saved answers is not part of the step (#2403 review)")
    func limitedToSavedFields() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let changes = Changes()
        let answers = self.answers
        #expect(BrandVoiceUndo.savedFields(answers) == [.audience, .toneDescriptors])
        let apply = BrandVoiceUndo.wrap(
            { _ in
                let saved = await BrandVoiceWriter.save(answers, engine: engine, store: store, siteID: "s")
                // A rebuild lands while the save runs and changes another field.
                await engine.applyOverride(siteID: "s", value: .brandTerms(["Anglesite"]))
                return saved
            },
            engine: engine, store: store, siteID: "s", limitTo: BrandVoiceUndo.savedFields(answers),
            register: { change in await changes.add(change) })

        #expect(await apply(""))
        let change = try #require(await changes.recorded.first)
        #expect(change.fields == [.audience, .toneDescriptors])
    }

    @Test("undo of a first save leaves stored conventions with the brand voice unset")
    func undoOfFirstSave() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let changes = Changes()
        #expect(await store.load() == nil)
        _ = await wrapSave(engine: engine, store: store, changes: changes)("")
        let change = try #require(await changes.recorded.first)

        #expect(await BrandVoiceUndo.restore(
            change.before, expecting: change.after, fields: change.fields, engine: engine, store: store, siteID: "s"))
        let stored = try #require(await store.load())
        #expect(BrandVoiceUndo.Fields(stored) == BrandVoiceUndo.Fields(.empty))
    }

    @Test("a save that changes nothing records no step")
    func unchangedRecordsNothing() async throws {
        let config = try makeConfig()
        defer { try? FileManager.default.removeItem(at: config) }
        let engine = ProjectConventionsEngine()
        let store = ProjectConventionsStore(configDirectory: config)
        let changes = Changes()
        let apply = BrandVoiceUndo.wrap(
            { _ in false }, engine: engine, store: store, siteID: "s",
            register: { change in await changes.add(change) })

        #expect(await apply("") == false)
        #expect(await changes.recorded.isEmpty)
    }
}
