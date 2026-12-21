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

    @Test("a regenerated DESIGN.md keeps the sizes global.css has and this apply doesn't set")
    func regenerationKeepsSizes() {
        let md = DesignContextDocument.render(
            axes: nil, cssVars: ["color-primary": "#123456"], brandVoicePreamble: nil,
            freedesignmdSystem: nil, appliedThemeOrPackID: "warm")
        let css = ["color-primary": "#123456", "font-size-body": "1.25rem", "content-width": "90rem", "radius-md": "1rem"]
        let merged = DesignApplyService.withSizeTokens(md, from: css, except: ["color-primary": "#123456", "content-width": "90rem"])
        let doc = DesignDocumentParser.parse(merged)
        #expect(doc.tokens["typography.body-md.fontSize"] == "1.25rem")
        // This apply set the width itself; the radius is not a size token.
        #expect(doc.tokens["layout.content-width"] == nil)
        #expect(doc.tokens["rounded.md"] == nil)
        #expect(GeneratedDesignDocument.isOwned(merged))
        #expect(DesignApplyService.withSizeTokens(md, from: ["color-primary": "#123456"], except: [:]) == md)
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

    @Test("a site made before the tokens has no fields, and saving writes none") @MainActor
    func olderSite() throws {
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
