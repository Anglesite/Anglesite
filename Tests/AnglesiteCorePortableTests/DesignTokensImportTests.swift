import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Design tokens import")
struct DesignTokensImportTests {
    private func read(_ json: String) throws -> DesignTokensImport { try DesignTokensImport(data: Data(json.utf8)) }

    private func changes(_ json: String, to site: [String: String]) throws -> [String] {
        try read(json).changes(to: site).changes.map { "\($0.token): \($0.before) > \($0.after)" }
    }

    private static let css = """
        :root { --color-primary: #2563EB; --color-link: var(--color-primary); --font-body: 'Open Sans', system-ui; --radius-sm: 0;
          --font-size-h1: 2em; --shadow-md: 0 2px 8px rgb(0 0 0 / 0.08); --shadow-sm: none; --line-height-body: 1.6; --brand-gap: 12px;
          --brand-tint: oklch(0.62 0.2 250 / 0.5); }
        @media (prefers-color-scheme: dark) { :root { --color-primary: #fff; --color-link-dark: var(--color-primary); --color-link: var(--color-link-dark); } }
        """

    @Test("a file that Anglesite wrote changes nothing on the same site")
    func roundTrip() throws {
        let site = DesignApplyService.siteVars(in: Self.css)
        let result = try DesignTokensImport(data: try DesignTokensExport(name: "Site", css: Self.css).data).changes(to: site)
        #expect(result.changes.isEmpty, "\(result.changes)")
        #expect(result.unused.isEmpty)
    }

    @Test("a changed file changes the same values, in the mode that they are for")
    func changed() throws {
        let data = try DesignTokensExport(name: "Site", css: Self.css.replacing("#2563EB", with: "#14532d").replacing("#fff", with: "#ccc").replacing("2em", with: "3em")).data
        let result = try DesignTokensImport(data: data).changes(to: DesignApplyService.siteVars(in: Self.css))
        #expect(result.changes.map { "\($0.token) \($0.after)" } == ["color-primary #14532d", "dark-color-primary #cccccc", "font-size-h1 3em"])
    }

    @Test("the names of other tools find their places, and the rest is not used")
    func foreign() throws {
        let json = #"""
            {
              "Color": {"$type": "color", "brand": {"$value": "{palette.blue}"}, "on-surface": {"$value": "#111"}},
              "palette": {"blue": {"$type": "color", "$value": {"colorSpace": "srgb", "components": [0, 0, 1]}}},
              "motion": {"quick": {"$type": "duration", "$value": {"value": 100, "unit": "ms"}}, "gap": {"$type": "dimension", "$value": "4px"}},
              "radius": {"sm": {"$type": "dimension", "$value": {"$ref": "#/motion/gap/$value"}}}
            }
            """#
        let site = ["color-primary": "#000000", "color-text": "#111111", "radius-sm": "0"]
        #expect(try changes(json, to: site) == ["color-primary: #000000 > #0000ff", "radius-sm: 0 > 4px"])
        #expect(try read(json).changes(to: site).unused == ["motion.gap", "palette.blue"])
    }

    @Test("a resolver with its own sets is read, and one that only points to files says so")
    func resolver() throws {
        let json = #"""
            {"version": "2025.10",
             "sets": {"a": {"sources": [{"color": {"primary": {"$type": "color", "$value": "#111111"}}}, {"$ref": "#/sets/b"}]},
                      "b": {"sources": [{"color": {"primary": {"$value": "#222222", "$type": "color"}}}]}},
             "resolutionOrder": [{"$ref": "#/sets/a"}, {"type": "modifier", "name": "theme", "contexts": {
               "Dark": [{"color": {"primary": {"$type": "color", "$value": "#333333"}}}],
               "Light": [{"color": {"primary": {"$type": "color", "$value": "#444444"}}}]}}]}
            """#
        #expect(try changes(json, to: ["color-primary": "#000000", "dark-color-primary": "#000000"])
            == ["color-primary: #000000 > #444444", "dark-color-primary: #000000 > #333333"])
        #expect(throws: DesignTokensImport.Failure.needsOtherFiles) {
            try read(#"{"version": "2025.10", "resolutionOrder": [{"type": "set", "name": "a", "sources": [{"$ref": "base.tokens.json"}]}]}"#)
        }
    }

    @Test("a file with no tokens is refused", arguments: ["", "[]", "{}", #"{"name": "app", "version": "1.0"}"#, #"{"a": {"$value": "{a}", "$type": "color"}}"#])
    func refused(json: String) {
        #expect(throws: DesignTokensImport.Failure.notTokens) { try read(json) }
    }

    @Test("a value that could do more than set its property does not get in", arguments: [
        "#fff; } body { display: none", "url(https://example.com/a)", "red\\", "var(--x", "\"a",
    ])
    func unsafe(css: String) throws {
        let tokens: [String: Any] = [
            "color": ["primary": ["$type": "color", "$value": css]], "other": ["brand": ["$type": "color", "$value": css]],
        ]
        let data = try JSONSerialization.data(withJSONObject: tokens)
        let result = try DesignTokensImport(data: data).changes(to: ["color-primary": "#000000", "brand": "red"])
        #expect(result.changes.isEmpty)
        #expect(result.unused == ["color.primary", "other.brand"])
    }

    @Test("shadows come back as CSS")
    func shadows() throws {
        let json = #"""
            {"c": {"$type": "color", "$value": {"colorSpace": "hsl", "components": ["none", 10, 20], "alpha": 0.5}},
             "shadow": {"$type": "shadow", "md": {"$value": [
               {"color": "{c}", "offsetX": {"value": 0, "unit": "px"}, "offsetY": {"value": 1.5, "unit": "px"},
                "blur": {"value": 0, "unit": "px"}, "spread": {"value": 2, "unit": "rem"}, "inset": true},
               "{shadow.sm}"]},
               "sm": {"$value": {"color": "#000", "offsetX": "1px", "offsetY": "1px", "blur": "2px", "spread": "0"}}}}
            """#
        #expect(try read(json).light[["shadow", "md"]]?.css == "inset 0 1.5px 0 2rem hsl(none 10% 20% / 0.5), 1px 1px 2px #000")
    }
}
