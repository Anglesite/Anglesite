// Sources/AnglesiteApp/InspectorContext.swift
import Foundation
import AnglesiteCore

/// Shared surface the inspector chrome (load/save/conflict) and File ▸ Save (SaveCommands) drive,
/// so one chrome wraps both the typed descriptor form and the plain page metadata form.
@MainActor
protocol InspectorEditorModel: AnyObject {
    var file: FileRef { get }
    var isDirty: Bool { get }
    /// True while a save's off-main write is in flight — File ▸ Save / Revert disable during it
    /// rather than racing the write with a concurrent `load()` (PR #532 review).
    var isSaving: Bool { get }
    var loadError: String? { get }
    /// The technical text behind `loadError`, for Show Details (#2292). `nil` when there is none.
    var loadErrorDetail: String? { get }
    /// The latest failed `save()`'s owner summary, or `nil`. A failed save leaves the edits dirty,
    /// so a retry has something to write (#2289).
    var saveError: String? { get }
    /// The technical text behind `saveError`, for Show Details (#2292).
    var saveErrorDetail: String? { get }
    var isLoading: Bool { get }
    var conflictDiskContents: String? { get set }
    func load() async
    @discardableResult func save() async -> Bool
    func flushBeforeLeaving() async -> Bool
    func checkExternalChange() async
    func keepMyChanges()
    func reloadFromDisk() async
}

/// What the right-hand inspector is editing for the current selection.
@MainActor
enum InspectorContext: @MainActor Identifiable {
    case typed(TypedEntryEditorModel)
    case page(PageMetadataModel)
    /// A routed page/entry with no typed descriptor or frontmatter form — e.g. a plain `.astro`
    /// page. Title, description, and body stay permanently read-only (#1100); the two
    /// search/crawling toggles are the one editable exception, since they're backed by the shared
    /// `RobotsConfigFile` rather than the page's own file (#1093). See
    /// `GenericPageInspectorModel`.
    case generic(GenericPageInspectorModel)

    var model: any InspectorEditorModel {
        switch self {
        case .typed(let m): m
        case .page(let m): m
        case .generic(let m): m
        }
    }
    var id: String { model.file.id }

    /// The page's site-absolute route, common to all three inspector model types — what
    /// `PreviewNavigation.targetURL(base:route:)` needs to build this page's live-preview URL for
    /// the "Shared as" share-card section (#2005).
    var route: String {
        switch self {
        case .typed(let m): m.route
        case .page(let m): m.route
        case .generic(let m): m.route
        }
    }

    /// `false` for an entry whose address the site works out in code (#2675): `route` is then the
    /// page that lists it.
    var hasKnownAddress: Bool {
        switch self {
        case .typed(let m): m.hasKnownAddress
        case .page(let m): m.hasKnownAddress
        case .generic: true
        }
    }

    /// Whether the file is only a copy of an entry that is edited in the site's CMS.
    var isReadOnlyCopy: Bool {
        if case .typed(let m) = self { m.isCMSMode } else { false }
    }
}

/// The unified inspector's current subject (#714 slice 3): the page selected in the navigator,
/// the component open in the main pane, the collection (directory) row selected in the sidebar,
/// or the WYSIWYG block selected in the canvas (#1588 Task 8). Derived on `SiteWindowModel`
/// (`inspectorSelection`) from the four stored sources.
@MainActor
enum InspectorSelection {
    case page(InspectorContext)
    case component(ComponentEditorModel)
    case collection(CollectionInspection)
    /// A selected WYSIWYG block (#1588 Task 8) — surfaces only while the preview pane shows the
    /// canvas in edit mode and a block is selected; see `SiteWindowModel.inspectorSelection`.
    case wysiwygBlock(WYSIWYGInspectorModel)
}
