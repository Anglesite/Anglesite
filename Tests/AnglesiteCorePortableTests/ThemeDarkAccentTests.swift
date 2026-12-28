import Foundation
import Testing
@testable import AnglesiteCore

/// A theme's accent for light mode and its accent for dark mode, and the live contrast check that
/// reads both palettes.
@Suite("Theme colors in light and dark mode")
struct ThemeDarkAccentTests {
    private static let css = """
    /* The dark rules below: @media (prefers-color-scheme: dark) { :root { … } } */
    :root {
      --color-primary: #111111;
      --color-accent: #222222;
    }
    @media (prefers-color-scheme: dark) {
      :root:not([data-theme="light"]) {
        --color-primary: #333333;
        --color-accent: #444444;
      }
    }
    :root[data-theme="dark"] {
      --color-accent: #444444;
    }
    :root[data-theme="print"] {
      --color-accent: #222222;
    }
    """

    private static func theme(_ vars: [String: String]) -> Theme {
        Theme(id: "t", name: "T", blurb: "", swatch: [], cssVars: vars)
    }

    private static func values(_ name: String, in css: String) -> [String] {
        css.matches(of: /--([\w-]+): (#\w+);/).filter { $0.1 == name }.map { String($0.2) }
    }

    @Test("a dark- value goes to the dark rules, and its partner to the others")
    func splitsTheTwoValues() {
        let out = ThemeApplier.apply(
            Self.theme(["color-primary": "#aaaaaa", "color-accent": "#bbbbbb", "dark-color-accent": "#cccccc"]),
            toCSS: Self.css)

        #expect(Self.values("color-accent", in: out) == ["#bbbbbb", "#cccccc", "#cccccc", "#bbbbbb"])
        #expect(Self.values("color-primary", in: out) == ["#aaaaaa", "#aaaaaa"])
        #expect(!out.contains("--dark-"))
    }

    @Test("a theme with one accent writes it in both modes")
    func oneValueForBoth() {
        let out = ThemeApplier.apply(Self.theme(["color-accent": "#bbbbbb"]), toCSS: Self.css)
        #expect(Set(Self.values("color-accent", in: out)) == ["#bbbbbb"])
    }

    @Test("a theme with a dark accent still puts the template's dark page back")
    func darkAccentIsNoPalette() {
        #expect(!DesignApplyService.hasDarkPalette(["color-link-dark": "#7f9fcb", "dark-color-accent": "#c8a951"]))
        #expect(DesignApplyService.hasDarkPalette(["dark-color-accent": "#c8a951", "dark-color-background": "#000000"]))
    }

    @Test("the design wizard writes a dark value to both of Cactus's dark rules")
    func bothDarkRules() throws {
        let out = try #require(DesignApplyService.upsertRootVars(
            ["color-accent": "#bbbbbb", "dark-color-accent": "#cccccc"],
            in: String(Self.css.drop { $0 != "\n" })))
        #expect(Self.values("color-accent", in: out) == ["#bbbbbb", "#cccccc", "#cccccc", "#222222"])
    }

    @Test("a design with one accent replaces a theme pack's dark accent too, light enough to read")
    func oneAccentOnAPack() throws {
        let source = try Self.site("""
        :root { --color-accent: #111111; }
        @media (prefers-color-scheme: dark) {
          :root { --color-accent: #e2a17a; --color-background: #0f141a; --color-surface: #182029; }
        }
        """)
        defer { try? FileManager.default.removeItem(at: source) }

        let vars = DesignApplyService.wholeDesignVars(["color-accent": "#1e3a5f"], sourceDirectory: source)
        let dark = try #require(vars["dark-color-accent"])
        #expect(vars["color-accent"] == "#1e3a5f")
        #expect(WCAGContrast.meetsAA(fg: dark, bg: "#182029"))
        #expect(DesignApplyService.wholeDesignVars(["color-primary": "#1e3a5f"], sourceDirectory: source)
            == ["color-primary": "#1e3a5f"])
    }

    // MARK: ContrastGate

    private static func site(_ css: String) throws -> URL {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("dark-accent-\(UUID().uuidString)")
        let styles = source.appendingPathComponent("src/styles")
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try css.write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        return source
    }

    private static func findings(_ css: String) throws -> [Finding] {
        let source = try site(css)
        defer { try? FileManager.default.removeItem(at: source) }
        let model = BlockModel(path: "src/pages/index.astro", version: "v1", rootIds: [], blocks: [:])
        return try ContrastGate.analyze(model: model, context: GateContext.build(fromSourceDirectory: source))
    }

    @Test("text that is hard to read in dark mode only is reported, and the message says so")
    func reportsTheDarkPalette() throws {
        let found = try Self.findings("""
        :root { --color-text: #111111; --color-background: #ffffff; }
        @media (prefers-color-scheme: dark) {
          :root { --color-background: #222222; }
        }
        """)

        #expect(found.map(\.id) == ["\(rootParentID)::contrast::color-text-on-color-background-dark"])
        #expect(found.first?.message.hasPrefix("Body text is hard to read in dark mode") == true)
    }

    @Test("the same pair in both modes gives two findings")
    func bothPalettes() throws {
        let found = try Self.findings("""
        :root { --color-text: #888888; --color-background: #999999; }
        @media (prefers-color-scheme: dark) {
          :root { --color-background: #777777; }
        }
        """)
        #expect(Set(found.map(\.id)).count == 2)
    }

    @Test("dark links are checked in the color that they have, not in the brand color")
    func readsTheLinkToken() throws {
        let page = ":root { --color-primary: #1e3a5f; --color-background: #ffffff; --color-link: var(--color-primary); }\na { color: var(--color-link); }\n"
        let dark = "@media (prefers-color-scheme: dark) { :root { --color-background: #0f172a; --color-link: var(--color-link-dark); --color-link-dark: "

        #expect(try Self.findings(page + dark + "#7f9fcb; } }").isEmpty)
        #expect(try Self.findings(page + dark + "#1e3a60; } }").map(\.message).first?.hasPrefix("Links are hard to read in dark mode") == true)
    }

    @Test("only the color property says what links and text are drawn in")
    func readsTheColorProperty() {
        #expect(ContrastGate.parseLinkToken(from: """
        a { background-color: var(--color-surface); text-decoration-color: var(--color-accent); color: var(--color-link); }
        """) == "color-link")
        #expect(ContrastGate.parseLinkToken(from: "/* a {\n color: var(--old); } */\na {color: var(--new); }") == "new")
        #expect(ContrastGate.parseLinkToken(from: "p { color: var(--color-text); }") == "color-primary")
        #expect(!ContrastGate.drawsText(in: "color-accent", css: "i { border-color: var(--color-accent); }"))
        #expect(ContrastGate.drawsText(in: "color-accent", css: "i { color: var(--color-accent); }"))
    }

    @Test("the accent is checked on a site that draws text in it")
    func accentAsText() throws {
        let palette = ":root { --color-accent: #e07a5f; --color-background: #ffffff; }\n"
        #expect(try Self.findings(palette + ".mark { border-color: var(--color-accent); }").isEmpty)
        #expect(try Self.findings(palette + ".tag { color: var(--color-accent); }").map(\.id)
            == ["\(rootParentID)::contrast::color-accent-on-color-background"])
    }

    @Test("a new site has no contrast warning in either mode, with each theme")
    func newSitesAreReadable() throws {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template")
        let themes = try ThemeCatalog.parse(themesJSON: Data(contentsOf: template.appendingPathComponent("scripts/themes.json")))
        func css(_ pack: String?) throws -> String {
            let root = pack.map { template.appendingPathComponent("packs/\($0)") } ?? template
            return try String(contentsOf: root.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        }

        #expect(try Self.findings(css(nil)).isEmpty)
        for theme in themes {
            let stylesheet = try css(theme.pack)
            let themed = ThemeApplier.apply(theme, toCSS: stylesheet)
            let messages = try Self.findings(themed).map(\.message)
            #expect(messages == [], "\(theme.id): \(messages)")
            if theme.pack != nil { #expect(themed == stylesheet, "\(theme.id): its theme changes its own stylesheet") }
        }
    }
}
