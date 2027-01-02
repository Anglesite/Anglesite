// Text sizes, shadows and page width as template tokens (#2555, fifth part): reading them from a
// design.md file, writing them back, and the settings pane's choices. Portable target, so these
// run on the Linux CI leg too.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("Design size tokens (#2555)")
struct DesignSizeTokensTests {
    /// The template's own `global.css`.
    static func templateCSS() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Resources/Template/src/styles/global.css"), encoding: .utf8)
    }

    static func mapping(_ tokens: [String: String]) -> DesignDocumentTokenMapping {
        DesignDocumentTokenMapping.map(DesignDocument(name: nil, description: nil, version: nil, tokens: tokens, sections: [], warnings: []))
    }

    // MARK: - Template

    @Test("the template declares each size token and has a rule that reads it")
    func templateReadsTokens() throws {
        let css = try Self.templateCSS()
        let vars = DesignApplyService.rootVars(in: css)
        for slot in DesignDocumentTokenMapping.sizeSlots {
            #expect(vars[slot.cssVar] != nil, "\(slot.cssVar) is declared")
            #expect(css.contains("var(--\(slot.cssVar)"), "\(slot.cssVar) is read")
        }
        // The defaults are the look the template had before these were tokens.
        #expect(vars["font-size-body"] == "1rem")
        #expect(vars["line-height-body"] == "1.6")
        #expect(vars["content-width"] == "72rem")
        #expect(vars["shadow-md"] == "none")
        #expect(DesignSettingsModel.readsSizeTokens(css))
    }

    // MARK: - Reading a design.md file

    @Test("body, heading, shadow and width tokens map onto the template")
    func mapsSizes() {
        let mapping = Self.mapping([
            "typography.body-md.fontSize": "18",
            "typography.body-md.lineHeight": "1.5",
            "typography.headline-lg.fontSize": "2.5rem",
            "typography.h2.fontSize": "28px",
            "typography.headline-sm.fontSize": "1.25em",
            "shadows.sm": "0 1px 2px rgb(0 0 0 / 0.1)",
            "elevation.md": "0 2px 4px rgba(0,0,0,0.1), inset 0 0 0 1px #00000010",
            "layout.maxWidth": "64ch",
        ])
        // A bare number is pixels in design.md tools; CSS needs the unit.
        #expect(mapping.cssVars["font-size-body"] == "18px")
        #expect(mapping.cssVars["line-height-body"] == "1.5")
        #expect(mapping.cssVars["font-size-h1"] == "2.5rem")
        #expect(mapping.cssVars["font-size-h2"] == "28px")
        #expect(mapping.cssVars["font-size-h3"] == "1.25em")
        #expect(mapping.cssVars["shadow-sm"] == "0 1px 2px rgb(0 0 0 / 0.1)")
        #expect(mapping.sources["shadow-md"] == "elevation.md")
        #expect(mapping.cssVars["content-width"] == "64ch")
        #expect(mapping.unusedTokens.isEmpty)
        #expect(mapping.rejected.isEmpty)
    }

    @Test("shadows and sizes that could reach outside the value are refused")
    func refusesUnsafe() {
        let mapping = Self.mapping([
            "shadows.sm": "0 0 4px url(https://example.com/x)",
            "shadows.md": "0 1px 2px red; } body { display: none",
            "typography.body-md.fontSize": "-1rem",
            "layout.content-width": "calc(100% - 2rem)",
        ])
        #expect(mapping.cssVars["shadow-sm"] == nil)
        #expect(mapping.cssVars["shadow-md"] == nil)
        #expect(mapping.cssVars["font-size-body"] == nil)
        #expect(mapping.cssVars["content-width"] == nil)
        #expect(mapping.rejected.count == 4)
    }

    @Test("line heights follow the body text size")
    func lineHeights() {
        // A bare number above a multiplier is pixels, as for a font size.
        #expect(DesignDocumentTokenMapping.checked("24", as: .lineHeight) == "24px")
        #expect(DesignDocumentTokenMapping.checked("1.5", as: .lineHeight) == "1.5")
        #expect(DesignDocumentTokenMapping.checked("4", as: .lineHeight) == "4")
        // `%` and `em` would resolve against the root's size on `html`; a multiplier doesn't.
        #expect(DesignDocumentTokenMapping.checked("150%", as: .lineHeight) == "1.5")
        #expect(DesignDocumentTokenMapping.checked("1.25em", as: .lineHeight) == "1.25")
        #expect(DesignDocumentTokenMapping.checked("200%", as: .lineHeight) == "2")
        #expect(DesignDocumentTokenMapping.checked("28px", as: .lineHeight) == "28px")
        #expect(DesignDocumentTokenMapping.checked("1.5rem", as: .lineHeight) == "1.5rem")
        #expect(DesignDocumentTokenMapping.checked("-1", as: .lineHeight) == nil)
        let mapping = Self.mapping(["typography.body-md.fontSize": "16", "typography.body-md.lineHeight": "24"])
        #expect(mapping.cssVars["line-height-body"] == "24px")
    }

    @Test("only real shadow layers are shadows")
    func shadowShapes() {
        for good in ["0 1px 2px #000", "inset 0 0 0 1px rgb(0 0 0 / 0.1)", "0 1px 2px red, 0 4px 8px 2px #0003", "1px 1px"] {
            #expect(DesignDocumentTokenMapping.checked(good, as: .shadow) == good, "\(good)")
        }
        // An elevation level, a bare colour, unknown units and words are refused.
        for bad in ["3", "#000", "2dp", "#123 foo", "0 1px 2px 3px 4px #000", "0 1px #000 #fff", "0 1px 2px,"] {
            #expect(DesignDocumentTokenMapping.checked(bad, as: .shadow) == nil, "\(bad)")
        }
        let mapping = Self.mapping(["elevation.sm": "1", "elevation.md": "3"])
        #expect(mapping.cssVars["shadow-md"] == nil)
        #expect(mapping.rejected.map(\.tokenPath).sorted() == ["elevation.md", "elevation.sm"])
    }

    @Test("none is a shadow, and zero stays unitless")
    func noneAndZero() {
        #expect(DesignDocumentTokenMapping.checked("none", as: .shadow) == "none")
        #expect(DesignDocumentTokenMapping.checked("0", as: .size) == "0")
        #expect(DesignDocumentTokenMapping.checked("16.5", as: .size) == "16.5px")
        #expect(DesignDocumentTokenMapping.checked("100%", as: .size) == "100%")
        #expect(DesignDocumentTokenMapping.checked("inset", as: .shadow) == nil)
    }

    // MARK: - Writing DESIGN.md

    static let sizeVars = [
        "font-heading": "system-ui, sans-serif", "font-body": "system-ui, sans-serif",
        "font-size-body": "1.125rem", "line-height-body": "1.6",
        "font-size-h1": "2em", "font-size-h2": "1.5em", "font-size-h3": "1.17em",
        "spacing-unit": "0.25rem", "radius-sm": "0.25rem", "radius-md": "0.5rem", "radius-lg": "1rem",
        "shadow-sm": "0 1px 2px rgb(0 0 0 / 0.06)", "shadow-md": "0 2px 8px rgb(0 0 0 / 0.08)",
        "content-width": "48rem",
    ]

    @Test("a generated file opens each group once and reads back into the same values")
    func roundTrip() {
        let md = DesignContextDocument.render(
            axes: nil, cssVars: Self.sizeVars, brandVoicePreamble: nil, freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        let frontMatter = md.components(separatedBy: "\n---")[0]
        #expect(frontMatter.components(separatedBy: "\ntypography:").count == 2)
        #expect(frontMatter.components(separatedBy: "\n  headline-lg:").count == 2)
        #expect(frontMatter.components(separatedBy: "\n  body-md:").count == 2)
        let doc = DesignDocumentParser.parse(md)
        #expect(doc.warnings.isEmpty)
        #expect(doc.sections.map(\.heading) == ["Typography", "Layout", "Elevation & Depth", "Shapes"])
        let mapping = DesignDocumentTokenMapping.map(doc)
        for (key, value) in Self.sizeVars {
            #expect(mapping.cssVars[key] == value, "\(key)")
        }
        #expect(mapping.unusedTokens.isEmpty)
    }

    @Test("a regenerated DESIGN.md gets the sizes global.css has and the apply doesn't set")
    func regenerationKeepsSizes() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil, css: DesignSettingsModelTests.css
            .replacingOccurrences(of: "  --radius-lg: 1rem;\n", with: "  --radius-lg: 1rem;\n  --font-size-body: 1.25rem;\n  --content-width: 90rem;\n  --shadow-md: 0 2px 8px #0002;\n"))
        let vars = DesignApplyService.designContextVars(
            ["color-primary": "#123456", "content-width": "60rem"], sourceDirectory: package.sourceURL)
        #expect(vars["font-size-body"] == "1.25rem")
        // The apply's own value wins; a radius is not a size token.
        #expect(vars["content-width"] == "60rem")
        #expect(vars["radius-md"] == nil)
        let md = DesignContextDocument.render(
            axes: nil, cssVars: vars, brandVoicePreamble: nil, freedesignmdSystem: nil, appliedThemeOrPackID: "warm")
        // The front matter and the tables come from the same values.
        #expect(DesignDocumentParser.parse(md).tokens["typography.body-md.fontSize"] == "1.25rem")
        #expect(md.contains("| `--font-size-body` | `1.25rem` |"))
        #expect(md.contains("## Elevation & Depth"))
        #expect(md.contains("| `--content-width` | `60rem` |"))
    }

    // MARK: - The template and the theme packs

    /// The repository root.
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Each theme pack's `global.css`, by pack name.
    static func packStylesheets() throws -> [(name: String, css: String)] {
        let packs = repoRoot.appendingPathComponent("Resources/Template/packs", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: packs.path).sorted()
        return try names.compactMap { name in
            let url = packs.appendingPathComponent(name).appendingPathComponent("src/styles/global.css")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (name, try String(contentsOf: url, encoding: .utf8))
        }
    }

    /// Every `var(--<token>, <fallback>)` fallback in `css`.
    static func fallbacks(of token: String, in css: String) -> [String] {
        let pattern = #"var\(--\#(NSRegularExpression.escapedPattern(for: token)),\s*([^)]+)\)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: css, range: NSRange(css.startIndex..., in: css)).compactMap { match in
            Range(match.range(at: 1), in: css).map { css[$0].trimmingCharacters(in: .whitespaces) }
        }
    }

    @Test("the template and every theme pack declare the size tokens and read them")
    func packsReadTokens() throws {
        let template = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Resources/Template/src/styles/global.css"), encoding: .utf8)
        let packs = try Self.packStylesheets()
        #expect(packs.count >= 5)
        for (name, css) in [("template", template)] + packs {
            let vars = DesignApplyService.rootVars(in: css)
            for slot in DesignDocumentTokenMapping.sizeSlots {
                let declared = vars[slot.cssVar]
                #expect(declared != nil, "\(name) declares --\(slot.cssVar)")
                #expect(css.contains("var(--\(slot.cssVar)"), "\(name) reads --\(slot.cssVar)")
                // Each fallback is the declared default, so a site whose :root lacks the token
                // looks the same.
                for fallback in Self.fallbacks(of: slot.cssVar, in: css) {
                    #expect(fallback == declared, "\(name): --\(slot.cssVar) falls back to \(fallback), declares \(declared ?? "nothing")")
                }
            }
            #expect(DesignSettingsModel.readsSizeTokens(css), "\(name) shows the size fields")
        }
    }

    @Test("each pack's defaults are its own look")
    func packDefaults() throws {
        let stylesheets = try Self.packStylesheets()
        let packs = Dictionary(uniqueKeysWithValues: stylesheets.map { ($0.name, DesignApplyService.rootVars(in: $0.css)) })
        #expect(packs["astrowind"]?["content-width"] == "72rem")
        #expect(packs["astroplate"]?["content-width"] == "68rem")
        #expect(packs["astropaper"]?["content-width"] == "48rem")
        #expect(packs["astropaper"]?["line-height-body"] == "1.75")
        #expect(packs["cactus"]?["content-width"] == "48rem")
        #expect(packs["cactus"]?["line-height-body"] == "1.75")
        #expect(packs["starfolio"]?["content-width"] == "44rem")
        #expect(packs["starfolio"]?["font-size-h2"] == "1.25rem")
        for (name, vars) in packs {
            #expect(vars["shadow-md"] == "none", "\(name) stays flat")
        }
    }

    @Test("a size that points at another token is read as the value it stands for")
    func resolved() {
        let css = ":root {\n  --measure: 48rem;\n  --content-width: var(--measure);\n  --loop: var(--loop);\n}\n"
        #expect(DesignSizeTokens.resolved("var(--content-width)", in: css) == "48rem")
        #expect(DesignSizeTokens.resolved("var(--content-width, 72rem)", in: css) == "48rem")
        #expect(DesignSizeTokens.resolved("var(--unknown, 30rem)", in: css) == "30rem")
        #expect(DesignSizeTokens.resolved("var(--unknown)", in: css) == "var(--unknown)")
        #expect(DesignSizeTokens.resolved("calc(var(--measure) * 2)", in: css) == "calc(var(--measure) * 2)")
        #expect(DesignSizeTokens.resolved("var(--loop)", in: css) == "var(--loop)")
    }

    // MARK: - Design Settings

    static let cssWithRules = DesignSettingsModelTests.css + """

    body { font-size: var(--font-size-body, 1rem); }
    main { max-width: var(--content-width, 72rem); }
    .embed-card { box-shadow: var(--shadow-md, none); }
    """

    @Test("a site whose stylesheet reads the tokens gets the fields, set to the template's own") @MainActor
    func fieldsOnNewSite() throws {
        let model = DesignSettingsModel(package: try DesignSettingsModelTests.package(designMD: nil, css: Self.cssWithRules))
        #expect(model.offersSizes)
        #expect(model.textSize == .standard)
        #expect(model.pageWidth == .standard)
        #expect(model.shadows == .flat)
        // The :root has none of the tokens yet; the template's own values are no change.
        #expect(!model.hasChanges)
    }

    @Test("saving a text size, width and shadow writes them to global.css and DESIGN.md") @MainActor
    func savesSizes() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil, css: Self.cssWithRules)
        let model = DesignSettingsModel(package: package)
        model.textSize = .large
        model.pageWidth = .narrow
        model.shadows = .soft
        #expect(model.hasChanges)
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--font-size-body: 1.125rem;"))
        #expect(css.contains("--content-width: 48rem;"))
        #expect(css.contains("--shadow-md: 0 2px 8px rgb(0 0 0 / 0.08);"))
        let md = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        let doc = DesignDocumentParser.parse(md)
        #expect(doc.tokens["typography.body-md.fontSize"] == "1.125rem")
        #expect(doc.tokens["layout.content-width"] == "48rem")
        #expect(doc.tokens["shadows.sm"] == "0 1px 2px rgb(0 0 0 / 0.06)")

        let reopened = DesignSettingsModel(package: package)
        #expect(reopened.textSize == .large)
        #expect(reopened.pageWidth == .narrow)
        #expect(reopened.shadows == .soft)
        #expect(!reopened.hasChanges)
    }

    @Test("a value no choice matches is kept, and offered as the design file's") @MainActor
    func customValues() throws {
        let css = Self.cssWithRules.replacingOccurrences(
            of: "  --radius-lg: 1rem;\n", with: "  --radius-lg: 1rem;\n  --font-size-body: 17px;\n")
        let model = DesignSettingsModel(package: try DesignSettingsModelTests.package(designMD: nil, css: css))
        #expect(model.textSize == .custom)
        #expect(model.offersCustomTextSize)
        #expect(model.cssVars["font-size-body"] == nil)
        #expect(!model.hasChanges)
    }

    @Test("an imported site whose stylesheet reads no size tokens has no fields, and saving writes none") @MainActor
    func importedSite() throws {
        let package = try DesignSettingsModelTests.package(designMD: nil)
        let model = DesignSettingsModel(package: package)
        #expect(!model.offersSizes)
        model.colors[0].value = "#14532d"
        #expect(model.cssVars["font-size-body"] == nil)
        #expect(model.cssVars["content-width"] == nil)
        model.save()
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(!css.contains("--font-size-body"))
    }

    @Test("a body text size is not mistaken for a font list") @MainActor
    func sizeIsNotAFont() throws {
        let css = Self.cssWithRules.replacingOccurrences(
            of: "  --radius-lg: 1rem;\n", with: "  --radius-lg: 1rem;\n  --font-size-body: 1.125rem;\n")
        let model = DesignSettingsModel(package: try DesignSettingsModelTests.package(designMD: nil, css: css))
        #expect(model.textSize == .large)
        #expect(model.changedVars.isEmpty)
    }
}
