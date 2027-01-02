import Foundation
import Testing
@testable import AnglesiteCore

@Suite("A theme with an owner's colors")
struct ThemeRecoloringTests {
    /// The same numbers in each run.
    private struct Numbers: RandomNumberGenerator {
        var state: UInt64 = 42
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private static func themes() throws -> [Theme] {
        try ThemeCatalog.load(templateURL: SiteKindDescriptions.templateDirectory).themes.filter { $0.look != nil }
    }

    private static func lowestContrast(_ theme: Theme, dark: Bool) -> Double {
        let vars = theme.cssVars, prefix = dark ? "dark-" : ""
        let words = ["\(prefix)color-text", "\(prefix)color-text-muted", "\(prefix)color-accent",
                     dark ? "color-link-dark" : "color-primary"]
        return words.flatMap { word in
            ["\(prefix)color-background", "\(prefix)color-surface"].map {
                WCAGContrast.contrastRatio(vars[word] ?? "", vars[$0] ?? "")
            }
        }.min() ?? 0
    }

    @Test("any colors stay readable in each theme, in light and dark mode")
    func contrast() throws {
        var numbers = Numbers()
        func color() -> String { String(format: "#%06x", Int.random(in: 0...0xFFFFFF, using: &numbers)) }
        let themes = try Self.themes()
        #expect(themes.count >= 8)
        for theme in themes {
            for round in 0..<60 {
                let colors = ThemeColors(
                    main: round % 7 == 0 ? nil : color(), accent: round % 2 == 0 ? color() : nil,
                    paper: round % 3 == 0 ? color() : nil, night: round % 5 == 0 ? color() : nil)
                let result = theme.recolored(colors)
                for dark in [false, true] where !colors.isEmpty {
                    let ratio = Self.lowestContrast(result, dark: dark)
                    #expect(ratio >= 4.5, "\(theme.id), \(colors), dark: \(dark): \(ratio)")
                }
            }
        }
    }

    @Test("a color that is readable already stays as it is")
    func keepsReadable() throws {
        for theme in try Self.themes() {
            let result = theme.recolored(ThemeColors(main: "#7a1626"))
            #expect(result.cssVars["color-primary"] == "#7a1626", "\(theme.id)")
            #expect(result.cssVars["color-accent"] == "#7a1626", "\(theme.id)")
            #expect(result.cssVars["color-link-dark"] != "#7a1626", "\(theme.id)")
            #expect(result.swatch == ["#7a1626", "#7a1626"])
        }
    }

    @Test("only colors change")
    func onlyColors() throws {
        for theme in try Self.themes() {
            let result = theme.recolored(ThemeColors(main: "#7a1626", paper: "#f6ecdc", night: "#1d0d0b"))
            let others = { (vars: [String: String]) in vars.filter { !$0.key.contains("color-") } }
            #expect(others(result.cssVars) == others(theme.cssVars))
            // Back to the theme's own values, nothing else differs, also not in a field that is new.
            let back = Theme(
                id: result.id, name: result.name, blurb: result.blurb, swatch: theme.swatch, cssVars: theme.cssVars,
                category: result.category, pack: result.pack, thumbnail: result.thumbnail, credit: result.credit,
                fonts: result.fonts, look: result.look, images: result.images, templateURL: result.templateURL,
                thumbnailDark: result.thumbnailDark, group: result.group, bestFor: result.bestFor,
                isUnlisted: result.isUnlisted)
            #expect(back == theme)
            #expect(result.cssVars["color-background"] == "#f6ecdc")
            #expect(result.cssVars["dark-color-background"] == "#1d0d0b")
        }
    }

    @Test("no colors, or no real ones, change nothing")
    func nothingToChange() throws {
        let theme = try #require(try Self.themes().first)
        #expect(theme.recolored(ThemeColors()) == theme)
        #expect(theme.recolored(ThemeColors(main: "red; } body { display: none")) == theme)
    }

    @Test("a page color that is too strong for a page gets lighter, or darker for dark mode")
    func pageColors() throws {
        let theme = try #require(try Self.themes().first)
        let vars = theme.recolored(ThemeColors(paper: "#ff0000", night: "#ff0000")).cssVars
        let light = try #require(WCAGContrast.hexToRGB(vars["color-background"] ?? ""))
        let dark = try #require(WCAGContrast.hexToRGB(vars["dark-color-background"] ?? ""))
        #expect(WCAGContrast.relativeLuminance(light) > 0.75)
        #expect(WCAGContrast.relativeLuminance(dark) < 0.04)
        #expect(light.r > light.g && dark.r > dark.g)
    }
}
