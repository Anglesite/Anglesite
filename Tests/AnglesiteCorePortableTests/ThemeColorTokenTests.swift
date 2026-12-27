import Testing
import Foundation
@testable import AnglesiteCore

@Suite("ThemeColorToken")
struct ThemeColorTokenTests {
    private static let css = """
    :root { --color-primary: #2563eb; --color-background: #ffffff; --color-surface: #f8fafc; --color-text: #1e293b; }
    @media (prefers-color-scheme: dark) {
      :root { --color-primary: #60a5fa; --color-background: #0f172a; --color-surface: #1e293b; }
    }
    """

    private static func templateFile(_ path: String) throws -> Data {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: root.appendingPathComponent("Resources/Template").appendingPathComponent(path))
    }

    @Test("a pair is readable only when the light and the dark palette both reach 3:1")
    func checksBothPalettes() {
        #expect(ThemeColorToken.isLargeTextReadable(.background, on: .primary, css: Self.css))
        // Below 3:1 in both palettes.
        #expect(!ThemeColorToken.isLargeTextReadable(.surface, on: .background, css: Self.css))
        // 14:1 on the light page. The dark block keeps the same dark text on a dark background.
        #expect(!ThemeColorToken.isLargeTextReadable(.text, on: .background, css: Self.css))
    }

    @Test("a color that can't be read as hex, or isn't there, gives no warning")
    func unknownColorsPass() {
        let css = ":root { --color-primary: oklch(60% 0.2 260); --color-background: #ffffff; }"
        #expect(ThemeColorToken.isLargeTextReadable(.background, on: .primary, css: css))
        #expect(ThemeColorToken.isLargeTextReadable(.accent, on: .background, css: css))
        #expect(ThemeColorToken.isLargeTextReadable(.text, on: .background, css: ""))
    }

    @Test("the template's stylesheet declares every token, and a new sign is readable")
    func matchesTemplate() throws {
        let css = String(decoding: try Self.templateFile("src/styles/global.css"), as: UTF8.self)
        let vars = DesignApplyService.rootVars(in: css)
        for token in ThemeColorToken.allCases {
            #expect(vars[token.cssName] != nil, "\(token.cssName)")
        }
        #expect(ThemeColorToken.isLargeTextReadable(.background, on: .primary, css: css))
    }

    @Test("RaisedSign.astro knows the same colors")
    func matchesComponent() throws {
        let source = String(decoding: try Self.templateFile("src/components/effects/RaisedSign.astro"), as: UTF8.self)
        let union = ThemeColorToken.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: " | ")
        #expect(source.contains("type ThemeColor = \(union);"))
    }
}
