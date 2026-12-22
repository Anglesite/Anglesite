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

    @Test("an edit inside a flow mapping changes only its own line (golden)")
    func editGolden() {
        let file = """
        ---
        name: Azure Workspace
        type:
          body: { font: body, size: 17, leading: 1.53, tracking: "-0.01em" }  # body text
          h1: { font: display, size: 52, size_mobile: 40 }
        shadow: { light: { sm: none }, dark: { sm: none } }
        ---

        ## Overview

        Calm.
        """
        let edited = DesignDocumentEditor.settingValues(
            file, ["type.body.size": "18px", "shadow.dark.sm": "0 1px 2px #000", "type.h1.weight": "600"])
        #expect(edited == """
        ---
        name: Azure Workspace
        type:
          body: { font: body, size: 18px, leading: 1.53, tracking: "-0.01em" }  # body text
          h1: { font: display, size: 52, size_mobile: 40, weight: 600 }
        shadow: { light: { sm: none }, dark: { sm: "0 1px 2px #000" } }
        ---

        ## Overview

        Calm.
        """)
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

@Suite("freedesignmd catalog list from llms.txt (#2555)")
struct FreedesignmdLLMsTxtTests {
    /// Abridged from `https://freedesignmd.com/llms.txt` as served on 2026-12-22: the section
    /// heading, its intro, the first five system lines (descriptions cut short) and one line from
    /// each of two other sections, which link to components and landing pages, not systems.
    static let llmsText = """
    # freedesignmd.com

    ## React components (116)

    ### Liquid Glass

    - [Liquid Glass](https://freedesignmd.com/components/liquid-glass): Frosted glass panels.

    ## Landing page templates (12)

    - [Vault](https://freedesignmd.com/landingpage/vault-fintech): A fintech landing page.

    ## Design system examples (31)

    Free, open source design system templates. Each one is a single DESIGN.md file.

    - [Minimalistic](https://freedesignmd.com/system/minimalistic.md): Apple-like minimal design system for landing pages and product UI: monochrome ch…
    - [Acid Chrome](https://freedesignmd.com/system/acid-chrome.md): Y2K acid-green chrome on black: Syne ExtraBold in caps, pill buttons with a band…
    - [Liquid Metal](https://freedesignmd.com/system/liquid-metal.md): Mirror-chrome gradients on graphite: wide Unbounded headlines, specular highligh…
    - [Linear Orbit](https://freedesignmd.com/system/linear-orbit.md): Dark, hairline product workspace: near-black canvas, Inter Tight with tight trac…
    - [Magazine Bold](https://freedesignmd.com/system/magazine-bold.md): Loud tabloid grotesque with a hot red accent: Anton headlines in caps, Archivo t…

    ## Optional
    """

    @Test("each system line gives a name, a slug and a description; other links are skipped")
    func parses() {
        let systems = FreedesignmdCatalog.parseSystemList(llmsText: Self.llmsText)
        #expect(systems.map(\.slug) == ["minimalistic", "acid-chrome", "liquid-metal", "linear-orbit", "magazine-bold"])
        #expect(systems[1].name == "Acid Chrome")
        #expect(systems[1].summary == "Y2K acid-green chrome on black: Syne ExtraBold in caps, pill buttons with a band…")
        #expect(systems.allSatisfy { FreedesignmdCatalog.markdownURL(slug: $0.slug) != nil })
    }

    @Test("CRLF line ends, a missing description, a bad slug and a repeat")
    func edgeCases() {
        let text = [
            "- [Null Grid](https://freedesignmd.com/system/null-grid.md)",
            "- [Bad](https://freedesignmd.com/system/Bad_Slug.md): no",
            "- [Escape](https://freedesignmd.com/system/..%2Fadmin.md): no",
            "- [Null Grid again](https://freedesignmd.com/system/null-grid.md): repeat",
            "- [Iris Pay](https://freedesignmd.com/system/iris-pay.md):   Payments UI.  ",
            "",
        ].joined(separator: "\r\n")
        let systems = FreedesignmdCatalog.parseSystemList(llmsText: text)
        #expect(systems == [
            FreedesignmdSystem(slug: "null-grid", name: "Null Grid"),
            FreedesignmdSystem(slug: "iris-pay", name: "Iris Pay", summary: "Payments UI."),
        ])
        #expect(FreedesignmdCatalog.parseSystemList(llmsText: "<html>no systems</html>").isEmpty)
    }
}

@Suite("freedesignmd accent and heading sizes (#2555)")
struct FreedesignmdAccentAndSizeTests {
    @Test("OKLCH chroma: vivid accents are high, pale fills and greys are low")
    func chroma() throws {
        // Reference values from the OKLab definition (Ottosson), to 3 decimals.
        let expected: [String: Double] = [
            "#ccf24d": 0.190, "#ff7ab8": 0.174, "#ffe500": 0.191, "#ffd23f": 0.162, "#d9f56a": 0.167,
            "#e8f1ff": 0.021, "#0e0d0c": 0.003, "#1b1e24": 0.012, "#1e6ef4": 0.215,
            "#ffffff": 0, "#000000": 0, "#808080": 0,
        ]
        for (hex, value) in expected {
            let chroma = try #require(DesignDocumentTokenMapping.oklchChroma(hex))
            #expect(abs(chroma - value) < 0.002, "\(hex): \(chroma)")
        }
        #expect(DesignDocumentTokenMapping.oklchChroma("#fff") == DesignDocumentTokenMapping.oklchChroma("#ffffff"))
        #expect(DesignDocumentTokenMapping.oklchChroma("oklch(0.8 0.2 120)") == nil)
        #expect(DesignDocumentTokenMapping.oklchChroma("red") == nil)
    }

    static func pairedAccent(accent: String?, ring: String?, primary: String = "#0a1a3f",
                             accentForeground: String? = "#111111") -> String? {
        var tokens = ["colors.light.primary": primary, "colors.light.primaryForeground": "#ffffff"]
        if let accent { tokens["colors.light.accent"] = accent }
        if let ring { tokens["colors.light.ring"] = ring }
        if let accentForeground { tokens["colors.light.accentForeground"] = accentForeground }
        let doc = DesignDocument(name: nil, description: nil, version: nil, tokens: tokens, sections: [], warnings: [])
        return DesignDocumentTokenMapping.map(doc).cssVars["color-accent"]
    }

    @Test("a vivid accent is kept; a pale one gives way to the ring")
    func vividAccent() {
        // The five systems whose vivid accent was dropped before: each keeps it.
        #expect(Self.pairedAccent(accent: "#ccf24d", ring: "#0a1a3f") == "#ccf24d") // stadium-bank
        #expect(Self.pairedAccent(accent: "#ff7ab8", ring: "#1b1e24") == "#ff7ab8") // risograph-press
        #expect(Self.pairedAccent(accent: "#ffe500", ring: "#e10600") == "#ffe500") // magazine-bold
        #expect(Self.pairedAccent(accent: "#ffd23f", ring: "#0a1a3f") == "#ffd23f") // neo-memphis
        #expect(Self.pairedAccent(accent: "#d9f56a", ring: "#d9f56a") == "#d9f56a") // acid-chrome
        // A pale fill still gives way to a ring of its own colour.
        #expect(Self.pairedAccent(accent: "#e8f1ff", ring: "#1e6ef4") == "#1e6ef4")
        // An accent that can't be measured keeps today's order: the ring first.
        #expect(Self.pairedAccent(accent: "oklch(0.9 0.25 120)", ring: "#1e6ef4") == "#1e6ef4")
    }

    @Test("a ring that is just the primary colour is skipped for accentForeground")
    func ringSameAsPrimary() {
        #expect(Self.pairedAccent(accent: "#e8f1ff", ring: "#0A1A3F", primary: "#0a1a3f",
                                  accentForeground: "#0b57d0") == "#0b57d0")
        // No accentForeground either: the pale accent is the last choice left, as before.
        #expect(Self.pairedAccent(accent: "#e8f1ff", ring: "#0a1a3f", accentForeground: nil) == "#e8f1ff")
    }

    static let headings = """
    ---
    type:
      body: { size: 17, size_mobile: 16 }
      h1: { size: 64, size_mobile: 44 }
      h2: { size: 40, size_mobile: 40 }
      h3: { size: 24 }
    ---
    """

    @Test("a heading's phone size and desktop size become one fluid size")
    func fluidHeadings() {
        let mapping = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(Self.headings))
        #expect(mapping.cssVars["font-size-h1"] == "clamp(44px, 35.71px + 2.21vw, 64px)")
        // The same size on both: nothing to scale. No phone size: the desktop one.
        #expect(mapping.cssVars["font-size-h2"] == "40px")
        #expect(mapping.cssVars["font-size-h3"] == "24px")
        // Body text keeps one size; only headings scale.
        #expect(mapping.cssVars["font-size-body"] == "17px")
        #expect(!mapping.unusedTokens.contains("type.h1.size_mobile"))
        #expect(!mapping.unusedTokens.contains("type.h2.size_mobile"))
        #expect(mapping.unusedTokens.contains("type.body.size_mobile"))
        #expect(mapping.rejected.isEmpty)
    }

    @Test("the fluid size meets both ends of the range")
    func fluidEnds() throws {
        let value = try #require(DesignDocumentTokenMapping.fluidSize(mobile: "60px", desktop: "88px"))
        #expect(value == "clamp(60px, 48.4px + 3.09vw, 88px)")
        #expect(DesignDocumentTokenMapping.fluidSize(mobile: "2rem", desktop: "64px") == nil)
        #expect(DesignDocumentTokenMapping.fluidSize(mobile: "64px", desktop: "44px") == nil)
        // A small phone size against a large desktop one gives a negative intercept.
        let steep = try #require(DesignDocumentTokenMapping.fluidSize(mobile: "10px", desktop: "100px"))
        #expect(steep == "clamp(10px, 9.94vw - 27.29px, 100px)")
        #expect(DesignDocumentTokenMapping.checked(steep, as: .size) == steep)
    }

    @Test("only the fluid shape passes the size check")
    func fluidCheck() {
        for good in ["clamp(44px, 35.71px + 2.21vw, 64px)", "clamp(2rem, 1.5rem + 2vw, 3rem)",
                     "clamp(10px, 2vw - 1px, 100px)"] {
            #expect(DesignDocumentTokenMapping.checked(good, as: .size) == good, "\(good)")
        }
        for bad in ["clamp(44px, 35.71px + 2.21vw)", "clamp(44px, url(x), 64px)", "clamp(44px, 35px * 2vw, 64px)",
                    "clamp(-4px, 1px + 2vw, 64px)", "clamp(44px, 35px + 2vh, 64px)", "min(44px, 64px)",
                    "clamp(44px, var(--x) + 2vw, 64px)", "clamp(44px, calc(1px + 2vw), 64px)"] {
            #expect(DesignDocumentTokenMapping.checked(bad, as: .size) == nil, "\(bad)")
        }
    }

    @Test("a fluid size survives the generated DESIGN.md and a settings sync")
    func fluidRoundTrip() {
        let fluid = "clamp(44px, 35.71px + 2.21vw, 64px)"
        let generated = DesignContextDocument.render(
            axes: nil, cssVars: ["font-size-h1": fluid, "font-size-body": "17px"], brandVoicePreamble: nil,
            freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        #expect(DesignDocumentTokenMapping.map(DesignDocumentParser.parse(generated)).cssVars["font-size-h1"] == fluid)
        #expect(DesignDocumentSync.matches(generated, cssVars: ["font-size-h1": fluid, "font-size-body": "17px"]))

        // A settings save that changes the body size leaves the heading's two sizes as written.
        let site = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(Self.headings)).cssVars
        let synced = DesignDocumentSync.updatingExistingTokens(
            Self.headings, to: site.merging(["font-size-body": "18px"]) { _, new in new })
        #expect(synced == Self.headings.replacingOccurrences(
            of: "body: { size: 17, size_mobile: 16 }", with: "body: { size: 18px, size_mobile: 16 }"))
    }

    @Test("a system made for dark mode is flagged on the review step") @MainActor
    func darkDefaultMode() throws {
        let model = ThemeApplyWizardFreedesignmdTests.model(try ThemeApplyWizardDesignFileTests.package())
        model.useFreedesignmdDesign(markdown: FreedesignmdFixture.markdown, slug: FreedesignmdFixture.slug)
        #expect(!model.importedDesignPrefersDarkMode)
        let dark = FreedesignmdFixture.markdown.replacingOccurrences(of: "default_mode: light", with: "default_mode: dark")
        model.useFreedesignmdDesign(markdown: dark, slug: FreedesignmdFixture.slug)
        #expect(model.importedDesignPrefersDarkMode)
    }
}
