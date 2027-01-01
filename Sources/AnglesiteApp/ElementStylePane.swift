import SwiftUI
import AnglesiteCore

/// Style tab for the element that is selected on a page: the style that only this element has.
struct ElementStylePane: View {
    @Bindable var model: ElementStyleModel
    /// Whether the tab may show selectors and file names (Show Developer Tools).
    let showsSelectors: Bool
    @State private var support = StyleSupport()

    var body: some View {
        content
            .task(id: model.pageVersion) { await model.load() }
            .task { support = await model.webView?.styleSupport() ?? support }
            .onDisappear { model.stop() }
    }

    @ViewBuilder private var content: some View {
        if model.canStyle == false {
            ContentUnavailableView {
                Label("No style of its own", systemImage: "paintbrush")
            } description: {
                Text("This block gets its style from the site. Select words, a heading or a picture to change how it looks.")
            }
        } else if let catalog = model.catalog, let sections = model.sections {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Changes only the selected element.").font(.caption).foregroundStyle(.secondary)
                    StyleConditionPicker(conditions: (used: [], other: StyleCondition.usual), selection: $model.condition)
                    StyleSectionsView(
                        sections: sections, catalog: catalog, support: support,
                        variables: model.cascade?.customProperties ?? [], actions: actions)
                        .id(model.condition)
                }
                .padding(10)
            }
            .environment(\.plainStyleSources, showsSelectors ? nil : PlainStyleSources(page: model.pagePath, marker: model.marker))
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var actions: StyleActions {
        StyleActions(
            set: { property, value in
                if let webView = model.webView, await !webView.acceptsStyle(property.name, value) { return false }
                return await model.set(property.name, to: value)
            },
            remove: { property in _ = await model.remove(property.name) },
            preview: { property, value in model.preview(property.name, value) })
    }
}

/// Says where a value comes from with no selector and no file name.
struct PlainStyleSources: Equatable {
    /// The page's file in the site.
    let page: String
    /// The class that only the selected element has.
    let marker: String?

    func source(of entry: StyleCascade.Entry) -> String {
        guard let rule = entry.rule else { return StyleNames.source(of: entry) }
        if let marker, rule.selector.contains(marker) {
            return String(localized: "another style of this element", comment: "Style tab: where a value comes from")
        }
        if rule.layerName == "theme" { return String(localized: "the theme", comment: "Style tab: where a value comes from") }
        guard let file = rule.file else { return String(localized: "the site", comment: "Style tab: where a value comes from") }
        if file.hasSuffix("/" + page) { return String(localized: "this page", comment: "Style tab: where a value comes from") }
        if file.hasSuffix("/" + DesignApplyService.globalCSSRelativePath) {
            return String(localized: "the site's design", comment: "Style tab: where a value comes from")
        }
        let name = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        return String(localized: "the \(name) part of the site", comment: "Style tab: where a value comes from: a component or a layout")
    }

    func explanation(of reason: StyleCascade.Reason) -> String {
        reason == .inheritance
            ? StyleNames.explanation(of: reason)
            : String(localized: "The first one is stronger.", comment: "Style tab: why a value has no effect")
    }
}

extension EnvironmentValues {
    /// Set where the Style tab must not show CSS selectors.
    @Entry var plainStyleSources: PlainStyleSources?
}
