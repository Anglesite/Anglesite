import Foundation
import Observation
import AnglesiteCore

/// Editor state for one open file, owned by `SiteWindow` so navigating away from the editor can
/// flush unsaved edits to disk (auto-save-on-leave) and the Preview/Editor toggle can keep the
/// buffer alive. `MainPaneEditorView` binds to this. The reconcile/IO logic lives in
/// `AnglesiteCore.FileDocumentIO`; this is the App-side @Observable buffer around it.
///
/// All disk IO runs off the main actor (`Task.detached`) and publishes back on the main actor:
/// `FileDocumentIO`'s reads/writes are synchronous syscalls, and a slow/large/NFS file must never
/// block the UI. `load()` is therefore async and called after construction (not from `init`).
@MainActor
@Observable
final class FileEditorModel {
    let file: FileRef
    /// The site's `Source/` directory, where each save is committed: a publish leaves out what isn't
    /// (#2679). `nil` commits nothing.
    @ObservationIgnored private let sourceDirectory: URL?
    @ObservationIgnored private let commitEdit: SettingsCommitter.Commit?
    /// Runs after each save is committed, for the window to bring the preview's copy up to date.
    @ObservationIgnored private let onCommitted: (@MainActor () async -> Void)?
    var text: String = ""
    /// Command/find seam for the markdown editor surface; unused for `.text`/`.plist`/
    /// `.component` files. `lazy var` was considered (#808 review) to skip that allocation, but
    /// `@Observable` rewrites stored properties into tracked computed ones, which `lazy` can't
    /// attach to — and the actual per-instance cost (a UUID, ten `Notification.Name` string
    /// constants, one `NotificationCenter` observer) is small enough not to warrant fighting the
    /// macro for it.
    let markdownController = MarkdownEditorController()
    /// Drives `.findNavigator` for the plain-text editor surface (`.text`/`.plist`, #517) and,
    /// for `.component` files, `ComponentEditorView.sourcePane`'s Source-mode `TextEditor` — that
    /// view is handed this same `FileEditorModel` instance as its `fileEditor`, so there's a
    /// single find-navigator flag per open file rather than one per view. Unused for `.markdown`
    /// files. Lives on the model (not view `@State`) so the find navigator's open/closed state
    /// survives `MainPaneEditorView`/`ComponentEditorView` being torn down and rebuilt when
    /// `model.file.id` changes (`.task(id: model.file.id)`).
    var isFindPresented = false
    private var fileSession = EditableFileSession()
    var savedText: String { fileSession.savedContents }
    var lastModified: Date? { fileSession.lastModified }
    private(set) var loadFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `loadFailure`; `loadErrorDetail` holds its Show Details text (#2292).
    /// Only a failed *read* sets this: it replaces the editor with the "Can't open" state.
    var loadError: String? { loadFailure?.summary }
    var loadErrorDetail: String? { loadFailure?.detail }
    /// A failed *write*. Kept apart from `loadFailure` so the editor and its unsaved text stay on
    /// screen and the buffer stays dirty: leaving the editor then retries the save instead of
    /// silently dropping the edits (#2292). Shown only while the buffer is dirty, so a reload,
    /// an external reload, or editing back to the saved text never leaves a notice that asks for
    /// a disabled Save.
    private(set) var saveFailure: OwnerFacingCopy.Failure?
    var saveError: String? { isDirty ? saveFailure?.summary : nil }
    var saveErrorDetail: String? { isDirty ? saveFailure?.detail : nil }
    /// Bumped on every failed save, including a repeat with the same error, so the view can
    /// announce each one: a failed leave (Done, a Navigator click) otherwise looks like nothing
    /// happened.
    private(set) var saveFailureCount = 0
    private(set) var isLoading = false
    /// Non-nil ⟺ the on-disk file changed under a dirty buffer and the user must choose
    /// Keep/Reload. Drives the conflict alert in `MainPaneEditorView`.
    var conflictDiskContents: String? {
        get { fileSession.conflictDiskContents }
        set { fileSession.conflictDiskContents = newValue }
    }

    /// True only when there are unsaved edits AND the file loaded cleanly and isn't mid-load. The
    /// `loadError == nil` term means an errored file is never "dirty", so callers (e.g. the Save
    /// button's `disabled(!isDirty)`) don't need a separate `loadError` guard — this absorbs it.
    var isDirty: Bool { text != savedText && loadError == nil && !isLoading }

    /// - Parameters:
    ///   - file: The open file.
    ///   - sourceDirectory: The site's `Source/` directory, or `nil` to commit nothing.
    ///   - commit: Injectable for tests, as in `SettingsCommitter`.
    ///   - onCommitted: Runs after each save is committed.
    init(
        file: FileRef, sourceDirectory: URL? = nil, commit: SettingsCommitter.Commit? = nil,
        onCommitted: (@MainActor () async -> Void)? = nil
    ) {
        self.file = file
        self.sourceDirectory = sourceDirectory
        self.commitEdit = commit
        self.onCommitted = onCommitted
    }

    /// Reads the file off the main actor and publishes the result. Call once after construction.
    func load() async {
        isLoading = true
        defer { isLoading = false }
        // A load replaces the buffer (or, if it fails, the whole editor), so an earlier save
        // failure no longer describes anything on screen.
        saveFailure = nil
        let url = file.url
        do {
            var session = fileSession
            text = try await session.load(from: url)
            fileSession = session
            loadFailure = nil
            saveFailure = nil
            warnIfNoModificationDate(after: "load")
        } catch {
            loadFailure = FileEditorFailure.load(error)
        }
    }

    /// True while `save()`'s off-main write is in flight. Read by
    /// `SiteWindowModel.editCommandInFlight` so File ▸ Save / Revert to Saved disable instead of
    /// racing the write with a concurrent `load()` (PR #532 review).
    private(set) var isSaving = false

    /// Explicit ⌘S / Save. Writes off the main actor. Returns true when the buffer is clean afterward.
    @discardableResult
    func save() async -> Bool {
        guard isDirty, !isSaving else { return true }
        isSaving = true
        defer { isSaving = false }
        let url = file.url
        let contents = text
        let before = fileSession.savedContents
        do {
            var session = fileSession
            try await session.save(contents, to: url)
            fileSession = session
            saveFailure = nil
            warnIfNoModificationDate(after: "save")
            // Asked for before the file's own commit, because the site can publish right after that.
            if let sourceDirectory {
                PublicPhoneNumbers(sourceDirectory: sourceDirectory).recordTyped(contents, before: before)
            }
            // Not awaited: text typed while the editor waits here would be lost when it is leaving.
            // A publish waits for the commit itself.
            commitSavedFile()
            return true
        } catch {
            saveFailure = FileEditorFailure.save(error)
            saveFailureCount += 1
            return false
        }
    }

    /// Commits the file as it is on disk, after a save, so that the next publish has it (#2679).
    ///
    /// - Returns: The work, for a caller that writes the file while the window closes.
    @discardableResult
    func commitSavedFile() -> Task<Void, Never> {
        guard let sourceDirectory else { return Task {} }
        let commit = SettingsCommitter.commitEditedFile(file.url, in: sourceDirectory, commit: commitEdit)
        guard let onCommitted else { return commit }
        return Task {
            await commit.value
            await onCommitted()
        }
    }

    /// Auto-save when navigating away from the editor. Saves a dirty buffer to disk, EXCEPT when the
    /// file changed externally under the dirty buffer — then it surfaces the conflict (returns false)
    /// rather than clobbering the other tool's edit. Returns true when it is safe to leave.
    func flushBeforeLeaving() async -> Bool {
        guard isDirty else { return true }
        var session = fileSession
        let canFlush = await session.canFlushBeforeLeaving(file: file.url, bufferIsDirty: true)
        fileSession = session
        guard canFlush else {
            return false
        }
        return await save()
    }

    /// Re-check the file when the window regains focus — chat/canvas/CLI may have written it.
    func checkExternalChange() async {
        guard loadError == nil else { return }
        let dirty = isDirty
        var session = fileSession
        let change = await session.externalChange(at: file.url, bufferIsDirty: dirty)
        fileSession = session
        guard let change else { return }
        switch change {
        case .none:
            break
        case .reloadable(let disk):
            text = disk
            saveFailure = nil
        case .conflict(let disk):
            conflictDiskContents = disk
        }
    }

    func keepMyChanges() { fileSession.keepMyChanges() }

    func reloadFromDisk() async {
        var session = fileSession
        guard let disk = await session.reloadFromConflict(file: file.url) else {
            fileSession = session
            return
        }
        fileSession = session
        text = disk
        saveFailure = nil
    }

    /// The way out when a save keeps failing (the folder was moved or deleted, or the disk is
    /// read-only): drop the unsaved edits and go back to the last saved text, without touching
    /// the disk. That leaves the buffer clean, so leaving the editor works again (#2292 review).
    func discardUnsavedChanges() {
        text = savedText
        saveFailure = nil
        conflictDiskContents = nil
    }

    /// Surface (in the debug pane) when a file has no modification date after a successful load/save:
    /// `FileDocumentIO.externalChange` keys on mtime, so a `nil` here silently disables external-change
    /// detection for this file. "Logs are sacred" — make it visible rather than failing quietly.
    private func warnIfNoModificationDate(after op: String) {
        guard lastModified == nil else { return }
        let path = file.url.path(percentEncoded: false)
        Task {
            await LogCenter.shared.append(
                source: "editor", stream: .stderr,
                text: EditableFileSession.missingModificationDateWarning(after: op, path: path)
            )
        }
    }
}

/// The owner copy for the file editor's failures (#2292), kept apart from the model so tests can
/// pin it. The raw error is only in `detail`, behind Show Details.
enum FileEditorFailure {
    /// The file couldn't be read. Nothing was written.
    static func load(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't open this file."),
            safe: String(localized: "The file is unchanged."),
            next: String(localized: "Open it again, or click Reveal in Finder to see it."),
            error: error)
    }

    /// The buffer couldn't be written. The edits stay in the editor (the buffer stays dirty).
    static func save(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save this file."),
            safe: String(localized: "Your changes are still here in the editor."),
            next: String(localized: "Click Save to try again, or click Discard Changes to go back to the last saved version."),
            error: error)
    }
}
