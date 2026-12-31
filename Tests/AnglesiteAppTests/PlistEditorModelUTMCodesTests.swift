import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("PlistEditorModel UTM codes (#1092)")
@MainActor
struct PlistEditorModelUTMCodesTests {
    private static let emptyPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict/></plist>
        """

    private func makeModel(
        commitSettings: SettingsCommitter.Commit? = nil
    ) throws -> PlistEditorModel {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelUTMCodesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plistURL = dir.appendingPathComponent("Info.plist")
        try Self.emptyPlist.write(to: plistURL, atomically: true, encoding: .utf8)
        let file = FileRef(url: plistURL, group: .metadata, name: "Info.plist")
        return PlistEditorModel(file: file, websiteTitle: "Test Site", sourceDirectory: dir, commitSettings: commitSettings)
    }

    @Test("load() populates utmCampaigns from utm-codes.json, empty when absent")
    func loadPopulatesEmpty() async throws {
        let model = try makeModel()
        await model.load()
        #expect(model.utmCampaigns.isEmpty)
        #expect(model.isUTMCodesDirty == false)
    }

    @Test("isUTMCodesDirty flips true after appending a campaign, false after saveUTMCodes")
    func dirtyTrackingAndSave() async throws {
        let model = try makeModel()
        await model.load()
        model.utmCampaigns.append(
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "a", appliesTo: [.blog]))
        #expect(model.isUTMCodesDirty == true)
        let saved = await model.saveUTMCodes()
        #expect(saved == true)
        #expect(model.isUTMCodesDirty == false)
        #expect(try UTMCodesStore(sourceDirectory: model.sourceDirectory).load() == model.utmCampaigns)
    }

    @Test("saveUTMCodes normalizes appliesTo order on disk without touching the live in-memory order")
    func saveNormalizesOrderInMemoryAndOnDisk() async throws {
        let model = try makeModel()
        await model.load()
        model.utmCampaigns = [
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "a", appliesTo: [.notes, .blog])
        ]
        let saved = await model.saveUTMCodes()
        #expect(saved == true)
        #expect(model.utmCampaigns.first?.appliesTo == [.notes, .blog])
        #expect(model.isUTMCodesDirty == false)
        let loaded = try UTMCodesStore(sourceDirectory: model.sourceDirectory).load()
        #expect(loaded.first?.appliesTo == [.blog, .notes])
    }

    @Test("a blank entry alone isn't a change, and saveUTMCodes takes it off the list without writing")
    func blankEntryAloneIsDropped() async throws {
        let spy = PlistEditorUTMCodesCommitSpy()
        let model = try makeModel(commitSettings: { _, rels, msg in for rel in rels { spy.record(rel, msg) }; return "deadbeef" })
        await model.load()
        model.utmCampaigns.append(UTMCodesStore.Campaign())
        #expect(model.isUTMCodesDirty == false)

        let saved = await model.saveUTMCodes()

        #expect(saved == true)
        #expect(model.utmCampaigns.isEmpty)
        #expect(spy.paths().isEmpty)
    }

    @Test("saveUTMCodes saves the filled-in entry and drops the blank one beside it")
    func blankEntryBesideFilledInIsDropped() async throws {
        let model = try makeModel()
        await model.load()
        let filledIn = UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "a", appliesTo: [.blog])
        model.utmCampaigns = [UTMCodesStore.Campaign(), filledIn]

        #expect(await model.saveUTMCodes() == true)

        #expect(model.utmCampaigns == [filledIn])
        #expect(model.isUTMCodesDirty == false)
        #expect(try UTMCodesStore(sourceDirectory: model.sourceDirectory).load() == [filledIn])
    }

    @Test("saveUTMCodes surfaces a validation failure via utmCodesError and leaves isUTMCodesDirty true")
    func saveValidationFailureSurfacesError() async throws {
        let model = try makeModel()
        await model.load()
        model.utmCampaigns = [
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "a", appliesTo: [.blog]),
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "b", appliesTo: [.blog]),
        ]
        let saved = await model.saveUTMCodes()
        #expect(saved == false)
        #expect(model.utmCodesError == "One of your UTM campaigns isn't valid, so none were saved. Your published site is unchanged. Show Details names the campaign. Fix it, then save again.")
        #expect(model.utmCodesErrorDetail?.isEmpty == false)
        #expect(model.isUTMCodesDirty == true)
    }

    @Test("saveUTMCodes clears a stale error once the owner reverts back to the saved state")
    func staleErrorClearedOnCleanShortCircuit() async throws {
        let model = try makeModel()
        await model.load()
        model.utmCampaigns = [
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "a", appliesTo: [.blog]),
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "b", appliesTo: [.blog]),
        ]
        let firstSave = await model.saveUTMCodes()
        #expect(firstSave == false)
        #expect(model.utmCodesError != nil)

        // Revert back to the last saved (empty) state.
        model.utmCampaigns = model.savedUTMCampaigns
        #expect(model.isUTMCodesDirty == false)

        let secondSave = await model.saveUTMCodes()
        #expect(secondSave == true)
        #expect(model.utmCodesError == nil)
    }

    /// A saved utm-codes.json must land in git the same way any other content mutation does,
    /// rather than sitting as a silent uncommitted change (#1874).
    @Test("saveUTMCodes on success commits utm-codes.json to git")
    func saveCommitsToGit() async throws {
        let spy = PlistEditorUTMCodesCommitSpy()
        let model = try makeModel(commitSettings: { _, rels, msg in for rel in rels { spy.record(rel, msg) }; return "deadbeef" })
        await model.load()
        model.utmCampaigns.append(
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "a", appliesTo: [.blog]))

        let saved = await model.saveUTMCodes()

        #expect(saved == true)
        #expect(spy.paths() == ["utm-codes.json"])
        #expect(spy.messages() == ["anglesite: update utm-codes.json"])
    }

    /// A validation failure must never reach the git seam — nothing was written to disk to commit.
    @Test("saveUTMCodes on validation failure does not commit")
    func saveFailureSkipsCommit() async throws {
        let spy = PlistEditorUTMCodesCommitSpy()
        let model = try makeModel(commitSettings: { _, rels, msg in for rel in rels { spy.record(rel, msg) }; return "deadbeef" })
        await model.load()
        model.utmCampaigns = [
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "a", appliesTo: [.blog]),
            UTMCodesStore.Campaign(source: "rss", medium: "feed", campaign: "b", appliesTo: [.blog]),
        ]

        _ = await model.saveUTMCodes()

        #expect(spy.paths().isEmpty)
    }
}

/// Records the `(relPath, message)` pairs a model hands its injected `commitSettings`, matching the
/// spy-closure pattern `PageMetadataModelRobotsSettingsTests`/`SiteNavigatorModelTests` use for
/// this seam.
final class PlistEditorUTMCodesCommitSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(String, String)] = []
    func record(_ rel: String, _ message: String) { lock.lock(); calls.append((rel, message)); lock.unlock() }
    func paths() -> [String] { lock.lock(); defer { lock.unlock() }; return calls.map(\.0) }
    func messages() -> [String] { lock.lock(); defer { lock.unlock() }; return calls.map(\.1) }
}
