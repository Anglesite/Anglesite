import SwiftUI
import AppKit
import WebKit
import AnglesiteCore

/// Drives the Effects gallery sheet (Website ▸ Effects…, formerly Animations, #1007/#768):
/// resolves the bundled template, decodes its curated `integrations/effects.json` catalog (legacy
/// `@astroanimate/core` micro-animations plus the newer hand-authored, placeable visual effects),
/// and tracks the selected entry. Catalog load failures (missing/unbundled template, malformed
/// manifest) surface as a plain error view — never a crash — since this is a browse-only surface
/// with no write path of its own; placement (see `EffectPlacementController`) is the one exception.
@MainActor
@Observable
final class EffectsGalleryModel {
    private(set) var catalog: EffectCatalog?
    private(set) var templateDirectory: URL?
    /// Owner copy (#2292) when the gallery can't load; the raw reason goes only in `detail`.
    private(set) var loadFailure: OwnerFacingCopy.Failure?
    var selectedComponent: String?
    /// The owner's plain-language search text. Non-empty switches the sidebar to a flat, ranked
    /// "Results" list (#2180).
    var query = ""

    /// True while the query has any non-whitespace text.
    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Ranked matches for the current query; empty when not searching.
    var results: [EffectCatalogEntry] {
        guard isSearching, let catalog else { return [] }
        return catalog.search(query)
    }

    /// The on-device model's guesses for a query that search finds nothing for (#2171); empty
    /// otherwise.
    private(set) var closestMatches: [EffectCatalogEntry] = []
    /// True while the model is looking.
    private(set) var isFindingClosestMatches = false

    /// `catalog` lets tests skip ``load()``, which reads the bundled template.
    init(catalog: EffectCatalog? = nil) {
        self.catalog = catalog
    }

    /// Whether search came up empty for enough text to describe an effect.
    var wantsClosestMatches: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 && results.isEmpty && catalog != nil
    }

    /// Asks `matcher` for the current query and selects its best match. The answer is dropped if
    /// the owner typed on meanwhile, even if they then went back to the same text: that started a
    /// newer request and cancelled this one.
    func findClosestMatches(using matcher: EffectClosestMatcher) async {
        guard wantsClosestMatches, let catalog else { return }
        let asked = query
        isFindingClosestMatches = true
        let matches = await matcher.matches(for: asked, in: catalog)
        guard !Task.isCancelled, query == asked else { return }
        isFindingClosestMatches = false
        closestMatches = matches
        if let first = matches.first { selectedComponent = first.component }
    }

    /// Keeps the detail pane on something visible: if the selection fell out of the results, move
    /// to the top result; with zero results the existing selection stays.
    func queryDidChange() {
        closestMatches = []
        isFindingClosestMatches = false
        guard isSearching, let first = results.first else { return }
        if !results.contains(where: { $0.component == selectedComponent }) {
            selectedComponent = first.component
        }
    }

    /// Clears the query and selects the first entry of `category` (empty-state shortcut).
    func browse(_ category: EffectCategory) {
        query = ""
        if let first = catalog?.entries(in: category).first {
            selectedComponent = first.component
        }
    }

    var selectedEntry: EffectCatalogEntry? {
        guard let selectedComponent, let catalog else { return nil }
        return catalog.entries.first { $0.component == selectedComponent }
    }

    func load() {
        guard catalog == nil, loadFailure == nil else { return }
        let resolution = TemplateRuntime.resolve()
        guard let templateDirectory = resolution.url else {
            loadFailure = EffectsGalleryFailure.templateMissing(detail: resolution.description)
            return
        }
        do {
            let catalog = try EffectCatalog.load(templateDirectory: templateDirectory)
            self.templateDirectory = templateDirectory
            self.catalog = catalog
            selectedComponent = catalog.entries.first?.component
        } catch {
            loadFailure = EffectsGalleryFailure.catalog(error)
        }
    }

    func demoURL(for entry: EffectCatalogEntry) -> URL? {
        guard let templateDirectory else { return nil }
        return EffectCatalog.demoURL(templateDirectory: templateDirectory, component: entry.component)
    }
}

/// Owner-facing copy for an Effects gallery that can't load (#2292). Both causes are a problem
/// with the app's own bundled files (the website template, or its effects list), so a retry
/// fails the same way and the next step is to reinstall, the same as a missing template when
/// creating a site. The raw reason goes only in `detail`.
enum EffectsGalleryFailure {
    private static var safe: String { String(localized: "Your site is unchanged.") }
    private static var reinstall: String { String(localized: "Reinstall Anglesite, then try again.") }

    static func templateMissing(detail: String) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite can't show its effects because part of the app is missing."),
                safe: safe, next: reinstall),
            detail: detail)
    }

    static func catalog(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't load its list of effects."),
            safe: safe, next: reinstall, error: error)
    }
}

/// The Effects gallery sheet (Website ▸ Effects…, #768): browse the site template's curated,
/// CSP-safe effects catalog, preview each one's prerendered demo, copy its ready-to-paste
/// snippet, or — for entries with a `placement` — apply it directly to the page via
/// `EffectPlacementController`'s click-to-place flow. Sidebar groups entries by `EffectCategory`
/// under two headings (Micro-interactions / Visual effects); detail shows the owner description,
/// key-props table, a live demo `WKWebView`, Copy Snippet, and (when placeable) Apply to Page.
///
/// `controller`, `enterOverlayMode`, and `exitOverlayMode` are injected by the caller (Task 12:
/// `SiteWindow`/`SiteWindowModel`, which own the live preview's `WKWebView` and construct the
/// per-window `EffectPlacementController`) — this view has no WKWebView dependency of its own.
///
/// Once a placement starts, this sheet is out of the picture: it dismisses itself and the
/// placement HUD (``EffectPlacementHUD``, rendered on the site window) takes over. A sheet is
/// window-modal, so leaving it up would block clicks to the live preview the owner is being asked
/// to click (#768 final review, Finding 4).
struct EffectsGalleryView: View {
    @State private var model = EffectsGalleryModel()
    let controller: EffectPlacementController
    let enterOverlayMode: () -> Void
    let exitOverlayMode: () -> Void
    /// Finds near misses when search finds nothing (#2171); `nil` when the on-device model can't be
    /// used, and then the gallery works as it does without it.
    var closestMatcher: EffectClosestMatcher?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @State private var lastAnnouncedCount: Int?

    /// Set by ``startPlacement(for:)`` immediately before dismissing this sheet, so `onDisappear`
    /// can tell "the owner closed the gallery" from "the gallery handed off to the placement HUD".
    /// Without it, the hand-off's own dismissal would cancel the pick it just started.
    @State private var didHandOffToPlacement = false

    var body: some View {
        NavigationStack {
            galleryContent
                .navigationTitle("Effects")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .frame(minWidth: 760, minHeight: 520)
        .task { model.load() }
        .onChange(of: model.query) { _, _ in
            model.queryDidChange()
            announceResultCount()
        }
        // Restarts on every keystroke, so the model is asked only once the owner pauses.
        .task(id: model.query) {
            guard let closestMatcher, model.wantsClosestMatches else { return }
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            await model.findClosestMatches(using: closestMatcher)
            guard !Task.isCancelled, !model.closestMatches.isEmpty else { return }
            let count = model.closestMatches.count
            AccessibilityNotification.Announcement(count == 1
                ? String(localized: "1 close match found")
                : String(localized: "\(count) close matches found")).post()
        }
        // Any dismissal that isn't a placement hand-off cancels an in-progress pick (#768 final
        // review, Finding 2). `.onExitCommand` alone covered Esc but not Done — or a click on the
        // dimmed parent, or a programmatic dismiss — each of which used to leave the controller
        // `.picking` and the page bridge's click-capture listener live, so the owner's next unrelated
        // click on the preview was silently swallowed and applied as an insert. `cancel()` is a
        // no-op when nothing is in progress, so the non-placement case costs nothing.
        .onDisappear {
            guard !didHandOffToPlacement else { return }
            controller.cancel()
        }
    }

    /// Starts a pick and gets out of the way: the gallery is a window-modal sheet, so it has to be
    /// dismissed before the owner can click the live preview underneath it at all (#768 final
    /// review, Finding 4). From here on the placement HUD on the site window
    /// (``EffectPlacementHUD``, presented by `SiteWindow`) owns the interaction — including Cancel
    /// and Esc — so cancelling never means reopening this sheet.
    private func startPlacement(for entry: EffectCatalogEntry) {
        didHandOffToPlacement = true
        controller.startPlacement(
            for: entry, enterOverlayMode: enterOverlayMode, exitOverlayMode: exitOverlayMode)
        dismiss()
    }

    /// VoiceOver: say how many effects the current query found (#2180).
    private func announceResultCount() {
        guard model.isSearching else { lastAnnouncedCount = nil; return }
        let count = model.results.count
        // Only speak when the count changes, so typing doesn't stack announcements per keystroke.
        guard count != lastAnnouncedCount else { return }
        lastAnnouncedCount = count
        let message = switch count {
        case 0: String(localized: "No effects found")
        case 1: String(localized: "1 effect found")
        default: String(localized: "\(count) effects found")
        }
        AccessibilityNotification.Announcement(message).post()
    }

    @ViewBuilder private var galleryContent: some View {
        if let loadFailure = model.loadFailure {
            ContentUnavailableView {
                Label("Effects Unavailable", systemImage: "sparkles.slash")
            } description: {
                Text(loadFailure.summary)
                if let detail = loadFailure.detail { FailureDetailsView(detail: detail) }
            }
        } else if let catalog = model.catalog {
            NavigationSplitView {
                sidebar(catalog)
            } detail: {
                if let entry = model.selectedEntry {
                    EffectDetailView(
                        entry: entry,
                        demoURL: model.demoURL(for: entry),
                        controller: controller,
                        startPlacement: { startPlacement(for: $0) })
                } else {
                    ContentUnavailableView(
                        "No Component Selected",
                        systemImage: "wand.and.stars")
                }
            }
        } else {
            ProgressView("Loading effects…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Sidebar list, grouped under two contiguous headings. `EffectCategory` cases are ordered by
    /// group in `Self.microInteractionCategories`/`Self.visualEffectCategories` rather than
    /// nesting `Section` inside `Section`: a `List` on macOS is not guaranteed to render a
    /// two-level Section hierarchy with both headers visible (and this can only be confirmed by
    /// eye in a running app, which isn't available while authoring this change) — a flat `Section`
    /// per category plus a plain `Text` group-header row above each group's first category is the
    /// construct known to render correctly in a macOS sidebar `List`.
    @ViewBuilder
    private func sidebar(_ catalog: EffectCatalog) -> some View {
        Group {
            if model.isSearching {
                searchSidebar(catalog)
            } else {
                List(selection: $model.selectedComponent) {
                    sidebarGroup(catalog, title: "Micro-interactions", categories: Self.microInteractionCategories)
                    sidebarGroup(catalog, title: "Visual effects", categories: Self.visualEffectCategories)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        .searchable(text: $model.query, placement: .sidebar, prompt: "Describe the effect")
        .searchFocused($searchFocused)
        // ⌘F focuses the search field (docs/mac-assed-app-spec.md); a sheet doesn't always get the
        // system Find binding for free.
        .background {
            Button("Find") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
    }

    /// Flat, rank-ordered "Results" list; with no results, the model's "Closest matches" when it
    /// has any (#2171), or the empty state with one button per category.
    @ViewBuilder
    private func searchSidebar(_ catalog: EffectCatalog) -> some View {
        let results = model.results
        if results.isEmpty, !model.closestMatches.isEmpty {
            List(selection: $model.selectedComponent) {
                Section("Closest matches") {
                    ForEach(model.closestMatches) { entry in
                        Text(entry.title).tag(entry.component)
                    }
                }
            }
        } else if results.isEmpty {
            VStack(spacing: 8) {
                ContentUnavailableView.search(text: model.query)
                if model.isFindingClosestMatches {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Looking for close matches…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(EffectCategory.allCases.filter { !catalog.entries(in: $0).isEmpty }, id: \.self) { category in
                    Button(category.displayName) { model.browse(category) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom)
        } else {
            List(selection: $model.selectedComponent) {
                Section("Results") {
                    ForEach(results) { entry in
                        Text(entry.title).tag(entry.component)
                    }
                }
            }
        }
    }

    private static let microInteractionCategories: [EffectCategory] = [.text, .cards, .buttons, .backgrounds, .navigation]
    private static let visualEffectCategories: [EffectCategory] = [.canvasBackground, .cursorReactive, .scrollDriven, .generativeArt, .scenes3D]

    @ViewBuilder
    private func sidebarGroup(_ catalog: EffectCatalog, title: String, categories: [EffectCategory]) -> some View {
        let nonEmptyCategories = categories.filter { !catalog.entries(in: $0).isEmpty }
        if !nonEmptyCategories.isEmpty {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(nonEmptyCategories, id: \.self) { category in
                Section(category.displayName) {
                    ForEach(catalog.entries(in: category)) { entry in
                        Text(entry.title).tag(entry.component)
                    }
                }
            }
        }
    }
}

extension EffectCategory {
    /// Sidebar/section title.
    var displayName: String {
        switch self {
        case .text: "Text"
        case .cards: "Cards"
        case .buttons: "Buttons"
        case .backgrounds: "Backgrounds"
        case .navigation: "Navigation"
        case .canvasBackground: "Canvas Backgrounds"
        case .cursorReactive: "Cursor-Reactive"
        case .scrollDriven: "Scroll-Driven"
        case .generativeArt: "Generative Art"
        case .scenes3D: "3D Scenes"
        }
    }
}

/// Detail pane for one catalog entry: description, key-props table, live demo, Copy Snippet, and
/// — when `entry.placement` is non-nil — Apply to Page, which hands off to `controller`'s
/// click-to-place flow.
private struct EffectDetailView: View {
    let entry: EffectCatalogEntry
    let demoURL: URL?
    @Bindable var controller: EffectPlacementController
    /// Hands the entry back to `EffectsGalleryView.startPlacement(for:)`, which arms the
    /// controller *and* dismisses the gallery so the live preview is clickable.
    let startPlacement: (EffectCatalogEntry) -> Void
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry.title).font(.title2.bold())
            Text(entry.ownerDescription).foregroundStyle(.secondary)

            if !entry.keyProps.isEmpty {
                keyPropsTable
            }

            if let demoURL {
                EffectDemoWebView(url: demoURL)
                    .frame(minHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
            }

            HStack {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.snippet, forType: .string)
                    didCopy = true
                } label: {
                    Label(didCopy ? "Copied" : "Copy Snippet", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .onChange(of: entry.component) { _, _ in didCopy = false }

                if entry.placement != nil {
                    Button {
                        startPlacement(entry)
                    } label: {
                        Label("Apply to Page…", systemImage: "hand.tap")
                    }
                    .disabled(controller.state != .idle)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var keyPropsTable: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Key Props").font(.headline)
            ForEach(entry.keyProps.sorted(by: { $0.key < $1.key }), id: \.key) { key, description in
                HStack(alignment: .top, spacing: 6) {
                    Text(key).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    Text(description)
                }
            }
        }
    }
}

/// Loads a prerendered demo page (self-contained HTML with inline `<style>` only, no `<script>`
/// tags — enforced by the template's curation tests) via `loadFileURL`, scoped to the template
/// directory so the demo's sibling assets (if any) would also resolve.
private struct EffectDemoWebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.isInspectable = true
        loadIfNeeded(webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        loadIfNeeded(webView)
    }

    private func loadIfNeeded(_ webView: WKWebView) {
        guard webView.url != url else { return }
        // Read access to the demo file's own directory covers the demo itself; sibling assets
        // (if a future demo needs any) would resolve the same way.
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
}
