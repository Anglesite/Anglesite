import AnglesiteCore

/// The words of Design Settings in the shells that have no String Catalog yet. They are the Mac app's
/// English words (`DesignSettingsView`), and a test compares them.
public enum DesignWords {
    /// The name of a color, the same for light and dark mode.
    public static func name(ofColor token: String) -> String {
        switch token {
        case "color-primary": "Main color"
        case "color-link-dark": "Links"
        case "color-accent": "Accent color"
        case "color-background": "Page background"
        case "color-surface": "Card background"
        case "color-text": "Text"
        case "color-text-muted": "Secondary text"
        default: token
        }
    }

    /// The text that is hard to read.
    public static func place(of warning: DesignSettingsModel.ColorWarning) -> String {
        let place = switch (warning.subject, warning.ground) {
        case (.text, .page): "Text on the page"
        case (.text, .cards): "Text on cards"
        case (.text, .pageAndCards): "Text on the page and on cards"
        case (.secondaryText, .page): "Secondary text on the page"
        case (.secondaryText, .cards): "Secondary text on cards"
        case (.secondaryText, .pageAndCards): "Secondary text on the page and on cards"
        case (.links, .page): "Links on the page"
        case (.links, .cards): "Links on cards"
        case (.links, .pageAndCards): "Links on the page and on cards"
        case (.buttonLabels, _): "Words on buttons"
        }
        return "\(warning.isDark ? "Dark" : "Light"): \(place)"
    }

    static let asInFile = "As in your design file"

    /// The text sizes that the form offers.
    public static func choices(offersCustom: Bool) -> [(value: DesignSettingsModel.TextSize, title: String)] {
        [(.small, "Small"), (.standard, "Standard"), (.large, "Large"), (.extraLarge, "Extra large")] + (offersCustom ? [(.custom, asInFile)] : [])
    }

    /// The corners that the form offers.
    public static func choices(offersCustom: Bool) -> [(value: DesignSettingsModel.Corners, title: String)] {
        [(.square, "Square"), (.slight, "Slightly rounded"), (.rounded, "Rounded"), (.pill, "Pill buttons")] + (offersCustom ? [(.custom, asInFile)] : [])
    }

    /// The shadows that the form offers.
    public static func choices(offersCustom: Bool) -> [(value: DesignSettingsModel.Shadows, title: String)] {
        [(.flat, "None"), (.soft, "Soft"), (.strong, "Strong")] + (offersCustom ? [(.custom, asInFile)] : [])
    }

    /// The page widths that the form offers.
    public static func choices(offersCustom: Bool) -> [(value: DesignSettingsModel.PageWidth, title: String)] {
        [(.narrow, "Narrow"), (.standard, "Standard"), (.wide, "Wide"), (.full, "Full window")] + (offersCustom ? [(.custom, asInFile)] : [])
    }
}
