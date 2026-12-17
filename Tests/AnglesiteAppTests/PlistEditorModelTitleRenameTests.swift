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

        #expect(model.titleRenameFailure == PlistEditorModel.titleRenameFailure(for: RenameFailed()))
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
}
