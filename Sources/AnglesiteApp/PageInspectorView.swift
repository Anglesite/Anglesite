// Sources/AnglesiteApp/PageInspectorView.swift
import SwiftUI
import AnglesiteCore

/// Right-hand inspector content for the selected page. Renders the typed descriptor form or the
/// plain title/description form, wrapped in shared chrome (header + dirty/Save, off-main load,
/// external-change conflict alert; ⌘S arrives via File ▸ Save, see SaveCommands). Phase 1 has a
/// single "Page" section; a tab picker for
/// selection-level editing comes in Phase 3.
struct PageInspectorView: View {
    let context: InspectorContext
    /// Dev-server origin, threaded from `SiteWindow`/`SiteInspectorView`; nil until the preview
    /// server is up. Combined with `context.route` (via `PreviewNavigation.targetURL`) to give
    /// the "Shared as" section this page's live-preview URL to fetch a share card for (#2005).
    var previewBaseURL: URL?
    /// The "Couldn't save" banner's Try Again (#2289). `SiteWindow` passes File ▸ Save
    /// (`SiteWindowModel.saveAllEdits()`), which also catches the running site up after an
    /// inspector save (#1851); a direct `model.save()` would skip that.
    var onRetrySave: () -> Void = {}
    /// The window's model of the page's other languages (#2947); `nil` leaves the section out.
    var translations: TranslationsModel?

    private var pageURL: URL? {
        guard context.hasKnownAddress else { return nil }
        return previewBaseURL.map { PreviewNavigation.targetURL(base: $0, route: context.route) }
    }

    var body: some View {
        // `.id(context.id)` (the selected file's identity, from `InspectorContext.id`) forces
        // SwiftUI to treat a selection change as a brand-new view identity rather than an update
        // to the existing one — otherwise every `@State` in the form subtree (title/description
        // fields, `LanguagePicker`'s freeform-edit flag, …) survives the switch and can leak from
        // one file's editor into another's (e.g. "Other…" chosen with nothing typed on page A
        // still showing once the selection moves to page B, misrepresenting page B's actual
        // inheriting `lang`).
        Group {
            switch context {
            case .typed(let model):
                InspectorChrome(model: model, onRetrySave: onRetrySave) { TypedEntryForm(model: model, pageURL: pageURL, translations: translations) }
            case .page(let model):
                InspectorChrome(model: model, onRetrySave: onRetrySave) { PageMetadataForm(model: model, pageURL: pageURL, translations: translations) }
            case .generic(let model):
                InspectorChrome(model: model, onRetrySave: onRetrySave) { GenericPageInfoForm(model: model, pageURL: pageURL, translations: translations) }
            }
        }
        .id(context.id)
    }
}

/// Identity + the two shared search/crawling toggles for a page with no other editable metadata
/// (e.g. a plain `.astro` page) — see `GenericPageInspectorModel` (#1100, #1093).
private struct GenericPageInfoForm: View {
    @Bindable var model: GenericPageInspectorModel
    var pageURL: URL?
    var translations: TranslationsModel?

    var body: some View {
        Form {
            LabeledContent("Route", value: model.route)
            if let translations {
                TranslationsSection(model: translations, file: model.file.url, route: model.route)
            }
            RobotsSettingsSection(route: model.route, noindex: model.noindexBinding(), disallowCrawl: model.disallowCrawlBinding())
            SharePreviewSection(pageURL: pageURL)
            Section {
                Text("Title, description, and body can't be edited for this page type yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// The form for a plain (non-typed) frontmatter page: title, description, and the two shared
/// search/crawling toggles.
private struct PageMetadataForm: View {
    @Bindable var model: PageMetadataModel
    var pageURL: URL?
    var translations: TranslationsModel?

    var body: some View {
        Form {
            TextField("Title", text: model.titleBinding())
            VStack(alignment: .leading) {
                Text("Description").font(.caption).foregroundStyle(.secondary)
                TextField("", text: model.descriptionBinding(), axis: .vertical).lineLimit(2...6)
                    .accessibilityLabel("Description")
            }
            LanguageSettingsSection(tag: model.langBinding(), siteDefaultTag: model.siteDefaultLangTag)
            if model.hasKnownAddress {
                if let translations {
                    TranslationsSection(model: translations, file: model.file.url, route: model.route)
                }
                RobotsSettingsSection(route: model.route, noindex: model.noindexBinding(), disallowCrawl: model.disallowCrawlBinding())
            }
            SharePreviewSection(pageURL: pageURL)
        }
        .formStyle(.grouped)
    }
}

/// Two independent per-page controls, shared by all three inspector form variants (#1093).
/// `noindex` and `disallowCrawl` are intentionally separate toggles, not one checkbox — see
/// docs/superpowers/specs/2026-07-30-robots-noindex-design.md for why combining them is a known
/// SEO anti-pattern (a crawler blocked by `disallowCrawl` never sees a `noindex` tag it can't fetch).
///
/// `route` exists for one reason: on the home page, "Block crawling entirely" emits `Disallow: /`,
/// which blocks the *whole site*, not one page. That consequence is invisible in an ordinary
/// checkbox, so it gets a confirmation phrased about what happens to the owner's site (AGENTS.md ▸
/// "The app advises; it does not delegate the decision").
struct RobotsSettingsSection: View {
    let route: String
    @Binding var noindex: Bool
    @Binding var disallowCrawl: Bool
    @State private var confirmingWholeSiteBlock = false

    /// Only the home page's route makes `Disallow:` site-wide; every other route disallows itself.
    private var blocksWholeSite: Bool { route == "/" }

    /// Intercepts only the off → on transition on the home page. Until the alert is confirmed the
    /// getter still reports the unchanged value, so the toggle snaps back to off on cancel.
    private var disallowCrawlProxy: Binding<Bool> {
        Binding(
            get: { disallowCrawl },
            set: { wants in
                if wants, blocksWholeSite {
                    confirmingWholeSiteBlock = true
                } else {
                    disallowCrawl = wants
                }
            }
        )
    }

    var body: some View {
        Section("Search & Crawling") {
            Toggle("Hide from search results", isOn: $noindex)
            Toggle("Block crawling entirely", isOn: disallowCrawlProxy)
                .help("Stronger than \"Hide from search results\" — well-behaved crawlers won't fetch this page at all, so a noindex tag on it would never be seen.")
        }
        .alert("Block crawling entirely for your whole site?", isPresented: $confirmingWholeSiteBlock) {
            Button("Cancel", role: .cancel) { }
            // Return-key default (#1736) — see the revert alert in `SiteWindow` for why the
            // default sits on the action rather than on Cancel. Reversible: the toggle above
            // turns it straight back off.
            Button("Block Crawling", role: .destructive) { disallowCrawl = true }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("This is your home page — search engines won't be able to crawl any page reachable only through it.")
        }
    }
}

/// "Shared as" — a preview of what a link to this page would look like pasted into Mastodon,
/// Bluesky, Slack, iMessage, or LinkedIn (#2005). Shared by all three inspector form variants,
/// like `RobotsSettingsSection` above. Read-only: it reflects the title/description fields a few
/// rows above it in the same inspector, not an editable surface of its own.
///
/// Three states, none of them an alert or a modal (spec default 5): fetching, fetched, and
/// unavailable — the last covers both "no dev-server URL yet" and "the fetch failed," collapsed
/// into one plain sentence about the owner's site rather than distinguishing causes the owner
/// can't act on differently.
///
/// The picker changes the card to one network's own arrangement (#1995); `SharePreviewLayout` in
/// AnglesiteCore holds the rules. The choice is kept per window, so it stays as the owner goes
/// from page to page.
struct SharePreviewSection: View {
    /// This page's live-preview URL, or nil when the dev server isn't ready yet — in which case
    /// this section renders the unavailable state and issues no network request.
    let pageURL: URL?
    var fetchMetadata: @Sendable (URL) async throws -> LinkMetadata = { try await LinkMetadataFetcher().fetch(url: $0) }

    @SceneStorage("inspector.sharePreviewNetwork") private var network: SharePreviewNetwork = .general
    @State private var card: SharePreviewCard?
    /// The card's picture, once loaded. Held as an image and not left to `AsyncImage`, because a
    /// network's arrangement depends on the picture's size.
    @State private var picture: NSImage?
    // Seeded from `pageURL` at init, not `false`, so a page with a known URL renders the loading
    // state on its very first frame instead of a one-frame flash of "unavailable" before `.task`
    // below gets to flip it (code review finding).
    @State private var isFetching: Bool

    init(pageURL: URL?, fetchMetadata: @escaping @Sendable (URL) async throws -> LinkMetadata = { try await LinkMetadataFetcher().fetch(url: $0) }) {
        self.pageURL = pageURL
        self.fetchMetadata = fetchMetadata
        _isFetching = State(initialValue: pageURL != nil)
    }

    var body: some View {
        Section("Shared as") {
            content
        }
        // Refetches whenever the selection's page identity changes (including to/from nil) —
        // not on every keystroke in the title/description fields above (spec default 6).
        .task(id: pageURL) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if isFetching {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading preview…").foregroundStyle(.secondary)
            }
        } else if let card {
            Picker("Show as", selection: $network) {
                ForEach(SharePreviewNetwork.allCases, id: \.self) { network in
                    Text(network.label).tag(network)
                }
            }
            SharePreviewCardBody(layout: card.layout(for: network, pictureSize: picture?.pixelSize), picture: picture)
        } else {
            Text("Anglesite can't preview this page's share card until the site preview is running.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func load() async {
        // Clears synchronously, before the first suspension point, so a selection change never
        // leaves the previous page's card showing while the new one loads.
        card = nil
        picture = nil
        guard let pageURL else {
            isFetching = false
            return
        }
        isFetching = true
        do {
            let metadata = try await fetchMetadata(pageURL)
            guard !Task.isCancelled else { return }
            card = SharePreviewCard.make(from: metadata, pageURL: pageURL)
        } catch {
            // Folded into the same unavailable sentence as "no dev-server URL" — see the type doc.
            guard !Task.isCancelled else { return }
        }
        // The texts show now; the picture joins them when it arrives, and its place stays grey if
        // it never does.
        isFetching = false
        guard let imageURL = card?.imageURL,
              let (data, _) = try? await URLSession.shared.data(from: imageURL),
              !Task.isCancelled
        else { return }
        picture = NSImage(data: data)
    }
}

extension SharePreviewNetwork {
    /// The name in the "Show as" picker.
    fileprivate var label: String {
        switch self {
        case .general: String(localized: "General")
        case .mastodon: "Mastodon"
        case .bluesky: "Bluesky"
        case .messages: String(localized: "Messages")
        }
    }
}

extension NSImage {
    /// The size in pixels, which `size` (in points) isn't for a picture with its own resolution.
    fileprivate var pixelSize: SharePreviewLayout.PictureSize? {
        representations.first.map { .init(width: $0.pixelsWide, height: $0.pixelsHigh) }
    }
}

/// The card body itself, drawn as its `SharePreviewLayout` says — each text individually
/// accessible to VoiceOver, with the picture marked decorative since the texts already carry
/// everything it would (spec default 5's VoiceOver criterion).
private struct SharePreviewCardBody: View {
    let layout: SharePreviewLayout
    let picture: NSImage?

    var body: some View {
        Group {
            switch layout.picture {
            case .none:
                texts
            case .banner(let aspectRatio):
                VStack(alignment: .leading, spacing: 6) {
                    banner(aspectRatio: aspectRatio)
                    texts
                }
            case .thumbnail:
                HStack(spacing: 8) {
                    croppedPicture.frame(width: 64, height: 64).clipped().accessibilityHidden(true)
                    texts
                }
            case .icon:
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .accessibilityHidden(true)
                    texts
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(layout.lines, id: \.role) { line in
                text(for: line).lineLimit(line.lineLimit)
            }
        }
    }

    @ViewBuilder
    private func text(for line: SharePreviewLayout.Line) -> some View {
        switch line.role {
        case .title:
            Text(line.text ?? String(localized: "No title"))
                .font(.headline)
                .foregroundStyle(line.text == nil ? .secondary : .primary)
        case .description:
            Text(line.text ?? String(localized: "No description"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .site:
            Text(line.text ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The picture across the card, cropped to `aspectRatio`, or whole in its own shape.
    @ViewBuilder
    private func banner(aspectRatio: Double?) -> some View {
        if let aspectRatio {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay { croppedPicture }
                .clipped()
                .accessibilityHidden(true)
        } else if let picture {
            Image(nsImage: picture).resizable().scaledToFit().frame(maxHeight: 240).accessibilityHidden(true)
        } else {
            croppedPicture.aspectRatio(SharePreviewCard.largeCardRatio, contentMode: .fit).accessibilityHidden(true)
        }
    }

    /// The picture filling whatever frame it is given, or grey until it has loaded.
    @ViewBuilder
    private var croppedPicture: some View {
        if let picture {
            Image(nsImage: picture).resizable().scaledToFill()
        } else {
            Color.secondary.opacity(0.1)
        }
    }
}

/// Shared inspector chrome around any `InspectorEditorModel`. Generic over the concrete model so the
/// form bodies keep their `@Bindable` two-way bindings.
private struct InspectorChrome<M: InspectorEditorModel & Observable, Form: View>: View {
    @Bindable var model: M
    let onRetrySave: () -> Void
    @ViewBuilder var form: () -> Form
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.isDirty, let saveError = model.saveError {
                SaveFailureBanner(summary: saveError, detail: model.saveErrorDetail, onTryAgain: onRetrySave)
                Divider()
            }
            Group {
                if let loadError = model.loadError {
                    ContentUnavailableView {
                        Label("Can't open \(model.file.name)", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                        if let detail = model.loadErrorDetail { FailureDetailsView(detail: detail) }
                    } actions: {
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.file.url]) }
                    }
                } else if model.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    form()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: model.file.id) { await model.load() }
        .onChange(of: controlActiveState) { _, new in
            if new == .key { Task { await model.checkExternalChange() } }
        }
        // ⌘S is File ▸ Save (SaveCommands), which saves via SiteWindowModel.saveAllEdits() — no
        // per-view hidden shortcut button (it double-registered ⌘S alongside the editor's, #509).
        .alert("\(model.file.name) changed on disk", isPresented: conflictBinding) {
            Button("Keep My Changes", role: .cancel) { model.keepMyChanges() }
            Button("Reload from Disk") { Task { await model.reloadFromDisk() } }
        } message: {
            Text("Another tool edited this file while you had unsaved changes.")
        }
    }

    private var header: some View {
        HStack {
            Label(model.file.name, systemImage: "doc.text").font(.headline)
            // Whether the edits are saved shows in the toolbar's save status (#2289), not a
            // color-only dot here.
            Spacer()
            Button("Save") { Task { await model.save() } }.disabled(!model.isDirty)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var conflictBinding: Binding<Bool> {
        Binding(get: { model.conflictDiskContents != nil }, set: { _ in })
    }
}
