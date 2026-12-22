import Foundation

/// `site.standard.theme.basic`: the four colors a reader app needs to show a publication in the
/// site's own design. See https://standard.site/docs/lexicons/theme/.
///
/// The lexicon requires all four, so ``init(cssVariables:)`` gives no theme at all rather than a
/// partial one.
public struct StandardSiteBasicTheme: Encodable, Equatable, Sendable {
    /// `site.standard.theme.color#rgb`: channels from 0 to 255.
    public struct Color: Encodable, Equatable, Sendable {
        let type = "site.standard.theme.color#rgb"
        /// The red channel.
        public let r: Int
        /// The green channel.
        public let g: Int
        /// The blue channel.
        public let b: Int

        enum CodingKeys: String, CodingKey {
            case type = "$type"
            case r, g, b
        }

        /// Makes a color from channels between 0 and 255.
        public init(r: Int, g: Int, b: Int) {
            self.r = r
            self.g = g
            self.b = b
        }

        init(_ rgb: RGBColor) { self.init(r: rgb.r, g: rgb.g, b: rgb.b) }
    }

    let type = "site.standard.theme.basic"
    /// The surface behind the content.
    public let background: Color
    /// Body text.
    public let foreground: Color
    /// Links and button backgrounds.
    public let accent: Color
    /// Text on an ``accent`` background.
    public let accentForeground: Color

    enum CodingKeys: String, CodingKey {
        case type = "$type"
        case background, foreground, accent, accentForeground
    }

    /// Memberwise initializer.
    public init(background: Color, foreground: Color, accent: Color, accentForeground: Color) {
        self.background = background
        self.foreground = foreground
        self.accent = accent
        self.accentForeground = accentForeground
    }

    /// The theme for a site's CSS custom properties, or `nil` when one of the three it needs is
    /// missing or isn't a hex color (`oklch(…)`, `var(…)`).
    ///
    /// The lexicon's `accent` colors links and buttons, which the template draws in
    /// `--color-primary`. The template's own `--color-accent` is decoration, and never carries
    /// text, so it isn't sent. Text on the accent is the page background, as on the template's
    /// buttons, unless white or black is needed to read it.
    ///
    /// - Parameter cssVariables: Custom properties by name, without the leading `--`.
    public init?(cssVariables: [String: String]) {
        func hex(_ name: String) -> String? {
            QRBrandStyleResolver.normalizedHex(cssVariables[name])
        }
        guard let background = hex("color-background"), let foreground = hex("color-text"),
              let accent = hex("color-primary"),
              let backgroundRGB = WCAGContrast.hexToRGB(background),
              let foregroundRGB = WCAGContrast.hexToRGB(foreground),
              let accentRGB = WCAGContrast.hexToRGB(accent)
        else { return nil }
        let onAccent: RGBColor
        if WCAGContrast.meetsAA(fg: background, bg: accent) {
            onAccent = backgroundRGB
        } else if WCAGContrast.contrastRatio("#ffffff", accent) >= WCAGContrast.contrastRatio("#000000", accent) {
            onAccent = RGBColor(r: 255, g: 255, b: 255)
        } else {
            onAccent = RGBColor(r: 0, g: 0, b: 0)
        }
        self.init(
            background: Color(backgroundRGB), foreground: Color(foregroundRGB),
            accent: Color(accentRGB), accentForeground: Color(onAccent))
    }

    /// The theme for the site whose `Source/` is `siteDirectory`, from the light palette in
    /// `src/styles/global.css` (the first declaration of each property; see
    /// `ContrastGate.parseCSSCustomProperties(from:)`).
    ///
    /// - Parameter siteDirectory: The site's `Source/` directory.
    /// - Returns: `nil` when the stylesheet is missing or lacks a color the theme needs.
    public static func theme(siteDirectory: URL) -> StandardSiteBasicTheme? {
        let stylesheet = siteDirectory.appendingPathComponent("src/styles/global.css")
        guard let css = try? String(contentsOf: stylesheet, encoding: .utf8) else { return nil }
        return StandardSiteBasicTheme(cssVariables: ContrastGate.parseCSSCustomProperties(from: css))
    }
}
