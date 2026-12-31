import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// The note under the Title field when the title saved but renaming the site in the Sites list
/// didn't (#2430).
@Suite("PlistEditorModel title rename note (#2430)")
@MainActor
struct PlistEditorModelTitleRenameTests {
    private struct RenameFailed: Error, CustomStringConvertible {
        var description: String { "settings.plist is read-only" }
    }

    /// Records each rename the leave path asks for and answers with `error`.
    private final class Renamer {
        var titles: [String] = []
        var error: (any Error)?
        func rename(_ title: String) -> (any Error)? {
            titles.append(title)
            return error
        }
    }

    /// A model loaded from an Info.plist that has a title, as Website Settings opens it.
    private func makeLoadedModel() async throws -> PlistEditorModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelTitleRenameTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plistURL = directory.appendingPathComponent("Info.plist")
        try """
            <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>\
            <key>AnglesiteDisplayName</key><string>Test Site</string></dict></plist>
            """.write(to: plistURL, atomically: true, encoding: .utf8)
        let model = PlistEditorModel(
            file: FileRef(url: plistURL, group: .metadata, name: "Info.plist"),
            websiteTitle: "Test Site", sourceDirectory: directory)
        await model.load()
        #expect(model.websiteTitle == "Test Site")
        return model
    }

    private func makeModel() throws -> PlistEditorModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelTitleRenameTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plistURL = directory.appendingPathComponent("Info.plist")
        try "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict/></plist>"
            .write(to: plistURL, atomically: true, encoding: .utf8)
        return PlistEditorModel(
            file: FileRef(url: plistURL, group: .metadata, name: "Info.plist"),
            websiteTitle: "Test Site", sourceDirectory: directory)
    }

    @Test("a failed rename shows what happened, what is safe, what to do, and the reason under Show Details")
    func failedRenameShowsNote() throws {
        let model = try makeModel()

        model.recordTitleRename(error: RenameFailed())

        #expect(model.titleRenameFailure == PlistEditorModel.makeTitleRenameFailure(for: RenameFailed()))
        let summary = try #require(model.titleRenameError)
        #expect(summary.contains("couldn't rename your site in the Sites list"))
        #expect(summary.contains("saved on the site itself"))
        #expect(summary.contains("press Return"))
        #expect(model.titleRenameErrorDetail?.isEmpty == false)
    }

    @Test("a rename that works clears an earlier note")
    func successClearsNote() throws {
        let model = try makeModel()
        model.recordTitleRename(error: RenameFailed())

        model.recordTitleRename(error: nil)

        #expect(model.titleRenameFailure == nil)
        #expect(model.titleRenameError == nil)
    }

    @Test("leaving Settings without touching the title renames nothing")
    func leaveWithoutTitleEdit() async throws {
        let model = try await makeLoadedModel()
        let renamer = Renamer()

        #expect(await model.finishTitleRenameBeforeLeaving { renamer.rename($0) })

        #expect(renamer.titles.isEmpty)
    }

    @Test("leaving with an edited title renames the site, and a failure keeps the owner in Settings with the note")
    func leaveWithFailedRename() async throws {
        let model = try await makeLoadedModel()
        model.websiteTitle = "New Name"
        let renamer = Renamer()
        renamer.error = RenameFailed()

        #expect(await model.finishTitleRenameBeforeLeaving { renamer.rename($0) } == false)

        #expect(renamer.titles == ["New Name"])
        #expect(model.titleRenameFailure == PlistEditorModel.makeTitleRenameFailure(for: RenameFailed()))
    }

    @Test("once the note is showing, leaving tries again and then lets the owner go")
    func leaveAgainAfterNote() async throws {
        let model = try await makeLoadedModel()
        model.websiteTitle = "New Name"
        let renamer = Renamer()
        renamer.error = RenameFailed()
        _ = await model.finishTitleRenameBeforeLeaving { renamer.rename($0) }

        #expect(await model.finishTitleRenameBeforeLeaving { renamer.rename($0) })

        #expect(renamer.titles == ["New Name", "New Name"])
        #expect(model.titleRenameError != nil)
    }

    @Test("a rename that works on leaving clears the note and isn't repeated")
    func leaveWithWorkingRename() async throws {
        let model = try await makeLoadedModel()
        model.websiteTitle = "New Name"
        model.recordTitleRename(error: RenameFailed())
        let renamer = Renamer()

        #expect(await model.finishTitleRenameBeforeLeaving { renamer.rename($0) })
        #expect(await model.finishTitleRenameBeforeLeaving { renamer.rename($0) })

        #expect(renamer.titles == ["New Name"])
        #expect(model.titleRenameFailure == nil)
    }

    @Test("a rename elsewhere changes Title in Settings, and a reload keeps it")
    func renamedElsewhere() async throws {
        let model = try await makeLoadedModel()

        model.siteWasRenamed(to: "New Name")

        #expect(model.websiteTitle == "New Name")
        #expect(!model.isDirty)
        await model.load()
        #expect(model.websiteTitle == "New Name")
    }

    @Test("a rename elsewhere leaves a title that the owner is changing in Settings")
    func renamedElsewhereWhileEditing() async throws {
        let model = try await makeLoadedModel()
        model.websiteTitle = "My Edit"

        model.siteWasRenamed(to: "New Name")

        #expect(model.websiteTitle == "My Edit")
        #expect(model.isDirty)
    }

    @Test("leaving Title with no edit owes no rename, also when the owner types the same name again")
    func unchangedTitleOwesNoRename() async throws {
        let model = try await makeLoadedModel()
        #expect(!model.titleAwaitingRename)

        model.websiteTitle = "New Name"
        #expect(model.titleAwaitingRename)

        model.websiteTitle = "Test Site"
        #expect(!model.titleAwaitingRename)
    }
}
