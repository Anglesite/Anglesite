import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// A save in the code editor is committed, because a publish builds only committed work (#2679).
@MainActor
@Suite struct FileEditorModelCommitTests {
    private struct Site {
        let source: URL
        let file: URL
        let spy = CommitSpy()

        init() throws {
            source = FileManager.default.temporaryDirectory
                .appendingPathComponent("FileEditorModelCommitTests-\(UUID().uuidString)")
            file = source.appendingPathComponent("src/pages/index.astro")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "old".write(to: file, atomically: true, encoding: .utf8)
        }

        func remove() { try? FileManager.default.removeItem(at: source) }
    }

    private func editor(_ site: Site, onCommitted: (@MainActor () async -> Void)? = nil) async -> FileEditorModel {
        let model = FileEditorModel(
            file: FileRef(url: site.file, group: .pages, name: "index.astro"), sourceDirectory: site.source,
            commit: site.spy.commit, onCommitted: onCommitted)
        await model.load()
        return model
    }

    @Test("Save and leaving the editor each commit the file; with nothing to save, neither does")
    func savesAreCommitted() async throws {
        let site = try Site()
        defer { site.remove() }
        let model = await editor(site)

        #expect(await model.save())
        #expect(await model.flushBeforeLeaving())
        await SettingsCommitter.settled(in: site.source)
        #expect(await site.spy.commits.isEmpty)

        model.text = "saved"
        #expect(await model.save())
        await SettingsCommitter.settled(in: site.source)
        #expect(await site.spy.commits == [["src/pages/index.astro"]])

        model.text = "left"
        #expect(await model.flushBeforeLeaving())
        await SettingsCommitter.settled(in: site.source)
        #expect(await site.spy.commits.count == 2)
    }

    @Test("a save that fails commits nothing")
    func failedSave() async throws {
        let site = try Site()
        let model = await editor(site)
        model.text = "edited"
        site.remove()

        #expect(await model.save() == false)
        await SettingsCommitter.settled(in: site.source)
        #expect(await site.spy.commits.isEmpty)
    }

    @Test("the preview catches up after the commit, not before it")
    func catchesUpAfterTheCommit() async throws {
        let site = try Site()
        defer { site.remove() }
        var commitsSeen: [Int] = []
        let model = await editor(site) { commitsSeen.append(await site.spy.commits.count) }

        await model.commitSavedFile().value

        #expect(commitsSeen == [1])
    }

    private func window() -> SiteWindowModel {
        SiteWindowModel(
            contentGraph: SiteContentGraph(), knowledgeIndex: SiteKnowledgeIndex(), semanticRanker: nil,
            conventionsEngine: ProjectConventionsEngine(), runtimeFactory: NeverStartedSiteRuntimeFactory(),
            contentIndexerStore: ContentIndexerStore())
    }

    @Test("a close waits for the commit of a save made just before it")
    func closingWaitsForAnEarlierSave() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileEditorModelCommitTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("Test.anglesite", isDirectory: true)
        let (package, _) = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "Test")
        let page = package.sourceURL.appendingPathComponent("index.astro")
        try FileManager.default.createDirectory(at: package.sourceURL, withIntermediateDirectories: true)
        try "old".write(to: page, atomically: true, encoding: .utf8)
        let (gate, opener) = AsyncStream<Void>.makeStream()
        let editor = FileEditorModel(
            file: FileRef(url: page, group: .pages, name: "index.astro"), sourceDirectory: package.sourceURL,
            commit: { _, _, _ in
                for await _ in gate {}
                return "abc"
            })
        await editor.load()
        editor.text = "saved"
        let model = window()
        model.site = SiteStore.Site(
            id: "site-a", name: "Test", packageURL: packageURL, isValid: true, missingSentinels: [])
        model.activeEditor = .text(editor)
        #expect(await editor.save())
        #expect(!editor.isDirty)

        let controller = SuddenTerminationController(disable: {}, enable: {})
        model.close(suddenTerminationLease: controller.acquire())
        for _ in 0..<500 { await Task.yield() }
        #expect(controller.activeLeaseCount == 1, "the close is still waiting for the commit")

        opener.finish()
        while controller.activeLeaseCount > 0 { await Task.yield() }
    }

    @Test("edits written while the window closes are committed before the close ends")
    func closingCommits() async throws {
        let site = try Site()
        defer { site.remove() }
        let editor = await editor(site)
        editor.text = "saved during close"
        let model = window()
        model.activeEditor = .text(editor)
        let controller = SuddenTerminationController(disable: {}, enable: {})

        model.close(suddenTerminationLease: controller.acquire())
        while controller.activeLeaseCount > 0 { await Task.yield() }

        #expect(try String(contentsOf: site.file, encoding: .utf8) == "saved during close")
        #expect(await site.spy.commits == [["src/pages/index.astro"]])
    }
}
