import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Design tokens export")
struct DesignTokensExportTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func json(_ text: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }

    private func export(_ css: String) throws -> (file: DesignTokensExport, json: NSDictionary) {
        let file = try DesignTokensExport(name: "Café", css: css)
        return (file, try #require(try JSONSerialization.jsonObject(with: file.data) as? NSDictionary))
    }

    @Test("each kind of value has its type, and a value that the format does not have stays as CSS")
    func kinds() throws {
        let (file, tokens) = try export("""
            :root { --color-primary: #2563eb; --color-link: var(--color-primary); --font-body: "Open Sans", system-ui;
              --font-size-body: 1rem; --font-size-h1: 2em; --line-height-body: 1.6; --radius-sm: 0; --brand-gap: 12px;
              --shadow-md: inset 0 1px 2px rgb(0 0 0 / 25%), 0 0.5rem 1px var(--color-primary); --shadow-sm: none; }
            """)
        #expect(file.fileExtension == "tokens.json")
        #expect(file.cssOnly == ["font-size-h1"])
        #expect(tokens == (try json(#"""
            {
              "color": {
                "primary": {"$type": "color", "$value": {"colorSpace": "srgb", "components": [0.1451, 0.3882, 0.9216], "hex": "#2563eb"}},
                "link": {"$type": "color", "$value": "{color.primary}"}
              },
              "font": {"body": {"$type": "fontFamily", "$value": ["Open Sans", "system-ui"]}},
              "font-size": {"body": {"$type": "dimension", "$value": {"value": 1, "unit": "rem"}}},
              "line-height": {"body": {"$type": "number", "$value": 1.6}},
              "radius": {"sm": {"$type": "dimension", "$value": {"value": 0, "unit": "px"}}},
              "other": {"brand-gap": {"$type": "dimension", "$value": {"value": 12, "unit": "px"}}},
              "shadow": {"md": {"$type": "shadow", "$value": [
                {"color": {"colorSpace": "srgb", "components": [0, 0, 0], "alpha": 0.25}, "inset": true,
                 "offsetX": {"value": 0, "unit": "px"}, "offsetY": {"value": 1, "unit": "px"},
                 "blur": {"value": 2, "unit": "px"}, "spread": {"value": 0, "unit": "px"}},
                {"color": "{color.primary}",
                 "offsetX": {"value": 0, "unit": "px"}, "offsetY": {"value": 0.5, "unit": "rem"},
                 "blur": {"value": 1, "unit": "px"}, "spread": {"value": 0, "unit": "px"}}
              ]}},
              "$extensions": {"io.dwk.anglesite": {"css": {"font-size-h1": "2em", "shadow-sm": "none"}}}
            }
            """#)))
    }

    @Test("a dark mode is a second context in one file")
    func dark() throws {
        let (file, resolver) = try export("""
            :root { --color-text: #000; --color-link: #00f; }
            @media (prefers-color-scheme: dark) { :root { --color-text: #fff; --color-link-dark: var(--color-text); --color-link: var(--color-link-dark); } }
            """)
        #expect(file.fileExtension == "resolver.json")
        #expect(file.cssOnly.isEmpty)
        #expect(resolver == (try json(#"""
            {
              "version": "2025.10", "name": "Café",
              "sets": {"site": {"sources": [{"color": {
                "text": {"$type": "color", "$value": {"colorSpace": "srgb", "components": [0, 0, 0], "hex": "#000000"}},
                "link": {"$type": "color", "$value": {"colorSpace": "srgb", "components": [0, 0, 1], "hex": "#0000ff"}}
              }}]}},
              "modifiers": {"mode": {"default": "light", "contexts": {"light": [], "dark": [{"color": {
                "text": {"$type": "color", "$value": {"colorSpace": "srgb", "components": [1, 1, 1], "hex": "#ffffff"}},
                "link-dark": {"$type": "color", "$value": "{color.text}"},
                "link": {"$type": "color", "$value": "{color.link-dark}"}
              }}]}}},
              "resolutionOrder": [{"$ref": "#/sets/site"}, {"$ref": "#/modifiers/mode"}]
            }
            """#)))
    }

    @Test("colors keep their color space", arguments: [
        ("oklch(62% 0.2 250deg / 50%)", #"{"colorSpace": "oklch", "components": [0.62, 0.2, 250], "alpha": 0.5}"#),
        ("hsla(210, 50%, 40%, 0.3)", #"{"colorSpace": "hsl", "components": [210, 50, 40], "alpha": 0.3}"#),
        ("rgb(255 51 0)", #"{"colorSpace": "srgb", "components": [1, 0.2, 0]}"#),
        ("color(display-p3 1 0.5 none)", #"{"colorSpace": "display-p3", "components": [1, 0.5, "none"]}"#),
        ("#1234", ##"{"colorSpace": "srgb", "components": [0.0667, 0.1333, 0.2], "alpha": 0.2667, "hex": "#112233"}"##),
    ])
    func colors(css: String, expected: String) throws {
        let value = try #require(CSSTokenValue.color(css))
        #expect(value.rawValue as? NSDictionary == (try json(expected)))
    }

    @Test("what is not a whole value of the format is not one", arguments: [
        "clamp(1rem, 2vw, 2rem)", "color-mix(in oklab, red, blue)", "oklch(from var(--a) l c h)", "#12345", "1.5em", "var(--a, 1px)", "", "0 1px",
    ])
    func unknown(css: String) {
        #expect(CSSTokenValue.token(css, inGroup: "color") == nil)
        #expect(CSSTokenValue.token(css, inGroup: "shadow") == nil)
        #expect(CSSTokenValue.alias(css) == nil)
    }

    @Test("two names for each other are no token")
    func circle() throws {
        #expect(try export(":root { --color-a: var(--color-b); --color-b: var(--color-a); --color-c: var(--gone); }").file.cssOnly == ["color-a", "color-b", "color-c"])
    }

    @Test("the template's own tokens all go to the file, but the sizes that follow the text")
    func template() throws {
        let css = try String(contentsOf: Self.repository.appendingPathComponent("Resources/Template/src/styles/global.css"), encoding: .utf8)
        let file = try DesignTokensExport(name: "Site", css: css)
        #expect(file.fileExtension == "resolver.json")
        #expect(file.cssOnly == ["font-size-h1", "font-size-h2", "font-size-h3"])
    }
}
