// Sources/AnglesiteApp/TypedEntryEditorModel.swift
import Foundation
import SwiftUI
import Observation
import AnglesiteCore
import AnglesiteIOS

/// Editor state for one open *typed* content file. Parallels `FileEditorModel` but exposes the
/// file as per-field `TypedContentEditor.Values` (bound by `TypedEntryEditorView`) and commits each
/// save to git. The raw loaded `contents` is retained so writes go through
/// `TypedContentEditor.write`, which preserves untouched keys, unknown keys, and the body verbatim.
/// All disk IO runs off the main actor.
@MainActor
@Observable
final class TypedEntryEditorModel: InspectorEditorModel {
    /// Resolves a ready-to-use `MicropubClient` for `siteID`/`sourceDirectory`, or `nil` when no
    /// CMS-mode session has been onboarded for this site yet (Task A2's connect sheet never ran,
    /// or the stored session was signed out). Injectable so `save()`'s CMS-mode branch is
    /// unit-testable without touching the real Keychain or network.
    typealias MicropubClientFactory = MicropubSessionResolver.Factory

    /// Delegates to ``MicropubSessionResolver/defaultFactory(sessions:)`` — the same resolution
    /// `RestrictedPostPublisher` (#1566) uses, kept in exactly one place. `nonisolated` (rather
    /// than implicitly `@MainActor`, like every other member of this class) because `init`'s
    /// default-argument expressions run in a nonisolated context, not the initializer body's —
    /// this is what `init` calls to build its own default.
    private nonisolated static func defaultMicropubClientFactory(
        sessions: StoredMicropubSessions = StoredMicropubSessions()
    ) -> MicropubClientFactory {
        MicropubSessionResolver.defaultFactory(sessions: sessions)
    }

    let file: FileRef
    let descriptor: ContentTypeDescriptor
    let route: String
    /// Command/find seam for the body field's markdown editor.
    let markdownController = MarkdownEditorController()
    private let sourceDirectory: URL
    /// The site's `Config/` directory, or `nil` for a call site with no CMS-mode context (rare —
    /// every real site window has one). Read in `save()` to check `CMSModeStatus.isProvisioned`.
    private let configDirectory: URL?
    /// The site's stable marker UUID string (`SiteStore.Site.id`), or `nil` alongside
    /// `configDirectory`. Needed to resolve a Micropub session/credential for this site.
    private let siteID: String?
    private let makeMicropubClient: MicropubClientFactory
    private let gitCommit: NativeContentOperations.GitCommit

    var values: TypedContentEditor.Values = .init()
    private var savedValues: TypedContentEditor.Values = .init()
    var noindexEnabled = false
    private var savedNoindexEnabled = false
    var disallowCrawlEnabled = false
    private var savedDisallowCrawlEnabled = false
    private var fileSession = EditableFileSession()
    private var contents: String { fileSession.savedContents } // last-loaded/saved file text (verbatim base)
    private var numberDrafts: [String: String] = [:]
    /// Guards against a concurrent second `save()` capturing a stale `contents` base while an
    /// earlier save is still in flight (e.g. ⌘S mash, or a teardown flush racing a save). `private(set)`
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
    /// default" label in `LanguagePicker` for `.language` fields. Defaults to `"en"` when the file
    /// is absent or has no `LANG` key, matching `SiteLanguageAsset.parseSettings`'s own default.
    private(set) var siteDefaultLangTag = "en"
    /// Whether this file's site is CMS-mode provisioned — mirrors `save()`'s own branch condition
    /// (`CMSModeStatus.isProvisioned`), so `TypedEntryEditorView` can show a read-only-export banner
    /// without reimplementing the check. Computed once in `load()`, not as a computed `var`: a plain
    /// getter can't `await`, and the underlying check is actor-hopping disk I/O
    /// (`SiteConfigStore.load()`) — calling the synchronous `.read(from:)` instead would block the
    /// main thread, exactly what its own doc comment warns against for a `@MainActor` caller like
    /// this model. Mirrors how `siteDefaultLangTag` above is precomputed the same way.
    private(set) var isCMSMode = false
    /// The `.optionalBool` fields (e.g. `typography`, #2566) this site's own content config
    /// declares for the file's collection. Every registry collection schema is `.strict()`, and
    /// an existing site's `content.config.ts` is its own file. The app adds `typography` there at
    /// open (`EntrySettingsMigration`, #2741), but not to a collection written in another way
    /// than the template's, whose next build would fail once the field is written. The form
    /// shows such a field's control only when the key is declared here (see
    /// ``showsControl(for:)``). Read once in `load()`, off the main actor; empty until then, and
    /// for a page singleton (no collection) or a schema `FrontmatterSchemaReader` can't read.
    private(set) var declaredOptionalFlagFields: Set<String> = []
    /// The `.language` fields that the file's collection refuses, on a site from before #1191 whose
    /// collection the app couldn't add them to (#2766). Unlike the flags above, a schema that can't
    /// be read hides nothing: the control was there before this check.
    private(set) var refusedLanguageFields: Set<String> = []
    /// The fields the form shows as locked, because the file has more for them than a control can
    /// show and saving would drop the rest (#2675). See `TypedContentEditor.lockedFields`.
    private(set) var lockedFields: Set<String> = []
    /// `false` when the site works out this entry's address in code. `route` is then the page that
    /// lists it, so nothing is saved for that address and the form has no search settings.
    let hasKnownAddress: Bool
    var conflictDiskContents: String? {
        get { fileSession.conflictDiskContents }
        set { fileSession.conflictDiskContents = newValue }
    }

    var isDirty: Bool {
        (values != savedValues || noindexEnabled != savedNoindexEnabled || disallowCrawlEnabled != savedDisallowCrawlEnabled)
            && loadError == nil && !isLoading
    }

    init(file: FileRef,
         descriptor: ContentTypeDescriptor,
         route: String,
         sourceDirectory: URL,
         configDirectory: URL? = nil,
         siteID: String? = nil,
         hasKnownAddress: Bool = true,
         gitCommit: @escaping NativeContentOperations.GitCommit = NativeContentOperations.processGitCommit,
         makeMicropubClient: @escaping MicropubClientFactory = TypedEntryEditorModel.defaultMicropubClientFactory()) {
        self.file = file
        self.descriptor = descriptor
        self.route = route
        self.sourceDirectory = sourceDirectory
        self.configDirectory = configDirectory
        self.siteID = siteID
        self.hasKnownAddress = hasKnownAddress
        self.gitCommit = gitCommit
        self.makeMicropubClient = makeMicropubClient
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
        if descriptor.declaration == nil, let configDirectory,
           let settings = try? await SiteConfigStore(configDirectory: configDirectory).load() {
            isCMSMode = CMSModeStatus.isProvisioned(settings: settings)
        } else {
            isCMSMode = false
        }
        declaredOptionalFlagFields = await Self.readDeclaredOptionalFlagFields(
            of: descriptor, siteDirectory: sourceDirectory)
        refusedLanguageFields = await Self.readRefusedLanguageFields(
            of: descriptor, siteDirectory: sourceDirectory)
    }

    /// Whether the form shows `field`'s control. Every kind shows except an `.optionalBool` the
    /// site's schema doesn't declare and a `.language` it refuses: a choice there would write a key
    /// the `.strict()` collection rejects, breaking the build (#2566, #2766).
    func showsControl(for field: ContentTypeField) -> Bool {
        switch field.kind {
        case .optionalBool: declaredOptionalFlagFields.contains(field.name)
        case .language: !refusedLanguageFields.contains(field.name)
        default: true
        }
    }

    /// The names of `descriptor`'s `.language` fields that its collection refuses. Disk reads, so
    /// it runs detached from the main actor.
    private nonisolated static func readRefusedLanguageFields(
        of descriptor: ContentTypeDescriptor, siteDirectory: URL
    ) async -> Set<String> {
        let names = Set(descriptor.fields.filter { $0.kind == .language }.map(\.name))
        guard !names.isEmpty, let collection = descriptor.collection else { return [] }
        return await Task.detached(priority: .userInitiated) {
            FrontmatterSchemaReader.refusedFields(names, inCollection: collection, siteDirectory: siteDirectory)
        }.value
    }

    /// The names of `descriptor`'s `.optionalBool` fields that the site's content config declares
    /// for its collection — the same declared-keys check `ContentScaffold.renderPost` applies via
    /// `FrontmatterSchemaReader` (#1716), here also following an imported schema (`notes`,
    /// `articles`). Disk reads, so it runs detached from the main actor.
    private nonisolated static func readDeclaredOptionalFlagFields(
        of descriptor: ContentTypeDescriptor, siteDirectory: URL
    ) async -> Set<String> {
        let names = descriptor.fields.filter { $0.kind == .optionalBool }.map(\.name)
        guard !names.isEmpty, let collection = descriptor.collection else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let declared = FrontmatterSchemaReader.declaredFields(
                forCollection: collection, siteDirectory: siteDirectory) ?? []
            return Set(names).intersection(declared)
        }.value
    }

    @discardableResult
    func save() async -> Bool {
        guard isDirty, !isSaving else { return true }
        isSaving = true
        defer { isSaving = false }
        // CMS mode (#800): once the site's composed Worker includes Micropub and this window has
        // a resolvable session for it, content writes go through `MicropubClient` instead of
        // file+git — the site's canonical copy moves to the deployed CMS. `SiteConfigStore.load()`
        // (not the synchronous `.read(from:)`) is deliberate: this method runs on the main actor,
        // and `.read(from:)`'s own doc comment warns it blocks the calling thread on disk I/O.
        // A collection the site brought itself stays in its files: its fields have no mf2
        // properties to send, so the CMS would store an empty post (#2675).
        if descriptor.declaration == nil, let configDirectory, let siteID,
           let settings = try? await SiteConfigStore(configDirectory: configDirectory).load(),
           CMSModeStatus.isProvisioned(settings: settings),
           let client = await makeMicropubClient(siteID, sourceDirectory) {
            return await saveViaMicropub(client: client, configDirectory: configDirectory)
        }
        return await saveViaFile()
    }

    /// The original (pre-CMS-mode) save mechanics: writes the file to disk, applies the robots
    /// side channel, and commits both to git. Also `save()`'s fallback when the site isn't
    /// CMS-mode provisioned or no Micropub session is available yet.
    ///
    /// Commit order is deliberate and predates this task's CMS-mode branch (#800 review, fix
    /// round 1): the entry file's own commit goes first, and the shared `robots-config.json`
    /// commit — conditional on it actually having changed — goes second. `applyRobotsConfig()`
    /// only computes/writes the robots file; it does *not* commit, so that order can be
    /// preserved exactly here rather than folded into one step.
    private func saveViaFile() async -> Bool {
        let descriptor = self.descriptor
        let base = contents
        let edited = values
        let newContents = TypedContentEditor.write(edited, into: base, descriptor: descriptor)
        let url = file.url
        do {
            var session = fileSession
            try await session.save(newContents, to: url)
            fileSession = session
            savedValues = edited
            warnIfNoModificationDate(after: "save")
            PublicPhoneNumbers(sourceDirectory: sourceDirectory).recordTyped(newContents, before: base)
            let robotsChanged = try applyRobotsConfig()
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

    /// CMS-mode save: projects `values` to mf2 properties (`MicropubComposerProjection`) and
    /// creates or updates the post through `client`, keyed by whether this file's `Source/`-
    /// relative path already has a synced post URL (`Config/micropubSync.json`, Task A4). Deletes
    /// mapped-but-now-absent properties on update — the two-parties concern
    /// `MicropubComposerProjection.mappedProperties(for:)`'s doc comment documents — computed
    /// fresh from the current mapped-property set rather than a cached baseline, since this model
    /// (unlike `PostComposerModel`) doesn't keep one around; deleting an already-absent property
    /// is a harmless no-op server-side.
    ///
    /// Deliberately never touches the local file or git: the CMS's stored copy is now this file's
    /// canonical content, not `Source/`'s — the read-side sync (Task A6/B1) is what reconciles
    /// `Source/` back to it. The robots-config side channel is the one exception, applied
    /// regardless of save path since it's site-wide state, not a per-post mf2 property.
    private func saveViaMicropub(client: MicropubClient, configDirectory: URL) async -> Bool {
        let relPath = relativePath(of: file.url, under: sourceDirectory)
        var syncState = MicropubContentCommitter.readSyncState(from: configDirectory)
        let status: MicropubPostStatus = values["draft"] == .flag(true) ? .draft : .published
        let properties = MicropubComposerProjection.properties(
            for: descriptor, values: values, status: status)
        do {
            if let existingURLString = syncState.first(where: { $0.value == relPath })?.key,
               let existingURL = URL(string: existingURLString) {
                let mapped = Set(MicropubComposerProjection.mappedProperties(for: descriptor))
                let cleared = mapped.subtracting(properties.keys).sorted()
                try await client.update(
                    url: existingURL, replace: properties,
                    delete: cleared.isEmpty ? nil : .properties(cleared))
            } else {
                let post = MicropubPost(properties: properties)
                let newURL = try await client.create(post)
                syncState[newURL.absoluteString] = relPath
                // Best-effort (#800 review, fix round 1): the remote post already exists once
                // `create` returns, so a failure persisting this local URL↔path bookkeeping must
                // not fail the save itself — the user's edit already took effect. A lost write
                // here only means the next save's create-vs-update lookup misses and creates a
                // second post, the same tradeoff `MicropubContentCommitter.commit()` already
                // accepts for this exact class of problem (its own `writeSyncState` calls are
                // `try?` too, for the same reason).
                try? MicropubContentCommitter.writeSyncState(syncState, to: configDirectory)
            }
            // The post itself comes back into the site's files with a sync, which adds no number.
            PublicPhoneNumbers(sourceDirectory: sourceDirectory).recordTyped(
                TypedContentEditor.write(values, into: contents, descriptor: descriptor), before: contents)
            savedValues = values
            let robotsChanged = try applyRobotsConfig()
            if robotsChanged { await commitRobotsConfig() }
            // A good save ends the failure, so the next edit doesn't bring back a stale
            // "Couldn't Save Changes" banner (#2317).
            saveFailure = nil
            return true
        } catch let error as MicropubError where error.requiresReauthorization {
            saveFailure = OwnerFacingCopy.failure(String(localized: "Sign in again to save changes to this site's CMS."))
            return false
        } catch {
            saveFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your changes to this site's CMS."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again in a few minutes."),
                error: error)
            return false
        }
    }

    /// Applies pending noindex/disallowCrawl toggle changes to the shared `robots-config.json`
    /// — writes the file and returns whether it actually changed, but does **not** commit.
    /// Factored out of `saveViaFile`/`saveViaMicropub` because it's independent of which path
    /// wrote the content itself — robots config isn't a per-post mf2 property, so CMS mode
    /// doesn't redirect it. Deliberately split from the commit step (unlike this task's first
    /// pass, #800 review fix round 1): `saveViaFile`'s entry-file commit must land *before* the
    /// robots-config commit, an ordering this method can't own without collapsing that sequence.
    private func applyRobotsConfig() throws -> Bool {
        guard hasKnownAddress else { return false }
        let robotsChanged = try RobotsConfigFile.apply(
            source: robotsSource, noindex: noindexEnabled, disallowCrawl: disallowCrawlEnabled,
            path: route, under: sourceDirectory
        )
        savedNoindexEnabled = noindexEnabled
        savedDisallowCrawlEnabled = disallowCrawlEnabled
        return robotsChanged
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
        guard let change else { return }
        switch change {
        case .none:
            break
        case .reloadable(let disk):
            adopt(disk)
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
        adopt(disk)
    }

    // MARK: Bindings used by the view

    // Binding closures capture `self` weakly: SwiftUI holds a binding for the view's lifetime, and
    // the model is replaced per selection — `[weak self]` avoids keeping a stale model alive and
    // keeps the closures safe under Swift 6's non-isolated-closure checking.
    func textBinding(_ name: String) -> Binding<String> {
        Binding(get: { [weak self] in if case .text(let s)? = self?.values[name] { return s }; return "" },
                set: { [weak self] in self?.values[name] = .text($0) })
    }
    func boolBinding(_ name: String) -> Binding<Bool> {
        Binding(get: { [weak self] in if case .flag(let b)? = self?.values[name] { return b }; return false },
                set: { [weak self] in self?.values[name] = .flag($0) })
    }
    /// Three-state binding for `.optionalBool` fields: `nil` is "not set" (the key is removed on
    /// save), distinct from an explicit `false` (#2566).
    func optionalBoolBinding(_ name: String) -> Binding<Bool?> {
        Binding(get: { [weak self] in if case .optionalFlag(let b)? = self?.values[name] { return b }; return nil },
                set: { [weak self] in self?.values[name] = .optionalFlag($0) })
    }
    func dateBinding(_ name: String) -> Binding<Date> {
        Binding(get: { [weak self] in if case .date(let d?)? = self?.values[name] { return d }; return Date(timeIntervalSince1970: 0) },
                set: { [weak self] in self?.values[name] = .date($0) })
    }
    func numberBinding(_ name: String) -> Binding<String> {
        Binding(
            get: { [weak self] in
                guard let self else { return "" }
                if let draft = self.numberDrafts[name] { return draft }
                if case .number(let n?)? = self.values[name] { return Self.displayNumber(n) }
                return ""
            },
            set: { [weak self] raw in
                guard let self else { return }
                self.numberDrafts[name] = raw
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                // Only overwrite the stored value when the draft parses (or is cleared). A mid-edit
                // unparseable draft like "3." must not clobber a previously valid number with nil.
                if trimmed.isEmpty {
                    self.values[name] = .number(nil)
                } else if let parsed = Double(trimmed) {
                    self.values[name] = .number(parsed)
                }
            }
        )
    }
    func listBinding(_ name: String) -> Binding<[String]> {
        Binding(get: { [weak self] in if case .list(let a)? = self?.values[name] { return a }; return [] },
                set: { [weak self] in self?.values[name] = .list($0) })
    }
    func recordsBinding(_ name: String) -> Binding<[[String: TypedContentEditor.FieldValue]]> {
        Binding(get: { [weak self] in if case .records(let r)? = self?.values[name] { return r }; return [] },
                set: { [weak self] in self?.values[name] = .records($0) })
    }
    func noindexBinding() -> Binding<Bool> {
        Binding(get: { [weak self] in self?.noindexEnabled ?? false },
                set: { [weak self] in self?.noindexEnabled = $0 })
    }
    func disallowCrawlBinding() -> Binding<Bool> {
        Binding(get: { [weak self] in self?.disallowCrawlEnabled ?? false },
                set: { [weak self] in self?.disallowCrawlEnabled = $0 })
    }

    /// A collection entry's robots id is its path *relative to the collection root*, extension
    /// stripped (`2026/my-note`), not the bare filename: `src/content.config.ts`'s loaders glob
    /// `**/*.md`, so `notes/2026/foo.md` and `notes/2025/foo.md` would otherwise share one id and
    /// toggling either page's robots settings would silently move the other's (#1093 review).
    /// Known residual: a frontmatter `slug:` override changes the route Astro serves but not this
    /// id — harmless here, since the id only has to be stable and unique per file.
    private var robotsSource: RobotsConfigSource {
        if let collection = descriptor.collection, let directory = descriptor.entriesDirectory {
            let root = sourceDirectory.appendingPathComponent(directory, isDirectory: true)
            return .collection(collection, id: relativePath(of: file.url.deletingPathExtension(), under: root))
        }
        return .page(file: relativePath(of: file.url, under: sourceDirectory))
    }

    // MARK: Private

    private func adopt(_ text: String) {
        let read = TypedContentEditor.read(text, descriptor: descriptor)
        values = read
        savedValues = read
        lockedFields = TypedContentEditor.lockedFields(in: text, descriptor: descriptor)
        numberDrafts.removeAll()
    }

    /// Formats a number for the editor field: integral values render without a decimal point,
    /// guarding the `Int(_:)` overflow trap for out-of-range magnitudes.
    private static func displayNumber(_ n: Double) -> String {
        if n == n.rounded(), abs(n) < 1e15 { return String(Int(n)) }
        return String(n)
    }

    /// Surface (in the debug pane) when a file has no modification date after a successful load/save:
    /// `FileDocumentIO.externalChange` keys on mtime, so a `nil` here silently disables external-change
    /// detection for this file. "Logs are sacred" — make it visible rather than failing quietly.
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
        _ = await gitCommit(sourceDirectory, rel, "anglesite: edit \(descriptor.id) \(slug)")
    }

    /// `gitCommit` stages exactly one path, so the shared robots config needs its own commit
    /// alongside the entry's — otherwise a toggle leaves the site repo permanently dirty and never
    /// reaches the container build, which clones from committed history (#1093).
    private func commitRobotsConfig() async {
        _ = await gitCommit(sourceDirectory, RobotsConfigFile.relativePath, "anglesite: update robots-config.json")
    }

    /// `hasPrefix` alone is a string check, not a path check: `notes-archive/foo.md` shares
    /// `notes` as a string prefix with a `notes` collection root, so a bare `hasPrefix(r)` would
    /// treat a sibling directory as nested inside `root` and hand back a mangled id (#1093
    /// review). Normalizing `r` to end in `/` before comparing enforces a real path boundary — the
    /// prefix must be followed by a separator (or be an exact match) to count.
    private func relativePath(of url: URL, under root: URL) -> String {
        let u = url.standardizedFileURL.path(percentEncoded: false)
        var r = root.standardizedFileURL.path(percentEncoded: false)
        if !r.hasSuffix("/") { r += "/" }
        guard u.hasPrefix(r) else { return url.lastPathComponent }
        return String(u.dropFirst(r.count)).drop(while: { $0 == "/" }).description
    }

}
