import Foundation

/// The colors that an owner's words or logo give to a theme.
public struct ThemeColors: Sendable, Equatable {
    /// For links and filled buttons, as `#rrggbb`. `nil` keeps the theme's own.
    public var main: String?
    /// For accents. `nil` follows ``main``.
    public var accent: String?
    /// The page in light mode. `nil` keeps the theme's own.
    public var paper: String?
    /// The page in dark mode. `nil` keeps the theme's own.
    public var night: String?

    /// Creates a set of colors.
    public init(main: String? = nil, accent: String? = nil, paper: String? = nil, night: String? = nil) {
        self.main = main
        self.accent = accent
        self.paper = paper
        self.night = night
    }

    /// Whether the theme keeps all of its own colors.
    public var isEmpty: Bool { main == nil && accent == nil && paper == nil && night == nil }
}

extension Theme {
    /// This theme with other colors, in light mode and in dark mode.
    ///
    /// Only values that the theme's data already has change. Each color goes darker or lighter until
    /// text, links and accents have the contrast that the app requires on every ground that a style
    /// file makes, so the result can differ from the color that was asked for. Words on a filled
    /// button need no change: `--color-on-primary` in `global.css` follows the button.
    ///
    /// - Parameter colors: What to change. A value that isn't a hex color counts as `nil`.
    /// - Returns: The theme, or the same one when `colors` has nothing to change.
    public func recolored(_ colors: ThemeColors) -> Theme {
        func valid(_ hex: String?) -> RGBColor? { hex.flatMap { WCAGContrast.hexToRGB($0) } }
        let main = valid(colors.main), accent = valid(colors.accent) ?? main
        let paper = valid(colors.paper), night = valid(colors.night)
        guard main != nil || accent != nil || paper != nil || night != nil else { return self }

        var vars = cssVars
        for dark in [false, true] {
            let prefix = dark ? DesignDocumentTokenMapping.darkKeyPrefix : ""
            let template = dark ? DesignApplyService.templateDarkPalette : DesignApplyService.templateLightValues
            func own(_ name: String) -> RGBColor? { valid(vars[prefix + name] ?? template[name]) }
            let linkKey = dark ? "color-link-dark" : "color-primary"
            guard let ownBackground = own("color-background"), let ownSurface = own("color-surface"),
                  let text = own("color-text"), let muted = own("color-text-muted"),
                  let link = main ?? valid(vars[linkKey] ?? template[linkKey]), let highlight = accent ?? own("color-accent")
            else { continue }

            let page = (dark ? night : paper).map { $0.asPage(dark: dark) }
            let background = page ?? ownBackground
            let surface = page.map { $0.mixed(with: dark ? .white : link, by: dark ? 0.09 : 0.05) } ?? ownSurface
            // A style file tints the page behind a hero or a pane. This is as far as one goes.
            let grounds = [background, surface, background.mixed(with: dark ? .white : .black, by: dark ? 0.17 : 0.12)]

            vars[prefix + "color-background"] = background.hex
            vars[prefix + "color-surface"] = surface.hex
            vars[prefix + "color-text"] = text.readable(on: grounds, ratio: 7, dark: dark).hex
            vars[prefix + "color-text-muted"] = muted.readable(on: grounds, dark: dark).hex
            vars[prefix + "color-accent"] = highlight.readable(on: grounds, dark: dark).hex
            let readableLink = link.readable(on: grounds, dark: dark).hex
            vars[linkKey] = readableLink
            if dark { vars["dark-color-primary"] = readableLink }
        }
        return Theme(
            id: id, name: name, blurb: blurb,
            swatch: ["color-primary", "color-accent"].compactMap { vars[$0] }, cssVars: vars,
            category: category, pack: pack, thumbnail: thumbnail, credit: credit,
            fonts: fonts, look: look, images: images, templateURL: templateURL,
            thumbnailDark: thumbnailDark, group: group, bestFor: bestFor, isUnlisted: isUnlisted)
    }
}

extension RGBColor {
    static let white = RGBColor(r: 255, g: 255, b: 255)
    static let black = RGBColor(r: 0, g: 0, b: 0)

    /// `#rrggbb`.
    var hex: String { "#" + [r, g, b].map { String(format: "%02x", min(255, max(0, $0))) }.joined() }

    /// This color with `amount` (0 to 1) of `other` in it.
    func mixed(with other: RGBColor, by amount: Double) -> RGBColor {
        func channel(_ from: Int, _ to: Int) -> Int { Int((Double(from) + Double(to - from) * amount).rounded()) }
        return RGBColor(r: channel(r, other.r), g: channel(g, other.g), b: channel(b, other.b))
    }

    /// The closest color that has `ratio` on each of `grounds`, on the way to white in dark mode and
    /// to black in light mode.
    func readable(on grounds: [RGBColor], ratio: Double = 4.6, dark: Bool) -> RGBColor {
        for step in 0..<50 {
            let color = mixed(with: dark ? .white : .black, by: Double(step) / 50)
            if grounds.allSatisfy({ WCAGContrast.contrastRatio(color.hex, $0.hex) >= ratio }) { return color }
        }
        return dark ? .white : .black
    }

    /// This color as the ground of a whole page: light enough for dark text, or dark enough for
    /// light text.
    func asPage(dark: Bool) -> RGBColor {
        for step in 0..<50 {
            let color = mixed(with: dark ? .black : .white, by: Double(step) / 50)
            let luminance = WCAGContrast.relativeLuminance(color)
            if dark ? luminance <= 0.03 : luminance >= 0.78 { return color }
        }
        return dark ? .black : .white
    }
}
