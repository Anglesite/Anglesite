import Foundation
import Observation
import AnglesiteCore

/// Data model behind the Website inspector panel (#714 v2 slice 1) — the site-identity basics
/// (title, language, domain, stylesheets) surfaced outside the deep Website Settings sheet.
/// Deliberately thin: no conflict-detection machinery here (the deep editor,
/// `PlistEditorModel`, still owns that) — this is a quick-glance/quick-edit surface over the
/// same on-disk sources.
@MainActor
@Observable
final class WebsiteInspectorModel {
    /// The `.anglesite` package root this inspector reads/writes.
    let packageURL: URL
    private(set) var isLoading = false
    /// Why the last `load()` failed (#2292): owner copy plus the thrown error for Show Details.
    /// The inspector shows it with a Try Again button.
    private(set) var loadFailure: OwnerFacingCopy.Failure?
    var loadError: String? { loadFailure?.summary }
    /// Bindable; compared against `savedTitle` to determine dirtiness.
    var title = ""
    private var savedTitle = ""
    /// Bindable; compared against `savedLang` to determine dirtiness.
    var lang = "en"
    private var savedLang = "en"
    /// `nil` when the site has no `DOMAIN` configured. Read-only here — domain configuration
    /// lives in the deep Website Settings sheet, not this quick-glance inspector.
    private(set) var domain: String?
    /// Whether an EmDash site's Cloudflare account is on the Workers Paid plan, which turns its
    /// Worker's cache on from the next publish (#2116); `nil` for any other site, which has no such
    /// setting. Publish Site asks once; this is where the owner changes the answer.
    private(set) var workersPaidPlan: Bool?
    /// `SiteFileTree.scan`'s `.styles` group for this site, or empty if none.
    private(set) var stylesheets: [FileRef] = []
    /// Each field's last save failure (#2292): owner copy plus the thrown error for Show Details.
    /// One per field, not one shared slot: the title copy promises "Your new title is still in
    /// the Title field", so a later, successful language save must not hide it (#2391 review).
    /// Each is cleared only by its own field's next save, or when that field is no longer dirty.
    private(set) var titleFailure: OwnerFacingCopy.Failure?
    private(set) var langFailure: OwnerFacingCopy.Failure?
    private(set) var workersPlanFailure: OwnerFacingCopy.Failure?
    /// Every save failure that still applies, in field order, for the view to list.
    var saveFailures: [OwnerFacingCopy.Failure] {
        [titleFailure, langFailure, workersPlanFailure].compactMap { $0 }
    }
    /// The first save failure's summary.
    var saveError: String? { saveFailures.first?.summary }
    /// True while `saveTitle()`'s off-main read-modify-write is in flight — guards against a
    /// double-fire (e.g. a field commit racing a window close) launching two concurrent writes
    /// to the same `Info.plist`. Mirrors `PlistEditorModel.isSavingLang`'s role for its sibling.
    private(set) var isSavingTitle = false
    /// Same guard as `isSavingTitle`, for `saveLang()`'s `.site-config` write.
    private(set) var isSavingLang = false

    /// True while either bindable field has an edit not yet saved.
    var isDirty: Bool { isTitleDirty || isLangDirty }
    private var isTitleDirty: Bool { title != savedTitle }
    private var isLangDirty: Bool { lang != savedLang }

    /// A field's save was attempted but the site's title entry (`AnglesiteDisplayName` /
    /// `displayName`) is missing from `Info.plist` — shouldn't happen for a valid package, but
    /// guards against silently discarding an edit if it ever does.
    private enum SaveError: Error, LocalizedError {
        case titleEntryMissing

        var errorDescription: String? {
            switch self {
            case .titleEntryMissing:
                return "This site's Info.plist has no title entry to update."
            }
        }
    }

    /// The package's `Info.plist` marker can't be read (missing, or present but unparseable), so
    /// `SiteFileTree.layout(for:)` falls back to treating the package root as `Source/` (#2396).
    /// Nothing in that layout is the site's real settings, so the inspector neither shows nor
    /// saves any of them.
    private struct MarkerUnreadable: Error {}

    private struct LoadResult: Sendable {
        let title: String
        let lang: String
        let domain: String?
        let workersPaidPlan: Bool?
        let stylesheets: [FileRef]
    }

    /// Gives the site its new name everywhere else: the page header, the Sites list and Website
    /// Settings. Returns the error when that failed.
    typealias Rename = @MainActor (_ title: String) async -> (any Error)?
    private let rename: Rename?

    /// - Parameters:
    ///   - packageURL: The `.anglesite` package root.
    ///   - rename: Runs after `saveTitle()` wrote the title to the package. `nil` renames nothing else.
    init(packageURL: URL, rename: Rename? = nil) {
        self.packageURL = packageURL
        self.rename = rename
    }

    /// Shows a name that the site got elsewhere (Website Settings, the Sites list), so that Title is
    /// the same value in each place. A title that the owner is changing here stays.
    func siteWasRenamed(to name: String) {
        guard loadFailure == nil, !isLoading else { return }
        if !isTitleDirty { title = name }
        savedTitle = name
    }

    /// Re-entrancy guarded: the view's Try Again could otherwise start overlapping loads that
    /// race to set the fields (#2391 review).
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        loadFailure = nil
        let layout = SiteFileTree.layout(for: packageURL)
        let packageURL = packageURL
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try Self.loadFromDisk(layout: layout, packageURL: packageURL)
            }.value
            title = result.title
            savedTitle = result.title
            lang = result.lang
            savedLang = result.lang
            domain = result.domain
            workersPaidPlan = result.workersPaidPlan
            stylesheets = result.stylesheets
        } catch is MarkerUnreadable {
            loadFailure = WebsiteInspectorFailure.loadFileDamaged()
        } catch {
            loadFailure = WebsiteInspectorFailure.load(error)
        }
    }

    private nonisolated static func loadFromDisk(layout: SiteFileTree.Layout, packageURL: URL) throws -> LoadResult {
        // Without the marker, `layout.sourceDir` is the package root, so `.site-config` below
        // would be read from (and a language save would write to) the wrong place (#2396).
        guard let infoPlistURL = layout.infoPlist else { throw MarkerUnreadable() }
        var title = ""
        let loaded = try PlistDocumentIO.load(infoPlistURL)
        if let entry = loaded.entries.first(where: PlistEditorModel.isWebsiteTitleEntry),
           case .string(let value) = entry.value {
            title = value
        }
        // The same name as the window title, the Sites list and Website Settings.
        if let configDir = layout.configDir,
           let name = (try? SiteConfigStore.read(from: configDir))?.displayNameOverride {
            title = name
        }
        let configURL = layout.sourceDir.appendingPathComponent(".site-config")
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let lang = SiteLanguageAsset.parseSettings(from: config).lang
        let host = WebsiteAnalyticsAsset.bestHost(from: config, fallback: "")
        let domain = host.isEmpty ? nil : host
        let workersPaidPlan = layout.configDir.flatMap {
            EmDashDeployTarget.workersPaidPlanSetting(sourceDirectory: layout.sourceDir, configDirectory: $0)
        }
        let stylesheets = SiteFileTree.scan(siteRoot: packageURL)[.styles] ?? []
        return LoadResult(title: title, lang: lang, domain: domain, workersPaidPlan: workersPaidPlan, stylesheets: stylesheets)
    }

    /// Saves the title and renames the site to it.
    ///
    /// The title counts as saved only once both are done, so a failed rename keeps the edit and the
    /// next save tries again. A blank title puts the saved one back: a site always has a name.
    ///
    /// - Parameter evenIfUnchanged: Renames the site again when the title has no edit. The owner's
    ///   Return in the field asks for this: it repairs a page header that still shows an older name.
    @discardableResult
    func saveTitle(evenIfUnchanged: Bool = false) async -> Bool {
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if newTitle.isEmpty { title = savedTitle }
        guard !newTitle.isEmpty, isTitleDirty || evenIfUnchanged else {
            titleFailure = nil
            return true
        }
        guard !isSavingTitle else { return false }
        isSavingTitle = true
        titleFailure = nil
        defer { isSavingTitle = false }
        guard let infoPlistURL = SiteFileTree.layout(for: packageURL).infoPlist else {
            titleFailure = WebsiteInspectorFailure.titleFileDamaged(nil)
            return false
        }
        let typed = title
        do {
            try await Task.detached(priority: .userInitiated) {
                var loaded = try PlistDocumentIO.load(infoPlistURL).entries
                guard let index = loaded.firstIndex(where: PlistEditorModel.isWebsiteTitleEntry) else {
                    throw SaveError.titleEntryMissing
                }
                loaded[index].value = .string(newTitle)
                try PlistDocumentIO.save(loaded, to: infoPlistURL)
            }.value
            if let error = await rename?(newTitle) {
                titleFailure = PlistEditorModel.makeTitleRenameFailure(for: error)
                return false
            }
            // Text typed while this ran stays, as an unsaved edit.
            if title == typed { title = newTitle }
            savedTitle = newTitle
            return true
        } catch SaveError.titleEntryMissing {
            titleFailure = WebsiteInspectorFailure.titleFileDamaged(SaveError.titleEntryMissing)
            return false
        } catch {
            titleFailure = WebsiteInspectorFailure.title(error)
            return false
        }
    }

    /// Flushes every dirty field. Used by `SiteWindowModel.close(...)`/`handleSiteChanged()` as a
    /// last-writer-wins teardown save — the website inspector's mirror of `InspectorEditorModel
    /// .save()`, which the selection inspector's teardown already calls unconditionally and relies
    /// on to no-op when clean. `saveTitle()`/`saveLang()` each guard on their own dirty flag the
    /// same way, so calling both unconditionally here is safe to call even when nothing changed.
    @discardableResult
    func saveAll() async -> Bool {
        let titleSaved = await saveTitle()
        let langSaved = await saveLang()
        return titleSaved && langSaved
    }

    /// Records a changed Workers plan answer for an EmDash site. Saved at once, like a toggle; the
    /// Worker picks it up at the next publish, which writes its config from the answer.
    func saveWorkersPaidPlan(_ paid: Bool) async {
        guard workersPaidPlan != nil, workersPaidPlan != paid else { return }
        workersPlanFailure = nil
        // `configDir` is nil only when the marker can't be read (#2396): say so, don't skip quietly.
        guard let configDir = SiteFileTree.layout(for: packageURL).configDir else {
            workersPlanFailure = WebsiteInspectorFailure.workersPlanFileDamaged()
            return
        }
        do {
            try await EmDashDeployTarget.recordWorkersPlan(paid: paid, configDirectory: configDir)
            workersPaidPlan = paid
        } catch {
            workersPlanFailure = WebsiteInspectorFailure.workersPlan(error)
        }
    }

    @discardableResult
    func saveLang() async -> Bool {
        guard isLangDirty else {
            langFailure = nil
            return true
        }
        guard !isSavingLang else { return false }
        isSavingLang = true
        langFailure = nil
        defer { isSavingLang = false }
        // The marker can go away after a good load. Without it `sourceDir` is the package root,
        // and the write would leave a stray `.site-config` there and change nothing (#2396).
        let layout = SiteFileTree.layout(for: packageURL)
        guard layout.infoPlist != nil else {
            langFailure = WebsiteInspectorFailure.languageFileDamaged()
            return false
        }
        let sourceDir = layout.sourceDir
        let settings = SiteLanguageAsset.Settings(lang: lang)
        do {
            try await Task.detached(priority: .userInitiated) {
                try SiteLanguageAsset.install(settings, siteDirectory: sourceDir)
            }.value
            lang = settings.lang
            savedLang = settings.lang
            return true
        } catch {
            langFailure = WebsiteInspectorFailure.language(error)
            return false
        }
    }
}

/// The Website inspector's owner-facing failure copy (#2292): what happened, what is safe, and the
/// next step. The thrown error goes only in `detail` (Show Details). A failed save keeps the edit
/// in its field (`title`/`lang` stay dirty), so each "safe" sentence says so.
enum WebsiteInspectorFailure {
    static func load(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't read this site's settings."),
            safe: String(localized: "Nothing was changed."),
            next: String(localized: "Click Try Again."),
            error: error)
    }

    /// `Info.plist` is missing or unreadable (#2396). No field can be shown or saved, and a retry
    /// can't fix the file, so there is no next step to offer; Try Again stays for a file that
    /// comes back (a sync that finishes, a restore).
    static func loadFileDamaged() -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite can't show or change these settings because this site's information file is damaged."),
            safe: String(localized: "Nothing was changed."))
    }

    /// The marker went away after the inspector loaded (#2396).
    static func languageFileDamaged() -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save the website language because this site's information file is damaged."),
            safe: String(localized: "Your new language is still in the Language field, and your published site is unchanged."))
    }

    /// The marker went away after the inspector loaded (#2396).
    static func workersPlanFileDamaged() -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save your Workers plan choice because this site's information file is damaged."),
            safe: String(localized: "The switch shows the choice that is saved."))
    }

    /// `Info.plist` is missing, or has no title entry. A retry can't fix that, so there is no
    /// next step to offer.
    static func titleFileDamaged(_ error: (any Error)?) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save the title because this site's information file is damaged."),
            safe: String(localized: "Your new title is still in the Title field, and your published site is unchanged."),
            error: error)
    }

    static func title(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save the title."),
            safe: String(localized: "Your new title is still in the Title field, and your published site is unchanged."),
            next: String(localized: "Click in the Title field and press Return to try again."),
            error: error)
    }

    static func language(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save the website language."),
            safe: String(localized: "Your new language is still in the Language field, and your published site is unchanged."),
            next: String(localized: "Click in the Language field and press Return to try again."),
            error: error)
    }

    /// `workersPaidPlan` keeps its old value on failure, so the switch shows the saved answer.
    static func workersPlan(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save your Workers plan choice."),
            safe: String(localized: "The switch shows the choice that is saved."),
            next: String(localized: "Click the switch again to try again."),
            error: error)
    }
}
