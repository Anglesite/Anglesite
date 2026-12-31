import SwiftUI
import WebKit
import AnglesiteCore

/// Which unified-inspector tab is showing. `String` raw value for `@SceneStorage` persistence.
enum SiteInspectorTab: String {
    case metadata, style
}

/// Which inspector occupies the window's trailing panel (Pages: Format vs Document). `String` raw
/// value for `@SceneStorage` persistence.
/// `setup` is the setup task list (#2312): Hosting, Address and Email with their statuses.
enum ActiveSiteInspector: String { case selection, website, setup }

/// The window's one inspector (#714 slice 3): a Pages-style Metadata | Style tab pair over the
/// current selection — the routed page, the open component, or the selected collection. Content
/// per (selection, tab) follows the spec §4 table; the tab choice persists per window.
struct SiteInspectorView: View {
    let selection: InspectorSelection
    /// The component harness canvas's live webview (nil outside component mode) — threaded to the
    /// Style pane for the ColorPicker scrub preview.
    var canvasWebView: WKWebView?
    /// Dev-server origin for the collection form's feed preview links; nil until the server is up.
    var previewBaseURL: URL?
    /// The page inspector's "Couldn't save" Try Again (#2289); see `PageInspectorView.onRetrySave`.
    var onRetrySave: () -> Void = {}
    /// The page's other languages (#2947); see `PageInspectorView.translations`.
    var translations: TranslationsModel?
    /// Hoisted to `SiteWindow` (#1699 slice 1): `@SceneStorage` does not resolve inside an
    /// `NSHostingController`, so the shell-hosted inspector must receive the persisted tab
    /// from the scene-owning window instead of reading scene storage itself.
    @Binding var tab: SiteInspectorTab
    /// The component panes edit raw CSS, HTML attributes and TypeScript props — developer
    /// tools behind Settings ▸ Advanced (#1964, D1). `@AppStorage` rather than `@SceneStorage`
    /// so it resolves inside the `NSHostingController` this view is shell-hosted by.
    @AppStorage(AppSettings.Key.developerToolsEnabled) private var developerToolsEnabled: Bool = false

    private var developerTools: DeveloperToolsVisibility {
        DeveloperToolsVisibility(settingEnabled: developerToolsEnabled)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector Tab", selection: $tab) {
                Text("Metadata").tag(SiteInspectorTab.metadata)
                Text("Style").tag(SiteInspectorTab.style)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            content
        }
    }

    @ViewBuilder private var content: some View {
        switch (selection, tab) {
        case (.page(let context), .metadata):
            PageInspectorView(
                context: context, previewBaseURL: previewBaseURL, onRetrySave: onRetrySave, translations: translations)
        case (.component(let model), .metadata):
            if developerTools.showsCodeEditors {
                ComponentMetadataInspectorPane(model: model)
            } else {
                developerToolsPlaceholder
            }
        case (.component(let model), .style):
            if developerTools.showsCodeEditors {
                ComponentStyleInspectorPane(model: model, webView: canvasWebView)
            } else {
                developerToolsPlaceholder
            }
        case (.wysiwygBlock(let model), .metadata):
            WYSIWYGInspectorView(model: model)
        case (.collection(let inspection), .metadata):
            CollectionInspectorForm(inspection: inspection, previewBaseURL: previewBaseURL)
        case (.page, .style), (.collection, .style), (.wysiwygBlock, .style):
            // Element-level styling needs an element selection, which only the component canvas
            // provides today; preview-page/WYSIWYG element-level styling is a future-phase design
            // (spec §4) — same reasoning that already applies to .page/.collection here.
            ContentUnavailableView(
                "Select something on the page", systemImage: "cursorarrow.rays")
        }
    }

    /// What an owner sees in the component panes with developer tools off: what this surface
    /// is, and the one place to turn it on. Phrased about the component, never about CSS or
    /// file layout — the technical detail lives in the Settings caption itself.
    private var developerToolsPlaceholder: some View {
        ContentUnavailableView {
            Label("Managed by Anglesite", systemImage: "wrench.and.screwdriver")
        } description: {
            Text("Editing this component's underlying code is a developer tool. Turn on Show Developer Tools in Settings ▸ Advanced to use it.")
        } actions: {
            SettingsLink { Text("Open Settings…") }
        }
    }
}

/// Read-mostly collection properties (spec §6): type, entries, feeds, template, sitemap status.
struct CollectionInspectorForm: View {
    let inspection: CollectionInspection
    var previewBaseURL: URL?

    var body: some View {
        Form {
            LabeledContent("Route", value: inspection.route)
            if let contentTypeName = inspection.contentTypeName {
                LabeledContent("Content Type", value: contentTypeName)
            }
            LabeledContent("Entries", value: "\(inspection.entryCount)")
            if let microformat = inspection.microformat {
                LabeledContent("Template", value: Self.templateDisplayName(microformat))
            }
            Section("Feeds") {
                if inspection.feeds.isEmpty {
                    Text("No feeds").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(inspection.feeds) { feed in
                        if let base = previewBaseURL,
                           let url = URL(string: feed.route, relativeTo: base) {
                            Link(destination: url) {
                                LabeledContent(Self.feedKindLabel(feed.kind), value: feed.route)
                            }
                        } else {
                            LabeledContent(Self.feedKindLabel(feed.kind), value: feed.route)
                        }
                    }
                }
            }
            Section {
                LabeledContent("Sitemap", value: "Not configured")
            }
        }
        .formStyle(.grouped)
    }

    private static func feedKindLabel(_ kind: SiteFileTree.DetectedFeed.Kind) -> String {
        switch kind {
        case .rss: "RSS"
        case .atom: "Atom"
        case .json: "JSON Feed"
        }
    }

    /// "h-entry" → "Hentry" — the template's static-dispatch layout naming (Hentry.astro etc.).
    private static func templateDisplayName(_ microformat: String) -> String {
        let parts = microformat.split(separator: "-")
        guard parts.first == "h", parts.count > 1 else { return microformat }
        return "H" + parts.dropFirst().joined()
    }
}
