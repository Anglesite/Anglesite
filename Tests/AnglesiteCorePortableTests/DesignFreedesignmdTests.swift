// freedesignmd.com systems as design files (#2555): one-line flow mappings in the reader and the
// editor, the `freedesignmd/v2` token names in the mapping, and the theme wizard's freedesignmd
// source writing those tokens. Portable target: no network — the wizard tests give the file
// text through `useFreedesignmdDesign(markdown:slug:)`.
import Testing
import Foundation
@testable import AnglesiteCore

/// A shortened file in the shape freedesignmd.com serves at `/system/<slug>.md`.
enum FreedesignmdFixture {
    static let slug = "azure-workspace"

    static let markdown = """
    ---
    name: Azure Workspace
    slug: azure-workspace
    schema: "freedesignmd/v2"
    description: Calm product workspace with a vivid blue focus ring.
    default_mode: light
    fonts:
      display: "Inter"
      body: "Source Serif 4"
      mono: "JetBrains Mono"
      google_fonts_url: "https://fonts.googleapis.com/css2?family=Inter"
    colors:
      light:
        background: "#ffffff"
        foreground: "#111318"
        card: "#f7f8fa"
        cardForeground: "#111318"
        muted: "#f1f3f5"
        mutedForeground: "#5c6370"
        primary: "#16181d"
        primaryForeground: "#ffffff"
        secondary: "#eef0f3"
        secondaryForeground: "#16181d"
        accent: "#e8f1ff"
        accentForeground: "#0b57d0"
        border: "#e3e6ea"
        ring: "#1e6ef4"
        destructive: "#d93025"
        success: "#188038"
      dark:
        background: "#0e1013"
        foreground: "#e8eaed"
        primary: "#f1f3f4"
        ring: "#8ab4f8"
    type:
      body: { font: body, size: 17, size_mobile: 17, leading: 1.53, weight: 400, tracking: "-0.01em" }
      h1: { font: display, size: 52, leading: 1.1, weight: 600 }
      h2: { font: display, size: 36, leading: 1.2, weight: 600 }
      h3: { font: display, size: 24, leading: 1.3, weight: 600 }
      small: { font: body, size: 14 }
    spacing: [4, 8, 12, 16, 24, 32]
    radius:
      sm: "10px"
      md: "16px"
      lg: "24px"
      full: "9999px"
    shadow:
      light:
        sm: "0 1px 2px rgba(0,0,0,0.04), 0 0 0 1px rgba(0,0,0,0.08)"
        md: "0 4px 12px rgba(0,0,0,0.08)"
      dark:
        sm: "0 1px 2px rgba(0,0,0,0.4)"
    layout: { max_width: 1280, columns: 12, gutter: 24, measure: "60ch" }
    ---

    ## Overview

    A calm workspace.
    """
}

@Suite("design.md flow mappings (#2555)")
struct DesignDocumentFlowMappingTests {
    @Test("one-line flow mappings become nested tokens")
    func reads() {
        let doc = DesignDocumentParser.parse("""
        ---
        type:
          body: { font: body, size: 17, leading: 1.53, tracking: "-0.01em" }  # body text
          h1: {size: 52, note: 'it''s, big'}
        shadow: { light: { sm: "0 1px 2px rgba(0,0,0,0.04), 0 0 0 1px #000" }, dark: { sm: none } }
        chart: { palette: [red, "blue"], label: x, }
        empty: {}
        ---
        """)
        #expect(doc.tokens["type.body.font"] == "body")
        #expect(doc.tokens["type.body.size"] == "17")
        #expect(doc.tokens["type.body.leading"] == "1.53")
        #expect(doc.tokens["type.body.tracking"] == "-0.01em")
        #expect(doc.tokens["type.h1.size"] == "52")
        #expect(doc.tokens["type.h1.note"] == "it's, big")
        #expect(doc.tokens["shadow.light.sm"] == "0 1px 2px rgba(0,0,0,0.04), 0 0 0 1px #000")
        #expect(doc.tokens["shadow.dark.sm"] == "none")
        // A nested sequence holds no tokens, but the rest of its mapping still reads.
        #expect(doc.tokens["chart.label"] == "x")
        #expect(doc.tokens.keys.allSatisfy { !$0.hasPrefix("chart.palette") })
        #expect(doc.warnings.isEmpty)
    }

    @Test("a flow mapping the reader can't be sure of is skipped with a warning")
    func refused() {
        let doc = DesignDocumentParser.parse("""
        ---
        colors:
          primary: "#123456"
        open: { a: 1
        trailing: { a: 1 } extra
        keyless: { a, b }
        deep: { a: { b: { c: { d: { e: 1 } } } } }
        list: [1, 2]
        ---
        """)
        #expect(doc.tokens == ["colors.primary": "#123456"])
        #expect(doc.warnings.count == 5)
    }

    @Test("the editor changes a value inside a flow mapping and keeps the rest of the line")
    func edits() {
        let file = """
        ---
        type:
          body: { font: body, size: 17, leading: 1.53, tracking: "-0.01em" }  # body text
        shadow: { light: { sm: none }, dark: { sm: none } }
        ---
        """
        let sized = DesignDocumentEditor.settingValues(file, ["type.body.size": "18px"])
        #expect(sized.contains("  body: { font: body, size: 18px, leading: 1.53, tracking: \"-0.01em\" }  # body text"))
        let quoted = DesignDocumentEditor.settingValues(file, ["type.body.tracking": "0"])
        #expect(quoted.contains("tracking: \"0\" }"))
        let nested = DesignDocumentEditor.settingValues(file, ["shadow.light.sm": "0 2px 4px #000"])
        #expect(nested.contains("shadow: { light: { sm: \"0 2px 4px #000\" }, dark: { sm: none } }"))
        #expect(DesignDocumentParser.parse(nested).tokens["shadow.light.sm"] == "0 2px 4px #000")
        #expect(DesignDocumentParser.parse(nested).tokens["shadow.dark.sm"] == "none")
    }

    @Test("a missing entry is added inside its flow mapping, never as a repeated key")
    func adds() {
        let file = """
        ---
        type:
          body: { size: 17 }
        description: >
          Calm.
        ---
        """
        let added = DesignDocumentEditor.settingValues(file, ["type.body.weight": "500"])
        #expect(added.contains("  body: { size: 17, weight: 500 }"))
        #expect(added.components(separatedBy: "body:").count == 2)
        // Under a plain scalar there is nowhere to put it, so nothing changes.
        #expect(DesignDocumentEditor.settingValues(file, ["description.short": "x"]) == file)
        // Sync only changes what a file already has.
        #expect(DesignDocumentEditor.settingValues(file, ["type.body.weight": "500"], addingMissing: false) == file)
    }

    @Test("a freedesignmd file keeps its own token names when the site's values change")
    func syncKeepsNames() {
        let synced = DesignDocumentSync.updatingExistingTokens(
            FreedesignmdFixture.markdown, to: ["font-size-body": "18px", "color-surface": "#fafafa"])
        let tokens = DesignDocumentParser.parse(synced).tokens
        #expect(tokens["type.body.size"] == "18px")
        #expect(tokens["colors.light.card"] == "#fafafa")
        #expect(DesignDocumentTokenMapping.map(DesignDocumentParser.parse(synced)).cssVars["font-size-body"] == "18px")
    }
}

@Suite("freedesignmd token mapping (#2555)")
struct FreedesignmdTokenMappingTests {
    @Test("a freedesignmd v2 file fills colours, fonts, sizes, corners, shadows and width")
    func maps() {
        let doc = DesignDocumentParser.parse(FreedesignmdFixture.markdown)
        // Only the flow sequence of spacing steps is outside the reader's subset.
        #expect(doc.warnings.count == 1)
        let mapping = DesignDocumentTokenMapping.map(doc)
        #expect(mapping.cssVars["color-primary"] == "#16181d")
        #expect(mapping.cssVars["color-background"] == "#ffffff")
        #expect(mapping.cssVars["color-surface"] == "#f7f8fa")
        #expect(mapping.cssVars["color-text"] == "#111318")
        #expect(mapping.cssVars["color-text-muted"] == "#5c6370")
        #expect(mapping.cssVars["color-success"] == "#188038")
        #expect(mapping.cssVars["color-danger"] == "#d93025")
        #expect(mapping.cssVars["font-heading"] == "Inter, system-ui, sans-serif")
        #expect(mapping.cssVars["font-body"] == "\"Source Serif 4\", system-ui, sans-serif")
        #expect(mapping.cssVars["font-size-body"] == "17px")
        #expect(mapping.cssVars["line-height-body"] == "1.53")
        #expect(mapping.cssVars["font-size-h1"] == "52px")
        #expect(mapping.cssVars["font-size-h2"] == "36px")
        #expect(mapping.cssVars["font-size-h3"] == "24px")
        #expect(mapping.cssVars["radius-sm"] == "10px")
        #expect(mapping.cssVars["radius-md"] == "16px")
        #expect(mapping.cssVars["radius-lg"] == "24px")
        #expect(mapping.cssVars["shadow-sm"] == "0 1px 2px rgba(0,0,0,0.04), 0 0 0 1px rgba(0,0,0,0.08)")
        #expect(mapping.cssVars["shadow-md"] == "0 4px 12px rgba(0,0,0,0.08)")
        #expect(mapping.cssVars["content-width"] == "1280px")
        #expect(mapping.rejected.isEmpty)
        #expect(mapping.unusedTokens.contains("layout.measure"))
        #expect(mapping.unusedTokens.contains("fonts.mono"))
    }

    @Test("with paired roles the accent is the vivid ring colour, not the pale accent fill")
    func pairedAccent() {
        let mapping = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(FreedesignmdFixture.markdown))
        #expect(mapping.sources["color-accent"] == "colors.light.ring")
        #expect(mapping.cssVars["color-accent"] == "#1e6ef4")
        #expect(mapping.unusedTokens.contains("colors.light.accent"))

        // No ring: the accent's foreground, which is the vivid one in this layout.
        let noRing = DesignDocument(name: nil, description: nil, version: nil, tokens: [
            "colors.primary": "#16181d", "colors.primaryForeground": "#ffffff",
            "colors.accent": "#e8f1ff", "colors.accentForeground": "#0b57d0",
        ], sections: [], warnings: [])
        #expect(DesignDocumentTokenMapping.map(noRing).cssVars["color-accent"] == "#0b57d0")

        // Without paired roles `accent` is the accent, as before.
        let plain = DesignDocument(name: nil, description: nil, version: nil, tokens: [
            "colors.accent": "#f59e0b", "colors.ring": "#1e6ef4",
        ], sections: [], warnings: [])
        #expect(DesignDocumentTokenMapping.map(plain).cssVars["color-accent"] == "#f59e0b")
    }

    @Test("muted text comes from mutedForeground, not the muted fill")
    func mutedForeground() {
        let doc = DesignDocument(name: nil, description: nil, version: nil, tokens: [
            "colors.muted": "#f1f3f5", "colors.mutedForeground": "#5c6370",
        ], sections: [], warnings: [])
        #expect(DesignDocumentTokenMapping.map(doc).cssVars["color-text-muted"] == "#5c6370")
    }
}

@Suite("Theme wizard freedesignmd source (#2555)")
struct ThemeApplyWizardFreedesignmdTests {
    @MainActor
    static func model(_ package: AnglesitePackage) -> ThemeApplyWizardModel {
        let model = ThemeApplyWizardModel(catalog: ThemeCatalog(themes: []), businessType: "bakery", package: package)
        model.source = .freedesignmd
        model.selectedFreedesignmdSlug = FreedesignmdFixture.slug
        return model
    }

    @Test("the system's DESIGN.md drives the tokens, the review and the apply") @MainActor
    func applies() async throws {
        let package = try ThemeApplyWizardDesignFileTests.package()
        let model = Self.model(package)
        #expect(model.effectiveCSSVars.isEmpty)
        model.useFreedesignmdDesign(markdown: FreedesignmdFixture.markdown, slug: FreedesignmdFixture.slug)
        #expect(model.effectiveCSSVars["color-primary"] == "#16181d")
        #expect(model.effectiveCSSVars["font-size-body"] == "17px")
        #expect(model.contrastFindings.isEmpty)
        #expect(model.uncheckedColorSlots.isEmpty)

        model.step = .review
        await model.apply()
        let applied = try #require(try? model.applyResult?.get())
        #expect(applied.writtenFiles.contains("src/styles/global.css"))
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: #16181d;"))
        #expect(css.contains("--color-accent: #1e6ef4;"))
        #expect(css.contains("--font-size-body: 17px;"))
        #expect(css.contains("--content-width: 1280px;"))

        // DESIGN.md is Anglesite's own, naming the system, with the applied tokens.
        let design = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(design.contains("**Azure Workspace** (`/system/azure-workspace`)"))
        #expect(DesignDocumentParser.parse(design).tokens["colors.primary"] == "#16181d")
        let brand = try String(contentsOf: package.sourceURL.appendingPathComponent("docs/brand.md"), encoding: .utf8)
        #expect(brand.contains("Calm product workspace with a vivid blue focus ring."))
    }

    @Test("readability findings and fixes work for a freedesignmd system") @MainActor
    func contrast() async throws {
        let package = try ThemeApplyWizardDesignFileTests.package()
        let model = Self.model(package)
        let pale = FreedesignmdFixture.markdown.replacingOccurrences(of: "primary: \"#16181d\"", with: "primary: \"#a5d8ff\"")
        model.useFreedesignmdDesign(markdown: pale, slug: FreedesignmdFixture.slug)
        #expect(!model.contrastFindings.isEmpty)
        model.fixAllContrast()
        #expect(model.contrastFindings.isEmpty)
        let fixed = try #require(model.effectiveCSSVars["color-primary"])
        #expect(fixed != "#a5d8ff")
        await model.apply()
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: \(fixed);"))
    }

    @Test("choosing another system drops the file read for the first") @MainActor
    func slugChange() throws {
        let model = Self.model(try ThemeApplyWizardDesignFileTests.package())
        model.useFreedesignmdDesign(markdown: FreedesignmdFixture.markdown, slug: FreedesignmdFixture.slug)
        #expect(model.freedesignmdDesign != nil)
        model.selectedFreedesignmdSlug = "other-system"
        #expect(model.freedesignmdDesign == nil)
        #expect(model.effectiveCSSVars.isEmpty)
    }

    @Test("the freedesignmd file is not used for the design-file source") @MainActor
    func sourcesStayApart() throws {
        let model = Self.model(try ThemeApplyWizardDesignFileTests.package())
        model.useFreedesignmdDesign(markdown: FreedesignmdFixture.markdown, slug: FreedesignmdFixture.slug)
        model.source = .designFile
        #expect(model.effectiveCSSVars.isEmpty)
        model.source = .freedesignmd
        #expect(model.effectiveCSSVars["color-primary"] == "#16181d")
    }
}
