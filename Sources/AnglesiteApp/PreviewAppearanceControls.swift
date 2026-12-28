import AppKit
import SwiftUI
import AnglesiteCore

extension PreviewAppearance {
    /// What to set on a web view's `appearance`. WebKit answers the page's `prefers-color-scheme`
    /// from the view's effective appearance, so the site's own light and dark rules apply at once,
    /// with no reload and nothing added to the page. `nil` hands the choice back to the window.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var displayTitle: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }
}

extension EnvironmentValues {
    /// The site window's preview mode, for web views that `PreviewModel` doesn't hold: the
    /// component editor's canvas.
    @Entry var previewAppearance: PreviewAppearance = .system
}

/// The System / Light / Dark choice, shared by the toolbar item and View ▸ Preview Appearance.
struct PreviewAppearancePicker: View {
    @Binding var selection: PreviewAppearance

    var body: some View {
        Picker("Preview Appearance", selection: $selection) {
            ForEach(PreviewAppearance.allCases) { appearance in
                Text(appearance.displayTitle).tag(appearance)
            }
        }
    }
}

/// The site window's Preview Appearance toolbar item.
struct PreviewAppearanceMenu: View {
    @Bindable var preview: PreviewModel

    var body: some View {
        Menu {
            PreviewAppearancePicker(selection: $preview.appearance)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Label("Preview Appearance", systemImage: preview.appearance.systemImage)
        }
        .help("Show the preview in light or dark mode. Your site doesn’t change.")
        .accessibilityValue(Text(preview.appearance.displayTitle))
    }
}
