import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// Review Copy findings as suggestions (#2318): nothing changes until the owner accepts, an accept
/// (of the suggestion or the owner's edit) is one undo record, and Dismiss writes nothing.
@MainActor
@Suite struct CopyEditSuggestionTests {
    private static let page = "---\ntitle: Home\n---\n<p>We is open every day.</p>\n"

    private struct Fixture {
        let directory: URL
        let model: CopyEditReportModel
        let finding: CopyFinding
        var fileURL: URL { directory.appendingPathComponent(finding.filePath) }
        func contents() throws -> String { try String(contentsOf: fileURL, encoding: .utf8) }
    }

    private static func makeFixture(
        commit: SettingsCommitter.Commit? = nil,
        recordUndo: @escaping (ContentUndoCoordinator.Mutation) -> Void = { _ in }
    ) throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pages = directory.appendingPathComponent("src/pages")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        try page.write(to: pages.appendingPathComponent("index.astro"), atomically: true, encoding: .utf8)
        let finding = CopyFinding(
            id: "f1", route: "/", title: "Home", filePath: "src/pages/index.astro", category: "grammar",
            severity: .medium, excerpt: "We is open every day.", issue: "Subject and verb disagree.",
            suggestedRewrite: "We're open every day.")
        let model = CopyEditReportModel(
            siteID: "s", sourceDirectory: directory,
            conventionsStore: ProjectConventionsStore(configDirectory: directory.appendingPathComponent("Config")),
            auditor: nil, registerUndo: recordUndo, commitPage: commit)
        return Fixture(directory: directory, model: model, finding: finding)
    }

    @Test("accepting writes the suggestion and registers exactly one undo record")
    func acceptRegistersOneUndo() throws {
        var records: [ContentUndoCoordinator.Mutation] = []
        let fixture = try Self.makeFixture(recordUndo: { records.append($0) })
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        fixture.model.apply(fixture.finding)

        #expect(try fixture.contents().contains("<p>We're open every day.</p>"))
        #expect(records.count == 1)
        #expect(records.first?.relativePath == "src/pages/index.astro")
        #expect(records.first?.before == Self.page)
        #expect(records.first?.after == (try fixture.contents()))
        #expect(!fixture.model.isPending(fixture.finding))
    }

    @Test("accepting commits the page, so the next publish has it; Dismiss commits nothing (#2679)")
    func acceptCommits() async throws {
        let spy = CommitSpy()
        let fixture = try Self.makeFixture(commit: spy.commit)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        fixture.model.apply(fixture.finding)
        await SettingsCommitter.settled(in: fixture.directory)
        #expect(await spy.commits == [["src/pages/index.astro"]])

        let other = try Self.makeFixture(commit: spy.commit)
        defer { try? FileManager.default.removeItem(at: other.directory) }
        other.model.dismiss(other.finding)
        other.model.apply(other.finding)
        await SettingsCommitter.settled(in: other.directory)
        #expect(await spy.commits.count == 1)
    }

    @Test("accepting the owner's edit writes the edited text")
    func acceptEdited() throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        fixture.model.apply(fixture.finding, rewrite: "Open seven days a week.")

        #expect(try fixture.contents().contains("<p>Open seven days a week.</p>"))
    }

    @Test("a second accept of the same finding writes nothing more")
    func secondAcceptIsNoOp() throws {
        var records: [ContentUndoCoordinator.Mutation] = []
        let fixture = try Self.makeFixture(recordUndo: { records.append($0) })
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        fixture.model.apply(fixture.finding)
        fixture.model.apply(fixture.finding, rewrite: "Something else.")

        #expect(records.count == 1)
        #expect(try fixture.contents().contains("<p>We're open every day.</p>"))
    }

    @Test("Dismiss writes nothing and registers no undo record")
    func dismissWritesNothing() throws {
        var records: [ContentUndoCoordinator.Mutation] = []
        let fixture = try Self.makeFixture(recordUndo: { records.append($0) })
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        fixture.model.dismiss(fixture.finding)
        fixture.model.apply(fixture.finding)

        #expect(try fixture.contents() == Self.page)
        #expect(records.isEmpty)
        #expect(!fixture.model.isPending(fixture.finding))
    }
}
