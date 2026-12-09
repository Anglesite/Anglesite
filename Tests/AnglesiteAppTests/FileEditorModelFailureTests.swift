import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// File editor failures (#2292): the owner sees what happened, what is safe and the next step;
/// the raw error stays under Show Details. A failed save must not hide the editor or drop the
/// unsaved text, so it is kept apart from a failed load.
@MainActor
@Suite struct FileEditorModelFailureTests {
    private func makeFolder() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FileEditorModelFailureTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("a file that can't be read shows owner copy, with the raw error under Show Details")
    func loadFailure() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appendingPathComponent("missing.md")
        let model = FileEditorModel(file: FileRef(url: missing, group: .components, name: "missing.md"))

        await model.load()

        #expect(model.loadError == "Anglesite couldn't open this file. The file is unchanged. Open it again, or click Reveal in Finder to see it.")
        #expect(model.loadErrorDetail?.isEmpty == false)
        #expect(model.saveError == nil)
    }

    @Test("a failed save keeps the edits in the editor and the buffer dirty")
    func saveFailureKeepsEdits() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("note.md")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        let model = FileEditorModel(file: FileRef(url: url, group: .components, name: "note.md"))
        await model.load()
        model.text = "edited"

        // Remove the folder so the write has nowhere to go (this fails even when the test runs
        // as root, unlike a read-only folder).
        try FileManager.default.removeItem(at: folder)
        let saved = await model.save()

        #expect(saved == false)
        #expect(model.saveError == "Anglesite couldn't save this file. Your changes are still here in the editor. Click Save to try again, or click Discard Changes to go back to the last saved version.")
        #expect(model.saveErrorDetail?.isEmpty == false)
        #expect(model.loadError == nil, "a save failure must not replace the editor with the Can't open state")
        #expect(model.text == "edited")
        #expect(model.isDirty, "the buffer stays dirty, so leaving the editor retries instead of dropping the edits")
        #expect(await model.flushBeforeLeaving() == false)
        #expect(model.saveFailureCount == 2, "each failed save counts, so the view announces a repeat too")
    }

    /// A model whose save has just failed because its folder is gone.
    private func modelWithFailedSave(in folder: URL) async throws -> (FileEditorModel, URL) {
        let url = folder.appendingPathComponent("note.md")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        let model = FileEditorModel(file: FileRef(url: url, group: .components, name: "note.md"))
        await model.load()
        model.text = "edited"
        try FileManager.default.removeItem(at: folder)
        #expect(await model.save() == false)
        return (model, url)
    }

    @Test("a load after a failed save drops the save notice (Revert to Saved on a missing file)")
    func loadAfterFailedSaveClearsNotice() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, _) = try await modelWithFailedSave(in: folder)

        await model.load()

        #expect(model.loadError != nil)
        #expect(model.saveError == nil, "the editor is gone, so the notice can't say the changes are still in it")
    }

    @Test("the save notice hides once the buffer is clean again")
    func noticeHidesWhenClean() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, _) = try await modelWithFailedSave(in: folder)

        model.text = "original"

        #expect(model.isDirty == false)
        #expect(model.saveError == nil, "the notice must not ask for a Save that is disabled")
    }

    @Test("Discard Changes is the way out when the save keeps failing")
    func discardUnsavedChanges() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, _) = try await modelWithFailedSave(in: folder)

        model.discardUnsavedChanges()

        #expect(model.text == "original")
        #expect(model.isDirty == false)
        #expect(model.saveError == nil)
        #expect(await model.flushBeforeLeaving() == true, "a clean buffer lets the owner leave the editor")
    }

    @Test("a later successful save clears the save failure")
    func saveFailureClearsOnSuccess() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("note.md")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        let model = FileEditorModel(file: FileRef(url: url, group: .components, name: "note.md"))
        await model.load()
        model.text = "edited"

        try FileManager.default.removeItem(at: folder)
        #expect(await model.save() == false)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(await model.save() == true)

        #expect(model.saveError == nil)
        #expect(model.isDirty == false)
        #expect(try String(contentsOf: url, encoding: .utf8) == "edited")
    }
}
