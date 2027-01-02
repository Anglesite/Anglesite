import Foundation
import Testing
@testable import AnglesiteCore

/// A theme can have a style file, which becomes the site's `src/styles/look.css`. A new site gets it
/// from `ThemeApplier`, and a site that changes its theme from `DesignApplyService`.
@Suite("Theme style files")
struct ThemeLookTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)
    private static let importRule = #"@import "./look.css";"#
    private static let layeredImportRule = #"@import "./look.css" layer(theme);"#

    private static func text(_ path: String, in root: URL = template) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private static func theme(_ id: String) throws -> Theme {
        try #require(ThemeCatalog.load(templateURL: template).theme(id: id))
    }

    /// A site with these two style files. `look` is nil for one made before the template had it.
    private static func withSite(css: String, look: String?, _ body: (URL) throws -> Void) throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("theme-look-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        let styles = site.appendingPathComponent("src/styles")
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try css.write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        try look?.write(to: styles.appendingPathComponent("look.css"), atomically: true, encoding: .utf8)
        try body(site)
    }

    private static func withNewSite(_ body: (URL) throws -> Void) throws {
        try withSite(css: text("src/styles/global.css"), look: text("src/styles/look.css"), body)
    }

    /// Takes `theme` as Website ▸ Apply a Theme… does.
    @discardableResult
    private static func change(_ site: URL, to theme: Theme) throws -> AppliedDesign {
        let input = DesignApplyInput(
            cssVars: DesignApplyService.wholeDesignVars(theme.cssVars, sourceDirectory: site, theme: theme),
            rationaleMarkdown: nil, brandSummary: "x", sourceLabel: "x", recordsBrandEntry: false, theme: theme)
        let applied = try DesignApplyService.apply(input, to: site).get()
        let fonts = Set(theme.fonts.flatMap { [$0.file, $0.license] } + theme.images)
        #expect(Set(applied.writtenFiles).subtracting(fonts).isSubset(of: DesignApplyService.relativePaths(writtenBy: input)))
        return applied
    }

    @Test("a new site and a site that changes its theme get the same design")
    func bothWaysAgree() throws {
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes where theme.look != nil {
            try Self.withNewSite { made in
                try ThemeApplier.apply(theme, siteDirectory: made)
                try Self.withNewSite { changed in
                    try Self.change(changed, to: theme)
                    #expect(try Self.text("src/styles/look.css", in: made) == Self.text(try #require(theme.look)))
                    #expect(try Self.text("src/styles/look.css", in: changed) == Self.text("src/styles/look.css", in: made))
                    #expect(try Self.text("src/styles/global.css", in: changed) == Self.text("src/styles/global.css", in: made))
                    for path in theme.fonts.flatMap({ [$0.file, $0.license] }) + theme.images {
                        #expect(FileManager.default.fileExists(atPath: made.appendingPathComponent(path).path), "\(path)")
                    }
                }
            }
        }
    }

    @Test("a theme names each picture that its style file uses, and no other")
    func pictures() throws {
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes {
            let look = try theme.look.map { try Self.text($0) } ?? ""
            let used = look.matches(of: #/url\("(/[^"]+)"\)/#).map { "public\($0.1)" }
            #expect(Set(used) == Set(theme.images), "\(theme.id)")
            for path in theme.images {
                #expect(path.hasPrefix("public/images/theme/"), "scaffold.sh leaves only that folder out: \(path)")
            }
        }
    }

    @Test("nothing of a style stays when the site takes a plain theme")
    func leavesTheStyle() throws {
        let plainTheme = try Self.theme("community")
        for look in try ThemeCatalog.load(templateURL: Self.template).themes where look.look != nil {
            try Self.withNewSite { site in
                try ThemeApplier.apply(look, siteDirectory: site)
                let applied = try Self.change(site, to: plainTheme)
                #expect(applied.writtenFiles.contains("src/styles/look.css"))
                #expect(try Self.text("src/styles/look.css", in: site) == Self.text("src/styles/look.css"))
                let css = try Self.text("src/styles/global.css", in: site)
                try Self.withNewSite { plain in
                    try Self.change(plain, to: plainTheme)
                    let fresh = try Self.text("src/styles/global.css", in: plain)
                    #expect(DesignApplyService.rootVars(in: css) == DesignApplyService.rootVars(in: fresh), "\(look.id)")
                    #expect(DesignApplyService.darkRootVars(in: css) == DesignApplyService.darkRootVars(in: fresh), "\(look.id)")
                }
            }
        }
    }

    @Test("the owner's own sizes stay when neither theme has a style")
    func keepsOwnSizes() throws {
        try Self.withNewSite { site in
            let css = try Self.text("src/styles/global.css").replacingOccurrences(of: "--radius-md: 0.5rem;", with: "--radius-md: 2rem;")
            try css.write(to: site.appendingPathComponent("src/styles/global.css"), atomically: true, encoding: .utf8)
            let applied = try Self.change(site, to: Self.theme("community"))
            #expect(!applied.writtenFiles.contains("src/styles/look.css"))
            #expect(DesignApplyService.rootVars(in: try Self.text("src/styles/global.css", in: site))["radius-md"] == "2rem")
        }
    }

    @Test("a site with layers gets the import in the theme's layer, after the line that orders the layers")
    func importInLayer() throws {
        let order = ThemeFiles.layerOrder
        #expect(try Self.text("scripts/css-layers.ts").contains("\"\(order)\""))
        let css = try Self.text("src/styles/global.css")
        #expect(css.contains(order) && css.contains(Self.layeredImportRule))
        let formal = try Self.theme("formal")
        #expect(ThemeFiles.stylesheet(css, taking: formal).contains(Self.importRule) == false)
        let result = ThemeFiles.stylesheet(css.replacingOccurrences(of: Self.layeredImportRule, with: ""), taking: formal)
        #expect(result.contains(order + "\n" + Self.layeredImportRule))
    }

    @Test("a site from before style files gets the import with its first one")
    func olderSite() throws {
        let formal = try Self.theme("formal")
        let old = try Self.text("src/styles/global.css")
            .replacingOccurrences(of: Self.layeredImportRule, with: "").replacingOccurrences(of: ThemeFiles.layerOrder, with: "")
        for css in [old, "@charset \"utf-8\";\n" + old] {
            try Self.withSite(css: css, look: nil) { site in
                try Self.change(site, to: Self.theme("community"))
                #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("src/styles/look.css").path))
                for _ in 1...2 {
                    try Self.change(site, to: formal)
                    let result = try Self.text("src/styles/global.css", in: site)
                    #expect(result.components(separatedBy: Self.importRule).count == 2)
                    let ahead = result[..<(try #require(result.range(of: Self.importRule)).lowerBound)]
                    #expect(!ahead.contains("{"), "an import after a rule does nothing")
                    #expect(css.hasPrefix("@charset") == result.hasPrefix("@charset"))
                }
                #expect(try Self.text("src/styles/look.css", in: site) == Self.text("looks/formal.css"))
            }
        }
    }

    @Test("a site with a theme pack's pages takes the colors and fonts only",
          arguments: ["astropaper", "astroplate", "astrowind", "cactus", "starfolio"])
    func packSite(pack: String) throws {
        let formal = try Self.theme("formal")
        try Self.withSite(css: Self.text("packs/\(pack)/src/styles/global.css"), look: Self.text("src/styles/look.css")) { site in
            let applied = try Self.change(site, to: formal)
            #expect(!applied.writtenFiles.contains("src/styles/look.css"))
            let css = try Self.text("src/styles/global.css", in: site)
            #expect(!css.contains(Self.importRule))
            #expect(css.contains(#"font-family: "Spectral""#))
            #expect(DesignApplyService.rootVars(in: css)["color-primary"] == formal.cssVars["color-primary"])
        }
    }

    @Test("a theme whose names have the CSS `--` gives a page that isn't the template's the same values")
    func namesWithDashes() throws {
        try Self.withSite(css: ":root {\n  --color-primary: #000000;\n  --color-surface: #ffffff;\n}\n", look: nil) { site in
            let theme = Theme(
                id: "x", name: "x", blurb: "x", swatch: [],
                cssVars: ["--color-primary": "#aa3300", "--color-surface": "#eeeeee"])
            let vars = DesignApplyService.wholeDesignVars(theme.cssVars, sourceDirectory: site, theme: theme)
            #expect(vars == ["--color-primary": "#aa3300"])
        }
    }

    @Test("a pack site keeps the pack's page, and the next theme takes back all of the one before",
          arguments: ["astropaper", "astroplate", "astrowind", "cactus", "starfolio"])
    func packSiteGoesBack(pack: String) throws {
        let given = DesignApplyService.valuesForAnyPage
        func differences(_ css: String, _ original: String, except names: Set<String>) -> [String] {
            [DesignApplyService.rootVars, DesignApplyService.darkRootVars].flatMap { read in
                let (now, before) = (read(css), read(original))
                return Set(now.keys).union(before.keys).subtracting(names).filter { now[$0] != before[$0] }
                    .map { "\($0): \(now[$0] ?? "none"), not \(before[$0] ?? "none")" }
            }
        }
        let original = try Self.text("packs/\(pack)/src/styles/global.css")
        let own = try Self.theme(pack)
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes where theme.pack == nil {
            try Self.withSite(css: original, look: Self.text("src/styles/look.css")) { site in
                try Self.change(site, to: theme)
                let changed = try Self.text("src/styles/global.css", in: site)
                #expect(differences(changed, original, except: given) == [], "\(theme.id)")
                let dark = DesignApplyService.darkRootVars(in: changed)
                #expect(dark["color-primary"] == nil, "\(theme.id): the pack's buttons have white words in both modes")
                #expect(WCAGContrast.meetsAA(fg: try #require(dark["color-accent"]), bg: try #require(dark["color-surface"])), "\(theme.id)")
                try Self.change(site, to: own)
                let back = try Self.text("src/styles/global.css", in: site)
                #expect(differences(back, original, except: ["color-link-dark"]) == [], "\(theme.id)")
            }
        }
    }

    @Test("a DESIGN.md can hold every value that a theme sets")
    func designDocument() throws {
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes {
            let markdown = DesignContextDocument.render(
                axes: nil, cssVars: theme.cssVars, brandVoicePreamble: "", freedesignmdSystem: nil, appliedThemeOrPackID: theme.id)
            let mapping = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(markdown))
            #expect(mapping.rejected.isEmpty, "\(theme.id)")
            #expect(mapping.cssVars["font-size-h1"] == theme.cssVars["font-size-h1"], "\(theme.id)")
            for (name, value) in theme.cssVars where value.contains("clamp(") {
                #expect(DesignDocumentTokenMapping.isFluidSize(value), "\(theme.id): \(name)")
            }
        }
    }

    @Test("text and links are easy to read in both modes, on the page and on a card")
    func contrast() throws {
        let css = try Self.text("src/styles/global.css")
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes where theme.look != nil {
            let result = ThemeApplier.apply(theme, toCSS: css)
            for (vars, link) in [(DesignApplyService.rootVars(in: result), "color-primary"),
                                 (DesignApplyService.darkRootVars(in: result), "color-link-dark")] {
                for name in ["color-text", "color-text-muted", "color-accent", link] {
                    for ground in ["color-background", "color-surface"] {
                        let ratio = WCAGContrast.contrastRatio(try #require(vars[name]), try #require(vars[ground]))
                        #expect(ratio >= 4.5, "\(theme.id): \(name) on \(ground)")
                    }
                }
            }
        }
    }

    @Test("the values that a style gives back are the template's")
    func templateValues() throws {
        let light = DesignApplyService.rootVars(in: try Self.text("src/styles/global.css"))
        for (name, value) in DesignApplyService.templateLightValues {
            #expect(light[name] == value, "\(name)")
        }
        let givenBack = Set(DesignApplyService.templateLightValues.keys)
        let own: Set = ["color-primary", "color-accent", "color-link-dark", "font-heading", "font-body"]
        for theme in try ThemeCatalog.load(templateURL: Self.template).themes where theme.look != nil {
            let light = theme.cssVars.keys.filter { !$0.hasPrefix("dark-") }
            #expect(Set(light).subtracting(own).isSubset(of: givenBack), "\(theme.id) sets a value that no other theme takes away")
        }
    }

    /// In Glassmorphism, text is on a pane that lets some of what is behind it through. The worst
    /// case is black behind the light pane and white behind the dark one.
    @Test("text on a glass pane is easy to read over any color")
    func glassPane() throws {
        let look = try Self.text("looks/glass.css")
        let pane = try #require(look.firstMatch(of: #/--look-pane: color-mix\(in srgb, var\(--color-surface\) (\d+)%, transparent\)/#))
        let opacity = try #require(Double(pane.1)) / 100
        let css = ThemeApplier.apply(try Self.theme("glass"), toCSS: try Self.text("src/styles/global.css"))
        let modes = [(DesignApplyService.rootVars(in: css), "color-primary", 0.0),
                     (DesignApplyService.darkRootVars(in: css), "color-link-dark", 255.0)]
        for (vars, link, behind) in modes {
            let surface = try #require(vars["color-surface"])
            let value = try #require(Int(surface.dropFirst(), radix: 16))
            let ground = "#" + [16, 8, 0].map { shift in
                String(format: "%02x", Int((Double(value >> shift & 0xff) * opacity + behind * (1 - opacity)).rounded()))
            }.joined()
            for name in ["color-text", "color-text-muted", "color-accent", link] {
                #expect(WCAGContrast.contrastRatio(try #require(vars[name]), ground) >= 4.5, "\(name) on \(ground)")
            }
        }
    }
}
