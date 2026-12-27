import Foundation

/// The theme colors a block can take. A block stores the name, not a hex value, so it follows the
/// site's theme and its dark version. In `blocks.manifest.json` such a prop is a `select` with these
/// names as its options: the sidecar refuses the whole manifest for an editor kind it doesn't know.
public enum ThemeColorToken: String, CaseIterable, Codable, Sendable {
    case primary, accent, background, surface, text

    /// The token's name in `global.css`, without the leading `--`.
    public var cssName: String { "color-\(rawValue)" }

    /// Whether `letters` on `wall` reach 3:1, the WCAG 2.2 minimum for large text, in both the light
    /// and the dark palette.
    ///
    /// A color that isn't a hex value (`oklch()`, a `var()`) can't be checked here. It counts as
    /// readable, because a false warning would send the owner after a problem they don't have.
    ///
    /// - Parameters:
    ///   - letters: The color of large text, such as the letters of a sign.
    ///   - wall: The color behind it.
    ///   - css: The site's `global.css`.
    /// - Returns: `false` only when a palette is known to be below 3:1.
    public static func isLargeTextReadable(_ letters: ThemeColorToken, on wall: ThemeColorToken, css: String) -> Bool {
        let light = DesignApplyService.rootVars(in: css)
        let dark = light.merging(DesignApplyService.darkRootVars(in: css)) { _, dark in dark }
        return [light, dark].allSatisfy { palette in
            guard let foreground = palette[letters.cssName], let background = palette[wall.cssName] else { return true }
            let ratio = WCAGContrast.contrastRatio(foreground, background)
            return ratio.isNaN || ratio >= 3
        }
    }
}
