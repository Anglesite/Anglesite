import Foundation

/// Whether a site window shows its live preview in light mode, in dark mode, or in the mode the
/// Mac uses (the toolbar's Preview Appearance item, and View ▸ Preview Appearance).
///
/// A view setting, like ``PreviewZoom``: it changes how the preview is drawn, never the site's
/// files or what is published. The app target maps each case to an `NSAppearance` for the
/// preview's web view, which is what the page's own `prefers-color-scheme` rules read.
public enum PreviewAppearance: String, CaseIterable, Identifiable, Sendable {
    /// Follow the Mac's own setting: what the preview shows until the owner picks a mode.
    case system
    /// Always light, whatever the Mac uses.
    case light
    /// Always dark, whatever the Mac uses.
    case dark

    /// `Identifiable` via the raw value.
    public var id: String { rawValue }

    /// SF Symbol for the toolbar item, so the toolbar shows the mode in use at a glance.
    public var systemImage: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}
