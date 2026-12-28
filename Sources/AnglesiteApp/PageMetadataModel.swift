// Sources/AnglesiteApp/PageMetadataModel.swift
import Foundation
import SwiftUI
import Observation
import AnglesiteCore

/// Editor state for a plain (non-typed) page's title + description, plus the two shared
/// search/crawling toggles (#1093 — backed by `RobotsConfigFile`, not this page's own frontmatter).
/// Parallels `TypedEntryEditorModel`: loads/saves through `FileDocumentIO`, writes via
/// `PageMetadataEditor` (round-trip-safe), and commits each save. All disk IO runs off the main actor.
@MainActor
@Observable
final class PageMetadataModel: InspectorEditorModel {
    let file: FileRef
    let route: String
    /// `false` when the site works out this entry's address in code (#2675). `route` is then the page
    /// that lists it, so nothing is saved for that address and the form has no search settings.
    let hasKnownAddress: Bool
    private let sourceDirectory: URL
    private let gitCommit: NativeContentOperations.GitCommit

    var metadata = PageMetadata(title: "", description: "")
    private var savedMetadata = PageMetadata(title: "", description: "")
    var noindexEnabled = false
    private var savedNoindexEnabled = false
    var disallowCrawlEnabled = false
    private var savedDisallowCrawlEnabled = false
    private var fileSession = EditableFileSession()
    private var contents: String { fileSession.savedContents }
    /// Guards against a concurrent second `save()` capturing a stale `contents` base. `private(set)`
    /// so `SiteWindowModel.editCommandInFlight` can read it (PR #532 review).
    private(set) var isSaving = false
    /// The load failure `InspectorChrome` shows in place of the form: the owner summary
    /// as `loadError` and the thrown error under Show Details as `loadErrorDetail` (#2292).
    private(set) var loadFailure: OwnerFacingCopy.Failure?
    var loadError: String? { loadFailure?.summary }
    var loadErrorDetail: String? { loadFailure?.detail }
    /// The latest failed `save()`, or `nil`. Kept apart from `loadFailure` so a failed save keeps
    /// the form open and the edits dirty: the inspector shows it beside Try Again, and the
    /// toolbar's save status reads "Couldn't save" (#2289). Owner summary as `saveError`, the
    /// thrown error under Show Details as `saveErrorDetail` (#2292).
    private(set) var saveFailure: OwnerFacingCopy.Failure?
    /// Shown only while edits are unsaved, like `FileEditorModel.saveError`: editing back to the
    /// saved values never leaves a notice that asks for a disabled Save (#2317).
    var saveError: String? { isDirty ? saveFailure?.summary : nil }
    var saveErrorDetail: String? { isDirty ? saveFailure?.detail : nil }
    private(set) var isLoading = false
    /// The site's default language tag (from `.site-config`'s `LANG` key), shown as the "Use site
    /// default" label in `LanguagePicker`. Defaults to `"en"` when the file is absent or has no
    /// `LANG` key, matching `SiteLanguageAsset.parseSettings`'s own default.
    private(set) var siteDefaultLangTag = "en"
    var conflictDiskContents: String? {
        get { fileSession.conflictDiskContents }
        set { fileSession.conflictDiskContents = newValue }
    }

    var isDirty: Bool {
        (metadata != savedMetadata || noindexEnabled != savedNoindexEnabled || disallowCrawlEnabled != savedDisallowCrawlEnabled)
            && loadError == nil && !isLoading
    }

    init(file: FileRef,
         route: String,
         sourceDirectory: URL,
         hasKnownAddress: Bool = true,
         gitCommit: @escaping NativeContentOperations.GitCommit = NativeContentOperations.processGitCommit) {
        self.file = file
        self.route = route
        self.sourceDirectory = sourceDirectory
        self.hasKnownAddress = hasKnownAddress
        self.gitCommit = gitCommit
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        let url = file.url
        do {
            var session = fileSession
            let loaded = try await session.load(from: url)
            fileSession = session
            adopt(loaded)
            loadFailure = nil
            saveFailure = nil
            warnIfNoModificationDate(after: "load")
        } catch {
            loadFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't read this page's file."),
                safe: String(localized: "Nothing was changed."),
                error: error)
        }
        let flags = RobotsConfigFile.flags(for: robotsSource, under: sourceDirectory)
        noindexEnabled = flags.noindex
        savedNoindexEnabled = flags.noindex
        disallowCrawlEnabled = flags.disallowCrawl
        savedDisallowCrawlEnabled = flags.disallowCrawl
        if let config = try? String(contentsOf: sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8) {
            siteDefaultLangTag = SiteLanguageAsset.parseSettings(from: config).lang
        }
    }

    @discardableResult
    func save() async -> Bool {
        guard isDirty, !isSaving else { return true }
        isSaving = true
        defer { isSaving = false }
        let before = contents
        let newContents = PageMetadataEditor.write(metadata, into: before)
        let url = file.url
        do {
            var session = fileSession
            try await session.save(newContents, to: url)
            fileSession = session
            savedMetadata = metadata
            warnIfNoModificationDate(after: "save")
            PublicPhoneNumbers(sourceDirectory: sourceDirectory).recordTyped(newContents, before: before)
            let robotsChanged = try hasKnownAddress && RobotsConfigFile.apply(
                source: robotsSource, noindex: noindexEnabled, disallowCrawl: disallowCrawlEnabled,
                path: route, under: sourceDirectory
            )
            savedNoindexEnabled = noindexEnabled
            savedDisallowCrawlEnabled = disallowCrawlEnabled
            await commit()
            if robotsChanged { await commitRobotsConfig() }
            // A good save ends the failure, so the next edit doesn't bring back a stale
            // "Couldn't Save Changes" banner (#2317).
            saveFailure = nil
            return true
        } catch {
            saveFailure = OwnerFacingCopy.pageSaveFailure(error)
            return false
        }
    }

    func flushBeforeLeaving() async -> Bool {
        guard isDirty else { return true }
        var session = fileSession
        let canFlush = await session.canFlushBeforeLeaving(file: file.url, bufferIsDirty: true)
        fileSession = session
        guard canFlush else { return false }
        return await save()
    }

    func checkExternalChange() async {
        guard loadError == nil else { return }
        let dirty = isDirty
        var session = fileSession
        let change = await session.externalChange(at: file.url, bufferIsDirty: dirty)
        fileSession = session
        switch change {
        case .some(.reloadable(let disk)):
            adopt(disk)
        case .some(.conflict(let disk)):
            conflictDiskContents = disk
        case .some(.none), nil:
            break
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
        adopt(disk)
    }

    // `[weak self]` — see the note in TypedEntryEditorModel: view-lifetime bindings on a model that
    // is replaced per selection.
    func titleBinding() -> Binding<String> {
        Binding(get: { [weak self] in self?.metadata.title ?? "" },
                set: { [weak self] in self?.metadata.title = $0 })
    }
    func descriptionBinding() -> Binding<String> {
        Binding(get: { [weak self] in self?.metadata.description ?? "" },
                set: { [weak self] in self?.metadata.description = $0 })
    }
    func langBinding() -> Binding<String> {
        Binding(get: { [weak self] in self?.metadata.lang ?? "" },
                set: { [weak self] in self?.metadata.lang = $0 })
    }
    func noindexBinding() -> Binding<Bool> {
        Binding(get: { [weak self] in self?.noindexEnabled ?? false },
                set: { [weak self] in self?.noindexEnabled = $0 })
    }
    func disallowCrawlBinding() -> Binding<Bool> {
        Binding(get: { [weak self] in self?.disallowCrawlEnabled ?? false },
                set: { [weak self] in self?.disallowCrawlEnabled = $0 })
    }

    private var robotsSource: RobotsConfigSource {
        .page(file: relativePath(of: file.url, under: sourceDirectory))
    }

    private func adopt(_ text: String) {
        let read = PageMetadataEditor.read(text)
        metadata = read
        savedMetadata = read
    }

    private func warnIfNoModificationDate(after op: String) {
        guard fileSession.lastModified == nil else { return }
        let path = file.url.path(percentEncoded: false)
        Task {
            await LogCenter.shared.append(
                source: "editor", stream: .stderr,
                text: EditableFileSession.missingModificationDateWarning(after: op, path: path)
            )
        }
    }

    private func commit() async {
        let rel = relativePath(of: file.url, under: sourceDirectory)
        let slug = file.url.deletingPathExtension().lastPathComponent
        _ = await gitCommit(sourceDirectory, rel, "anglesite: edit page \(slug)")
    }

    /// `gitCommit` stages exactly one path, so the shared robots config needs its own commit
    /// alongside the page's — otherwise a toggle leaves the site repo permanently dirty and never
    /// reaches the container build, which clones from committed history (#1093).
    private func commitRobotsConfig() async {
        _ = await gitCommit(sourceDirectory, RobotsConfigFile.relativePath, "anglesite: update robots-config.json")
    }

    private func relativePath(of url: URL, under root: URL) -> String {
        let u = url.standardizedFileURL.path(percentEncoded: false)
        let r = root.standardizedFileURL.path(percentEncoded: false)
        if u.hasPrefix(r) { return String(u.dropFirst(r.count)).drop(while: { $0 == "/" }).description }
        return url.lastPathComponent
    }

}
