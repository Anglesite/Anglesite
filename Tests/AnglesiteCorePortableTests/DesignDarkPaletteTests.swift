// Dark-mode colours from DESIGN.md (#2555): `colors.dark.*` maps to `dark-` keys, which
// DesignApplyService writes into the stylesheet's `@media (prefers-color-scheme: dark)` block,
// and which a generated DESIGN.md writes back. Portable target.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("Dark-mode colours from DESIGN.md (#2555)")
struct DesignDarkPaletteTests {
    /// A template-shaped stylesheet with a dark palette block.
    static let css = """
    :root {
      --color-primary: #2563eb;
      --color-background: #ffffff;
      --color-text: #1e293b;
      --color-link: var(--color-primary);
    }

    /* Dark palette; text links read --color-link-dark. */
    @media (prefers-color-scheme: dark) {
      :root {
        --color-primary: #60a5fa;
        --color-background: #0f172a;
        --color-text: #e2e8f0;
        --color-link-dark: #60a5fa;
        --color-link: var(--color-link-dark);
      }
    }
    """

    static let darkFile = """
    ---
    colors:
      light:
        primary: "#16181d"
        background: "#ffffff"
        text: "#111318"
      dark:
        primary: "#f1f3f4"
        background: "#0e1013"
        text: "#e8eaed"
    ---
    """

    /// A throwaway package whose `global.css` is `css`.
    static func package(css: String = Self.css) throws -> AnglesitePackage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let package = AnglesitePackage(url: root.appendingPathComponent("Dark.anglesite", isDirectory: true))
        let styles = package.sourceURL.appendingPathComponent("src/styles", isDirectory: true)
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try css.write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        return package
    }

    // MARK: - Mapping

    @Test("colors.dark fills the dark palette, and the dark primary becomes the dark link colour")
    func maps() {
        let mapping = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(FreedesignmdFixture.markdown))
        #expect(mapping.cssVars["dark-color-background"] == "#0e1013")
        #expect(mapping.cssVars["dark-color-text"] == "#e8eaed")
        #expect(mapping.cssVars["dark-color-primary"] == "#f1f3f4")
        // Paired roles: the dark accent is the dark ring colour, as in the light palette.
        #expect(mapping.cssVars["dark-color-accent"] == "#8ab4f8")
        #expect(mapping.cssVars["dark-color-surface"] == nil)
        #expect(mapping.cssVars["color-link-dark"] == "#f1f3f4")
        #expect(mapping.sources["color-link-dark"] == nil)
        #expect(!mapping.unusedTokens.contains { $0.hasPrefix("colors.dark.") })
        // The light palette is unchanged by the dark one.
        #expect(mapping.cssVars["color-background"] == "#ffffff")
    }

    @Test("an explicit dark link colour wins over the dark primary")
    func explicitLink() {
        let mapping = DesignDocumentTokenMapping.map(DesignDocument(name: nil, description: nil, version: nil, tokens: [
            "colors.dark.primary": "#f1f3f4", "colors.dark.link": "#8ab4f8",
        ], sections: [], warnings: []))
        #expect(mapping.cssVars["color-link-dark"] == "#8ab4f8")
        #expect(mapping.sources["color-link-dark"] == "colors.dark.link")
    }

    @Test("a file with no dark colours sets nothing for dark mode")
    func noDarkColours() {
        let mapping = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(ThemeApplyWizardDesignFileTests.kunuStyle))
        #expect(!mapping.cssVars.keys.contains { DesignApplyService.isDarkPaletteKey($0) })
    }

    @Test("a dark palette that names only surface keeps the site's own dark card colour")
    func darkSurfaceOnly() {
        let mapping = DesignDocumentTokenMapping.map(DesignDocument(name: nil, description: nil, version: nil, tokens: [
            "colors.dark.surface": "#101010",
        ], sections: [], warnings: []))
        #expect(mapping.cssVars["dark-color-background"] == "#101010")
        #expect(mapping.cssVars["dark-color-surface"] == nil)
    }

    // MARK: - Writing global.css

    @Test("dark keys go into the dark block; the light block and the link line stay as they are")
    func upsertsIntoTheDarkBlock() throws {
        let updated = try #require(DesignApplyService.upsertRootVars([
            "color-primary": "#16181d",
            "dark-color-primary": "#f1f3f4",
            "dark-color-background": "#0e1013",
            "dark-color-surface": "#16191d",
            "color-link-dark": "#f1f3f4",
            "dark-color-link": "#ff0000",
        ], in: Self.css))
        #expect(updated.hasPrefix("""
        :root {
          --color-primary: #16181d;
          --color-background: #ffffff;
          --color-text: #1e293b;
          --color-link: var(--color-primary);
        }
        """))
        #expect(updated.hasSuffix("""
        @media (prefers-color-scheme: dark) {
          :root {
            --color-primary: #f1f3f4;
            --color-background: #0e1013;
            --color-text: #e2e8f0;
            --color-link-dark: #f1f3f4;
            --color-link: var(--color-link-dark);
            --color-surface: #16191d;
          }
        }
        """))
        #expect(!updated.contains("#ff0000"))
        #expect(!updated.contains("--dark-"))
    }

    @Test("dark keys are dropped when the stylesheet has no dark block")
    func dropsWithoutADarkBlock() throws {
        let css = ":root {\n  --color-primary: #2563eb;\n}\n"
        let updated = try #require(DesignApplyService.upsertRootVars(
            ["color-primary": "#16181d", "dark-color-background": "#0e1013", "color-link-dark": "#f1f3f4"], in: css))
        #expect(updated == ":root {\n  --color-primary: #16181d;\n}\n")
    }

    @Test("darkRootVars reads the dark block, siteVars adds it under dark- keys")
    func readsTheDarkBlock() {
        #expect(DesignApplyService.darkRootVars(in: Self.css) == [
            "color-primary": "#60a5fa", "color-background": "#0f172a", "color-text": "#e2e8f0",
            "color-link-dark": "#60a5fa", "color-link": "var(--color-link-dark)",
        ])
        #expect(DesignApplyService.darkRootVars(in: ":root { --color-primary: #000; }").isEmpty)
        let site = DesignApplyService.siteVars(in: Self.css)
        #expect(site["color-primary"] == "#2563eb")
        #expect(site["dark-color-primary"] == "#60a5fa")
        #expect(site["dark-color-background"] == "#0f172a")
        #expect(site["color-link-dark"] == "#60a5fa")
        #expect(site["dark-color-link"] == nil)
        #expect(site["dark-color-link-dark"] == nil)
    }

    // MARK: - DESIGN.md

    static let darkVars = [
        "color-primary": "#16181d", "color-background": "#ffffff",
        "dark-color-primary": "#f1f3f4", "dark-color-background": "#0e1013", "dark-color-text": "#e8eaed",
        "color-link-dark": "#8ab4f8",
    ]

    @Test("a generated DESIGN.md writes the dark palette under colors.dark and reads it back")
    func roundTrip() {
        let md = DesignContextDocument.render(
            axes: nil, cssVars: Self.darkVars, brandVoicePreamble: nil, freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        let doc = DesignDocumentParser.parse(md)
        #expect(doc.warnings.isEmpty)
        // One `colors` group, with `dark` inside it.
        #expect(md.components(separatedBy: "\ncolors:").count == 2)
        #expect(doc.tokens["colors.dark.background"] == "#0e1013")
        #expect(doc.tokens["colors.dark.link"] == "#8ab4f8")
        #expect(md.contains("under `colors.dark`"))
        let mapping = DesignDocumentTokenMapping.map(doc)
        for (key, value) in Self.darkVars {
            #expect(mapping.cssVars[key] == value, "\(key)")
        }
        #expect(mapping.unusedTokens.isEmpty)
    }

    @Test("dark colours are compared only when the stylesheet has a dark palette")
    func matches() {
        let md = DesignContextDocument.render(
            axes: nil, cssVars: Self.darkVars, brandVoicePreamble: nil, freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        #expect(DesignDocumentSync.matches(md, cssVars: Self.darkVars))
        #expect(!DesignDocumentSync.matches(md, cssVars: Self.darkVars.merging(["dark-color-background": "#000000"]) { _, new in new }))
        #expect(DesignDocumentSync.matches(md, cssVars: Self.darkVars.filter { !DesignApplyService.isDarkPaletteKey($0.key) }))
    }

    @Test("a design file keeps its own dark token names, and new dark values go under colors.dark")
    func syncsDarkTokens() {
        let synced = DesignDocumentSync.updatingExistingTokens(
            FreedesignmdFixture.markdown, to: ["dark-color-background": "#000000"])
        #expect(DesignDocumentParser.parse(synced).tokens["colors.dark.background"] == "#000000")
        // The file keeps its light colours under `colors.light`, but a dark value is never put there.
        let values = DesignDocumentSync.values(for: ["dark-color-surface": "#16191d"], in: FreedesignmdFixture.markdown)
        #expect(values == ["colors.dark.surface": "#16191d"])
    }

    // MARK: - Theme wizard

    @Test("importing a file with dark colours writes the dark block and leaves the file as it is") @MainActor
    func appliesThroughTheWizard() async throws {
        let package = try Self.package()
        let model = ThemeApplyWizardDesignFileTests.model(package)
        await model.advance()
        model.loadDesignFile(markdown: Self.darkFile, fileName: "DESIGN.md")
        #expect(model.darkContrastFindings.isEmpty)
        await model.advance()
        await model.apply()
        let applied = try #require(try? model.applyResult?.get())
        #expect(applied.writtenFiles.contains("src/styles/global.css"))

        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        let light = DesignApplyService.rootVars(in: css)
        let dark = DesignApplyService.darkRootVars(in: css)
        #expect(light["color-primary"] == "#16181d")
        #expect(light["color-background"] == "#ffffff")
        #expect(light["color-text"] == "#111318")
        #expect(dark["color-primary"] == "#f1f3f4")
        #expect(dark["color-background"] == "#0e1013")
        #expect(dark["color-text"] == "#e8eaed")
        #expect(dark["color-link-dark"] == "#f1f3f4")
        #expect(dark["color-link"] == "var(--color-link-dark)")

        let written = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(written == Self.darkFile)

        // global.css now says what the file says, dark palette included, so it isn't offered again.
        let again = ThemeApplyWizardDesignFileTests.model(package)
        await again.advance()
        #expect(again.designFile == nil)
    }

    @Test("dark-mode readability is checked against the site's own dark palette, and Fix All fixes it") @MainActor
    func darkContrast() throws {
        let package = try Self.package()
        let model = ThemeApplyWizardDesignFileTests.model(package)
        model.loadDesignFile(markdown: """
        ---
        colors:
          background: "#ffffff"
          text: "#111111"
          dark:
            background: "#0e1013"
            text: "#1a1c20"
        ---
        """, fileName: "dim.md")
        #expect(model.contrastFindings.isEmpty)
        #expect(model.darkContrastFindings.map(\.pair.place) == [.bodyText])
        model.fixAllContrast()
        #expect(model.darkContrastFindings.isEmpty)
        let fixed = try #require(model.tokenOverrides["dark-color-text"])
        #expect(fixed != "#1a1c20")
        #expect(model.effectiveCSSVars["dark-color-text"] == fixed)
        // The light palette had nothing to fix.
        #expect(model.tokenOverrides.keys.allSatisfy { DesignApplyService.isDarkPaletteKey($0) })
    }

    @Test("a design with no dark colours has no dark findings, whatever the site's dark palette") @MainActor
    func noDarkFindingsWithoutDarkColours() throws {
        let package = try Self.package(css: Self.css.replacingOccurrences(of: "--color-text: #e2e8f0;", with: "--color-text: #111111;"))
        let model = ThemeApplyWizardDesignFileTests.model(package)
        model.loadDesignFile(markdown: ThemeApplyWizardDesignFileTests.kunuStyle, fileName: "DESIGN.md")
        #expect(model.darkContrastFindings.isEmpty)
    }

    // MARK: - Review fixes (#2613)

    @Test("the template dark palette list matches the template's global.css")
    func templateDarkPaletteMatchesTheTemplate() throws {
        var dark = DesignApplyService.darkRootVars(in: try DesignSizeTokensTests.templateCSS())
        #expect(dark.removeValue(forKey: "color-link") == "var(--color-link-dark)")
        #expect(dark == DesignApplyService.templateDarkPalette)
    }

    /// `css` with the template's own dark colours, as a new site has them.
    static let templateDarkCSS = DesignDarkPaletteTests.css.replacingOccurrences(of: """
        --color-link: var(--color-link-dark);
      }
    """, with: """
        --color-link: var(--color-link-dark);
        --color-accent: #fbbf24;
        --color-surface: #1e293b;
        --color-text-muted: #94a3b8;
        --color-success: #4ade80;
        --color-danger: #f87171;
      }
    """)

    @Test("a built-in theme after a dark design file puts the template's dark colours back") @MainActor
    func themeAfterDarkDesign() async throws {
        let package = try Self.package(css: Self.templateDarkCSS)
        let cssURL = package.sourceURL.appendingPathComponent("src/styles/global.css")
        let fileModel = ThemeApplyWizardDesignFileTests.model(package)
        await fileModel.advance()
        fileModel.loadDesignFile(markdown: Self.darkFile, fileName: "DESIGN.md")
        await fileModel.advance()
        await fileModel.apply()
        #expect((try? fileModel.applyResult?.get()) != nil)
        #expect(DesignApplyService.darkRootVars(in: try String(contentsOf: cssURL, encoding: .utf8))["color-background"] == "#0e1013")

        let theme = Theme(id: "warm", name: "Warm", blurb: "cozy", swatch: [], cssVars: [
            "color-primary": "#9a3412", "color-background": "#fffbeb", "color-link-dark": "#fdba74",
        ])
        let themeModel = ThemeApplyWizardModel(catalog: ThemeCatalog(themes: [theme]), businessType: "bakery", package: package)
        themeModel.source = .builtIn
        themeModel.selectedBuiltInID = "warm"
        themeModel.step = .review
        await themeModel.apply()
        #expect((try? themeModel.applyResult?.get()) != nil)

        let css = try String(contentsOf: cssURL, encoding: .utf8)
        var expected = DesignApplyService.templateDarkPalette
        expected["color-link-dark"] = "#fdba74" // the theme's own dark link colour is kept
        expected["color-link"] = "var(--color-link-dark)"
        #expect(DesignApplyService.darkRootVars(in: css) == expected)
        #expect(DesignApplyService.rootVars(in: css)["color-primary"] == "#9a3412")
        // The design file stays the site's DESIGN.md, with its dark values in step with the site.
        let design = DesignDocumentParser.parse(
            try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8))
        #expect(design.tokens["colors.dark.background"] == "#0f172a")
        #expect(design.tokens["colors.dark.primary"] == "#60a5fa")
    }

    @Test("a Design Settings save leaves the dark block alone") @MainActor
    func settingsKeepDarkBlock() throws {
        let package = try Self.package(css: DesignSettingsModelTests.css + """


        @media (prefers-color-scheme: dark) {
          :root {
            --color-primary: #f1f3f4;
            --color-background: #0e1013;
            --color-link-dark: #f1f3f4;
            --color-link: var(--color-link-dark);
          }
        }

        """)
        let cssURL = package.sourceURL.appendingPathComponent("src/styles/global.css")
        let before = DesignApplyService.darkRootVars(in: try String(contentsOf: cssURL, encoding: .utf8))
        let model = DesignSettingsModel(package: package)
        model.colors[0].value = "#14532d"
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let css = try String(contentsOf: cssURL, encoding: .utf8)
        #expect(DesignApplyService.rootVars(in: css)["color-primary"] == "#14532d")
        #expect(DesignApplyService.darkRootVars(in: css) == before)
    }

    @Test("whole-design vars restore only a base-template dark block, and only what differs")
    func wholeDesignVars() throws {
        let changed = Self.templateDarkCSS
            .replacingOccurrences(of: "--color-background: #0f172a;", with: "--color-background: #0e1013;")
        let site = try Self.package(css: changed)
        let vars = DesignApplyService.wholeDesignVars(["color-primary": "#9a3412"], sourceDirectory: site.sourceURL)
        #expect(vars == ["color-primary": "#9a3412", "dark-color-background": "#0f172a"])
        // A design with dark colours of its own layers them over the site's, as before.
        let dark = ["color-primary": "#9a3412", "dark-color-text": "#eeeeee"]
        #expect(DesignApplyService.wholeDesignVars(dark, sourceDirectory: site.sourceURL) == dark)
        // Nothing to apply: nothing changes.
        #expect(DesignApplyService.wholeDesignVars([:], sourceDirectory: site.sourceURL).isEmpty)
        // A pack's dark block (no `--color-link: var(--color-link-dark)` line) is the pack's own.
        let pack = try Self.package(css: changed.replacingOccurrences(of: "    --color-link: var(--color-link-dark);\n", with: ""))
        #expect(DesignApplyService.wholeDesignVars(["color-primary": "#9a3412"], sourceDirectory: pack.sourceURL)
            == ["color-primary": "#9a3412"])
    }

    @Test("a regenerated DESIGN.md describes dark colours the site has that aren't the template's")
    func designContextVarsDescribeTheDarkPalette() throws {
        let site = try Self.package(css: Self.templateDarkCSS
            .replacingOccurrences(of: "--color-background: #0f172a;", with: "--color-background: #0e1013;"))
        let vars = DesignApplyService.designContextVars(["color-primary": "#9a3412"], sourceDirectory: site.sourceURL)
        #expect(vars["dark-color-background"] == "#0e1013")
        // The template's own dark colours are not written into DESIGN.md.
        #expect(vars["dark-color-text"] == nil)
        #expect(vars["color-link-dark"] == nil)
        // The apply's own values win.
        let own = DesignApplyService.designContextVars(
            ["dark-color-background": "#000000"], sourceDirectory: site.sourceURL)
        #expect(own["dark-color-background"] == "#000000")
    }

    @Test("dark links are checked on the dark background, and Fix All fixes them") @MainActor
    func darkLinksBackgroundOnly() throws {
        let model = ThemeApplyWizardDesignFileTests.model(try Self.package())
        model.loadDesignFile(markdown: """
        ---
        colors:
          dark:
            background: "#334155"
        ---
        """, fileName: "slate.md")
        #expect(model.contrastFindings.isEmpty)
        let findings = model.darkContrastFindings
        // The site's #60a5fa dark link and primary are 4.07:1 on #334155.
        let links = try #require(findings.first { $0.pair.place == .links })
        #expect(links.pair.foregroundToken == "color-link-dark")
        #expect(findings.contains { $0.pair.place == .buttonLabels && $0.pair.backgroundToken == "color-primary" })

        model.fixAllContrast()
        #expect(model.darkContrastFindings.isEmpty)
        let link = try #require(model.tokenOverrides["color-link-dark"])
        #expect(WCAGContrast.contrastRatio(link, "#334155") >= 4.5)
        #expect(model.effectiveCSSVars["color-link-dark"] == link)
        #expect(model.tokenOverrides["dark-color-link-dark"] == nil)
    }

    @Test("an unreadable dark link colour is flagged even when the dark primary reads well") @MainActor
    func unreadableDarkLink() throws {
        let model = ThemeApplyWizardDesignFileTests.model(try Self.package())
        model.loadDesignFile(markdown: """
        ---
        colors:
          dark:
            primary: "#f1f3f4"
            link: "#1e293b"
        ---
        """, fileName: "link.md")
        #expect(model.darkContrastFindings.contains {
            $0.pair.place == .links && $0.pair.foregroundToken == "color-link-dark" && $0.foreground == "#1e293b"
        })
        #expect(!model.darkContrastFindings.contains { $0.pair.place == .buttonLabels })
    }

    @Test("dark colours the check can't read are listed as unchecked") @MainActor
    func uncheckedDarkColours() throws {
        let model = ThemeApplyWizardDesignFileTests.model(try Self.package())
        model.loadDesignFile(markdown: """
        ---
        colors:
          background: "#ffffff"
          text: "#111111"
          dark:
            background: "oklch(0.2 0.02 260)"
            text: "rgb(230 230 230)"
        ---
        """, fileName: "oklch.md")
        #expect(model.darkContrastFindings.isEmpty)
        #expect(model.uncheckedColorSlots == ["dark-color-background", "dark-color-text"])
    }
}
