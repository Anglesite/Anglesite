import Foundation
import Testing
@testable import AnglesiteCore

struct ThemeCatalogTests {

    // A trimmed fixture mirroring the real themes.json shape (two themes, varied fonts).
    private let fixture = Data("""
    [
      {
        "id": "classic",
        "displayName": "Classic",
        "description": "Traditional, trustworthy, professional",
        "bestFor": ["legal", "finance"],
        "vars": {
          "color-primary": "#1e3a5f",
          "color-accent": "#c8a951",
          "font-heading": "Georgia, 'Times New Roman', serif",
          "font-body": "system-ui, -apple-system, sans-serif"
        }
      },
      {
        "id": "studio",
        "displayName": "Studio",
        "description": "Dark mode for creative coders",
        "bestFor": ["generative-art"],
        "vars": {
          "color-primary": "#007a4d",
          "color-accent": "#00ff88",
          "color-link-dark": "#00ff88",
          "font-heading": "monospace",
          "font-body": "monospace"
        }
      }
    ]
    """.utf8)

    @Test func parsesThemesInOrder() throws {
        let themes = try ThemeCatalog.parse(themesJSON: fixture)
        #expect(themes.map(\.id) == ["classic", "studio"])
        #expect(themes[0].name == "Classic")
        #expect(themes[0].blurb == "Traditional, trustworthy, professional")
        #expect(themes[0].cssVars["color-primary"] == "#1e3a5f")
        // Font value with embedded commas + single quotes survives intact.
        #expect(themes[0].cssVars["font-heading"] == "Georgia, 'Times New Roman', serif")
        #expect(themes[0].swatch == ["#1e3a5f", "#c8a951"])
    }

    @Test func malformedJSONThrows() {
        #expect(throws: (any Error).self) {
            try ThemeCatalog.parse(themesJSON: Data("not json".utf8))
        }
    }

    @Test func defaultThemeIDResolvesForEverySiteType() throws {
        let catalog = ThemeCatalog(themes: try ThemeCatalog.parse(themesJSON: fixture))
        for type in SiteType.allCases {
            let id = catalog.defaultThemeID(for: type)
            #expect(catalog.theme(id: id) != nil, "no theme for \(type)")
        }
    }

    @Test func defaultThemeIDUsesPreferredMappingWhenPresent() {
        let ids = [
            "classic", "neon", "elegant", "warm", "bold", "community",
            "astrowind", "starfolio", "cactus", "astropaper", "astroplate",
        ]
        let catalog = ThemeCatalog(themes: ids.map {
            Theme(id: $0, name: $0, blurb: "", swatch: [], cssVars: [:])
        })
        #expect(catalog.defaultThemeID(for: .business) == "astrowind")
        #expect(catalog.defaultThemeID(for: .personal) == "cactus")
        #expect(catalog.defaultThemeID(for: .blog) == "astropaper")
        #expect(catalog.defaultThemeID(for: .portfolio) == "starfolio")
        #expect(catalog.defaultThemeID(for: .organization) == "astroplate")
        #expect(catalog.defaultThemeID(for: .community) == "community")
        #expect(catalog.defaultThemeID(for: .blank) == "neon")
    }

    @Test func testParseDecodesPackFields() throws {
        let json = """
        [{"id": "paper", "displayName": "Paper", "description": "A ported blog theme",
          "bestFor": ["blog"], "category": "blog", "pack": "paper",
          "thumbnail": "packs/paper/thumbnail.png",
          "credit": {"name": "AstroPaper", "url": "https://example.com/astropaper", "license": "MIT"},
          "vars": {"color-primary": "#111111", "color-accent": "#ff5500"}},
         {"id": "classic", "displayName": "Classic", "description": "Built-in",
          "bestFor": ["legal"], "vars": {"color-primary": "#1e3a5f"}}]
        """
        let themes = try ThemeCatalog.parse(themesJSON: Data(json.utf8))
        #expect(themes[0].category == "blog")
        #expect(themes[0].pack == "paper")
        #expect(themes[0].thumbnail == "packs/paper/thumbnail.png")
        #expect(themes[0].credit == Theme.Credit(name: "AstroPaper", url: "https://example.com/astropaper", license: "MIT"))
        // Entries without the new fields (all 8 built-ins) decode with nils.
        #expect(themes[1].category == nil)
        #expect(themes[1].pack == nil)
        #expect(themes[1].thumbnail == nil)
        #expect(themes[1].credit == nil)
    }

    @Test("the chooser offers the styles and the packs, and keeps the older themes for their sites")
    func offeredThemes() throws {
        let catalog = ThemeCatalog(themes: try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL())))
        #expect(catalog.offeredForExistingSite.map(\.id) == [
            "neon", "memphis", "glass", "formal", "structured", "friendly", "playful", "blank-css",
            "craftsman", "raygun", "atompunk", "spaceage", "hippie", "brutalism",
            "cassette", "silicon", "coffeehouse", "oldweb", "foodcourt",
            "y2k", "mcbling", "aero", "matanero", "webcore",
            "solarpunk", "academia", "goth", "dreamcore", "weirdcore", "liminal", "cutecore", "femboy",
        ])
        #expect(catalog.offered.filter { $0.pack != nil }.count == 5)
        for id in ["classic", "elegant", "warm", "bold", "community", "studio", "coastal", "minimal"] {
            #expect(catalog.theme(id: id)?.isRetired == true, "\(id)")
        }
    }

    @Test("the chooser files themes under headings, and its search reads name, description and purpose")
    func sections() {
        let themes = [
            Theme(id: "a", name: "Alpha", blurb: "Round letters", swatch: [], cssVars: [:], group: .warm, bestFor: ["bakery"]),
            Theme(id: "b", name: "Beta / Café", blurb: "Thin rules", swatch: [], cssVars: [:], group: .digital),
            Theme(id: "c", name: "Gamma", blurb: "", swatch: [], cssVars: [:]),
        ]
        func ids(_ query: String) -> [[String]] { ThemeCatalog.sections(of: themes, matching: query).map { $0.themes.map(\.id) } }
        #expect(ThemeCatalog.sections(of: themes).map(\.group) == [.digital, .warm, nil])
        #expect(ids("") == [["b"], ["a"], ["c"]])
        #expect(ids("BAKERY round") == [["a"]])
        #expect(ids("cafe") == [["b"]])
        #expect(ids("bakery thin") == [])
    }

    @Test("after a search, the selected theme is always one of the results")
    func selectionAfterSearch() {
        let themes = [
            Theme(id: "a", name: "Alpha", blurb: "Round", swatch: [], cssVars: [:], group: .warm),
            Theme(id: "b", name: "Beta", blurb: "Thin", swatch: [], cssVars: [:], group: .digital),
            Theme(id: "c", name: "Gamma", blurb: "Round", swatch: [], cssVars: [:]),
        ]
        func selected(_ current: String?, _ query: String) -> String? {
            ThemeCatalog.selection(current, in: themes, matching: query)?.id
        }
        #expect(selected("c", "round") == "c")
        #expect(selected("b", "round") == "a")
        #expect(selected("b", "nothing like this") == nil)
        #expect(selected(nil, "") == "b")
    }

    @Test("a theme is found by its id, its name or one part of its name")
    func themeNamed() throws {
        let catalog = ThemeCatalog(themes: try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL())))
        for (name, id) in ["neon": "neon", "Cyberpunk": "neon", " glassmorphism ": "glass", "Friendly": "friendly",
                           "expressive": "playful", "Formal / Technical": "formal", "Warm": "warm"] {
            #expect(catalog.themeForExistingSite(named: name)?.id == id, "\(name)")
        }
        #expect(catalog.themeForExistingSite(named: "nothing") == nil)
        #expect(catalog.themeForExistingSite(named: "") == nil)
        for pack in catalog.offered.filter({ $0.pack != nil }) {
            #expect(catalog.themeForExistingSite(named: pack.name) == nil, "a pack is for a new site only: \(pack.id)")
            #expect(catalog.themeForExistingSite(named: pack.id) == nil)
        }
    }

    // DRIFT GUARD: decode the REAL bundled themes.json from the in-repo template.
    @Test func realThemesFileParsesToCompleteThemes() throws {
        let themes = try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL()))
        #expect(themes.count == 45, "expected 40 built-in themes + 5 ported packs (astrowind, starfolio, cactus, astropaper, astroplate)")
        // A duplicate id would silently collide in theme(id:)'s first{} lookup (and in the
        // template's Object.fromEntries) — enforce uniqueness at the source.
        let ids = themes.map(\.id)
        #expect(Set(ids).count == ids.count, "duplicate theme id in themes.json: \(ids)")
        for theme in themes {
            for key in ["color-primary", "color-accent", "font-heading", "font-body"] {
                #expect(theme.cssVars[key] != nil, "\(theme.id) missing --\(key)")
            }
        }
        let catalog = ThemeCatalog(themes: themes)
        for type in SiteType.allCases {
            #expect(catalog.theme(id: catalog.defaultThemeID(for: type)) != nil)
        }
    }

    // DRIFT GUARD (#1652): the Portfolio category's flagship pack entry, complete, in the real
    // catalog. The chooser pre-selects this id when Portfolio is picked and renders the entry's
    // committed thumbnail on the card, so a renamed id or a dropped pack/thumbnail/credit field
    // silently degrades the category to "first theme in the filtered list" with a synthesized card.
    @Test func realCatalogCarriesPortfolioFlagshipPack() throws {
        let themes = try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL()))
        let catalog = ThemeCatalog(themes: themes)
        #expect(catalog.defaultThemeID(for: .portfolio) == "starfolio")
        let starfolio = try #require(catalog.theme(id: "starfolio"))
        #expect(starfolio.category == "portfolio")
        #expect(starfolio.pack == "starfolio")
        #expect(starfolio.thumbnail == "packs/starfolio/thumbnail.png")
        #expect(starfolio.credit?.license == "MIT")
        #expect(starfolio.credit?.name.isEmpty == false)
        #expect(starfolio.credit?.url.isEmpty == false)
    }

    // DRIFT GUARD: every category that has a ported pack must have its flagship wired up —
    // `defaultThemeID(for:)` resolves to a real catalog entry that actually carries `pack`,
    // `category`, `thumbnail`, and `credit`, so the chooser's per-category pre-selection can
    // never land on a plain CSS-var theme once a pack ships for that category (spec §4).
    @Test func portedCategoriesPreselectTheirFlagshipPack() throws {
        let catalog = ThemeCatalog(themes: try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL())))
        for (type, category) in [
            (SiteType.business, "business"), (SiteType.personal, "personal"), (SiteType.blog, "blog"),
            (SiteType.portfolio, "portfolio"), (SiteType.organization, "organization"),
        ] {
            let theme = try #require(catalog.theme(id: catalog.defaultThemeID(for: type)))
            #expect(theme.category == category, "\(type) preselects \(theme.id), category \(theme.category ?? "nil")")
            #expect(theme.pack != nil, "\(theme.id) is not a pack entry")
            #expect(theme.thumbnail != nil, "\(theme.id) has no thumbnail")
            #expect(theme.credit != nil, "\(theme.id) has no credit")
        }
    }

    // DRIFT GUARD: a pack entry's `vars` must match the palette its global.css already bakes
    // in, so ThemeApplier's post-scaffold rewrite is a no-op reaffirmation (spec §3) rather
    // than a silent recolor of the port. Applies each real pack theme to its own real CSS.
    @Test func packThemeVarsMatchTheirBakedInPalette() throws {
        let template = Self.realThemesURL().deletingLastPathComponent().deletingLastPathComponent()
        let themes = try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL()))
        let packs = themes.filter { $0.pack != nil }
        #expect(!packs.isEmpty, "no pack entries in themes.json — this guard would vacuously pass")
        for theme in packs {
            let css = template.appendingPathComponent("packs/\(theme.pack!)/src/styles/global.css")
            let before = try String(contentsOf: css, encoding: .utf8)
            #expect(ThemeApplier.apply(theme, toCSS: before) == before,
                    "\(theme.id): applying the catalog vars rewrites packs/\(theme.pack!)'s global.css")
        }
    }

    // #2457: a built-in theme's dark link colour must land in the template's dark palette, and
    // only there, through both production write paths: ThemeApplier (scaffold) and
    // DesignApplyService (Theme wizard, ApplyThemeIntent, SetupThemeTool).
    @Test func builtInThemesWriteTheirDarkLinkColourIntoTheDarkBlockOnly() throws {
        let template = Self.realThemesURL().deletingLastPathComponent().deletingLastPathComponent()
        let globalCSS = try String(contentsOf: template.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        let builtIns = try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL())).filter { $0.pack == nil }
        #expect(builtIns.count >= 8, "fixture must include the built-in themes")
        for theme in builtIns {
            let darkLink = try #require(theme.cssVars["color-link-dark"], "\(theme.id) has no color-link-dark")
            let scaffolded = ThemeApplier.apply(theme, toCSS: globalCSS)
            let upserted = try #require(DesignApplyService.upsertRootVars(theme.cssVars, in: globalCSS))
            for (path, css) in [("ThemeApplier", scaffolded), ("DesignApplyService", upserted)] {
                #expect(Self.declarations(of: "color-link-dark", in: css) == [darkLink], "\(theme.id) via \(path)")
                let dark = try #require(DesignApplyService.darkRootBlockRange(in: css))
                #expect(css[dark.open..<dark.close].contains("--color-link-dark: \(darkLink);"), "\(theme.id) via \(path)")
            }
        }
    }

    // Each theme has an accent for light mode and one for dark mode. Both must land in their own
    // palette through both write paths, on the template and on a site with a theme pack's
    // stylesheet. Cactus's has a second dark rule, for a visitor's own choice.
    @Test func themesWriteEachAccentIntoItsOwnPalette() throws {
        let template = Self.realThemesURL().deletingLastPathComponent().deletingLastPathComponent()
        let themes = try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL()))
        for root in [""] + themes.compactMap(\.pack).map({ "packs/\($0)/" }) {
            let globalCSS = try String(contentsOf: template.appendingPathComponent("\(root)src/styles/global.css"), encoding: .utf8)
            let darkRules = root == "packs/cactus/" ? 2 : 1
            for theme in themes {
                let light = try #require(theme.cssVars["color-accent"])
                let dark = try #require(theme.cssVars["dark-color-accent"], "\(theme.id) has no dark accent")
                let upserted = try #require(DesignApplyService.upsertRootVars(theme.cssVars, in: globalCSS))
                for (path, css) in [("ThemeApplier", ThemeApplier.apply(theme, toCSS: globalCSS)), ("DesignApplyService", upserted)] {
                    #expect(Self.declarations(of: "color-accent", in: css) == [light] + Array(repeating: dark, count: darkRules),
                            "\(theme.id) on \(root) via \(path)")
                }
            }
        }
    }

    // Re-theming an existing site through the upsert path replaces the previous theme's dark
    // link colour rather than leaving it behind (#2457 review).
    @Test func reThemingReplacesThePreviousDarkLinkColour() throws {
        let template = Self.realThemesURL().deletingLastPathComponent().deletingLastPathComponent()
        let globalCSS = try String(contentsOf: template.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        let catalog = ThemeCatalog(themes: try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL())))
        let classic = try #require(catalog.theme(id: "classic"))
        let studio = try #require(catalog.theme(id: "studio"))
        let first = ThemeApplier.apply(classic, toCSS: globalCSS)
        let second = try #require(DesignApplyService.upsertRootVars(studio.cssVars, in: first))
        #expect(Self.declarations(of: "color-link-dark", in: second) == [studio.cssVars["color-link-dark"]!])
    }

    /// A new blank site starts with Neon, which has its own night colors.
    @Test func blankSitesStartWithNeonInBothModes() throws {
        let template = Self.realThemesURL().deletingLastPathComponent().deletingLastPathComponent()
        let globalCSS = try String(contentsOf: template.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        let catalog = ThemeCatalog(themes: try ThemeCatalog.parse(themesJSON: Data(contentsOf: Self.realThemesURL())))
        #expect(catalog.themes.first { $0.category == nil }?.id == "neon")
        let neon = try #require(catalog.theme(id: "neon"))
        let css = ThemeApplier.apply(neon, toCSS: globalCSS)
        #expect(ThemeApplier.apply(neon, toCSS: css) == css)
        let light = DesignApplyService.rootVars(in: css), dark = DesignApplyService.darkRootVars(in: css)
        #expect(light["color-accent"] == neon.cssVars["color-accent"])
        #expect(light["color-background"] == "#ffffff", "the day page is the template's")
        for name in ["primary", "accent", "background", "surface", "text", "text-muted"] {
            #expect(dark["color-\(name)"] == neon.cssVars["dark-color-\(name)"], "\(name)")
        }
        #expect(dark["color-link"] == "var(--color-link-dark)")

        // Text and links are easy to read in both modes, on the page and on a card.
        for (mode, vars, link) in [("light", light, "color-primary"), ("dark", dark, "color-link-dark")] {
            for name in ["color-text", "color-text-muted", "color-accent", link] {
                for ground in ["color-background", "color-surface"] {
                    let ratio = WCAGContrast.contrastRatio(try #require(vars[name]), try #require(vars[ground]))
                    #expect(ratio >= 4.5, "\(mode): \(name) on \(ground)")
                }
            }
        }

        // No color of Neon stays when the owner takes another theme.
        let classic = try #require(catalog.theme(id: "classic"))
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("neon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        let cssURL = site.appendingPathComponent("src/styles/global.css")
        try FileManager.default.createDirectory(at: cssURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try css.write(to: cssURL, atomically: true, encoding: .utf8)
        let changed = try #require(DesignApplyService.upsertRootVars(
            DesignApplyService.wholeDesignVars(classic.cssVars, sourceDirectory: site), in: css))
        for value in neon.cssVars.values where value.hasPrefix("#") {
            #expect(!changed.contains(value), "\(value)")
        }
    }

    /// Every value `--<name>:` is declared with in `css`, in order.
    static func declarations(of name: String, in css: String) -> [String] {
        let re = try! NSRegularExpression(pattern: "--\(name):\\s*([^;]*);")
        return re.matches(in: css, range: NSRange(css.startIndex..., in: css)).compactMap {
            Range($0.range(at: 1), in: css).map { String(css[$0]) }
        }
    }

    /// Resolve the real themes.json from the in-repo template (Resources/Template/).
    static func realThemesURL() -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return repoRoot.appendingPathComponent("Resources/Template/scripts/themes.json")
    }
}
