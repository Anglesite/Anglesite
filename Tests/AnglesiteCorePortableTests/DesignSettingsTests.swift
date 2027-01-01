// The design settings pane's model (#2555); the editor it writes through has its own golden
// tests in DesignDocumentEditorTests. Portable target, so these run on the Linux CI leg too.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("DesignSettingsModel (#2555)")
struct DesignSettingsModelTests {
    static let css = """
    :root {
      --color-primary: #2563eb;
      --color-accent: #f59e0b;
      --color-background: #ffffff;
      --color-surface: #f8fafc;
      --color-text: #1e293b;
      --color-text-muted: #64748b;
      /* Links follow the primary
         colour; the dark block overrides them. */
      --color-link: var(--color-primary);
      --font-heading: system-ui, -apple-system, sans-serif;
      --font-body: system-ui, -apple-system, sans-serif;
      --radius-sm: 0.25rem;
      --radius-md: 0.5rem;
      --radius-lg: 1rem;
    }
    """

    /// `css` with the values `DesignDocumentEditorTests.imported` holds, as an import leaves it.
    static let importedCSS = css
        .replacingOccurrences(of: "--color-primary: #2563eb;", with: "--color-primary: #9a3412;")
        .replacingOccurrences(of: "--font-body: system-ui, -apple-system, sans-serif;", with: "--font-body: Inter, system-ui, sans-serif;")
        .replacingOccurrences(of: "--radius-md: 0.5rem;", with: "--radius-md: 12px;")

    static func package(designMD: String?, css: String = css) throws -> AnglesitePackage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let package = AnglesitePackage(url: root.appendingPathComponent("Bakery.anglesite", isDirectory: true))
        let styles = package.sourceURL.appendingPathComponent("src/styles", isDirectory: true)
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try css.write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        if let designMD {
            try designMD.write(to: package.sourceURL.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        }
        return package
    }

    @Test("opens on global.css when the site has no DESIGN.md") @MainActor
    func opensOnCSS() throws {
        let model = DesignSettingsModel(package: try Self.package(designMD: nil))
        #expect(model.colors.first?.value == "#2563eb")
        #expect(model.colors.map(\.token) == DesignSettingsModel.colorTokens)
        #expect(model.headingFont == "system-ui, -apple-system, sans-serif")
        #expect(model.corners == .rounded)
        #expect(!model.hasChanges)
        #expect(model.colorWarnings.isEmpty)
    }

    @Test("an export of the tokens has the changes that are not saved yet") @MainActor
    func exportsTokens() throws {
        let package = try Self.package(designMD: nil)
        let model = DesignSettingsModel(package: package)
        model.colors[0].value = "#14532d"
        let text = String(decoding: try model.tokensExport().data, as: UTF8.self)
        #expect(text.contains("#14532d") && !text.contains("#2563eb"))
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: #2563eb;"))
    }

    @Test("an import of tokens fills the form, and a save writes also what the form can't show") @MainActor
    func importsTokens() throws {
        let package = try Self.package(designMD: nil, css: Self.css.replacing("--radius-sm", with: "--font-size-h1: 2em;\n  --radius-sm"))
        let model = DesignSettingsModel(package: package)
        let file = try DesignTokensImport(data: Data(#"""
            {"color": {"$type": "color", "primary": {"$value": "#14532d"}},
             "radius": {"$type": "dimension", "sm": {"$value": "3px"}},
             "font-size": {"$type": "dimension", "h1": {"$value": "48px"}}, "motion": {"$type": "duration", "a": {"$value": "1s"}}}
            """#.utf8))
        let found = model.changes(from: file)
        #expect(found.changes.map(\.token) == ["color-primary", "font-size-h1", "radius-sm"])
        #expect(!model.hasChanges)
        model.use(found.changes)
        #expect(model.colors[0].value == "#14532d")
        #expect(model.corners == .custom && model.offersCustomCorners)
        #expect(model.changes(from: file).changes.isEmpty)
        model.save()
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: #14532d;") && css.contains("--font-size-h1: 48px;") && css.contains("--radius-sm: 3px;"))
    }

    @Test("a first save writes the colour to global.css and a whole DESIGN.md that is the owner's") @MainActor
    func firstSave() throws {
        let package = try Self.package(designMD: nil)
        let model = DesignSettingsModel(package: package)
        model.colors[0].value = "#14532d"
        model.corners = .pill
        model.alwaysRules = "Use the accent once per page.\n\n"
        #expect(model.hasChanges)
        model.save()
        let applied = try #require(try? model.saveResult?.get())
        #expect(applied.writtenFiles.contains("DESIGN.md"))
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: #14532d;"))
        #expect(css.contains("--radius-lg: 9999px;"))
        #expect(css.contains("--color-accent: #f59e0b;"))
        let md = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(!GeneratedDesignDocument.isOwned(md))
        let doc = DesignDocumentParser.parse(md)
        #expect(doc.tokens["colors.primary"] == "#14532d")
        #expect(doc.tokens["colors.accent"] == "#f59e0b")
        #expect(doc.tokens["rounded.lg"] == "9999px")
        #expect(DesignDocumentEditor.flatListItems(md, section: ["Do's and Don'ts"], subsection: "Always")
            == ["Use the accent once per page."])
        // A settings save is an adjustment, not a new design: no brand log entry.
        #expect(!applied.writtenFiles.contains("docs/brand.md"))
        #expect(!FileManager.default.fileExists(atPath: package.sourceURL.appendingPathComponent("docs/brand.md").path))
    }

    @Test("saving into an imported DESIGN.md changes only what changed") @MainActor
    func savesInPlace() throws {
        let package = try Self.package(designMD: DesignDocumentEditorTests.imported, css: Self.importedCSS)
        let model = DesignSettingsModel(package: package)
        #expect(model.name == "Corner Bakery")
        #expect(model.colors[0].value == "#9a3412")
        #expect(model.bodyFont == "Inter, system-ui, sans-serif")
        #expect(model.alwaysRules == "Use the accent once per page.")
        #expect(model.corners == .custom)
        #expect(model.offersCustomCorners)
        #expect(!model.hasChanges)

        model.colors[0].value = "#14532d"
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let md = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(md == DesignDocumentEditorTests.imported.replacingOccurrences(of: "#9a3412", with: "#14532d"))
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: #14532d;"))
        // Custom corners and the unchanged body font are not written.
        #expect(css.contains("--radius-md: 12px;"))
        #expect(css.contains("--font-body: Inter, system-ui, sans-serif;"))
    }

    @Test("the form opens on what global.css holds, and a save brings DESIGN.md into step") @MainActor
    func driftedFile() throws {
        // The file says #9a3412, Inter and 12px; global.css was changed by hand since.
        let package = try Self.package(designMD: DesignDocumentEditorTests.imported)
        let model = DesignSettingsModel(package: package)
        #expect(model.colors[0].value == "#2563eb")
        #expect(model.bodyFont == "system-ui, -apple-system, sans-serif")
        #expect(model.corners == .rounded)
        #expect(!model.hasChanges)

        model.colors[1].value = "#fbbf24"
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let md = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(md == DesignDocumentEditorTests.imported
            .replacingOccurrences(of: "\"#9a3412\"", with: "\"#2563eb\"")
            .replacingOccurrences(of: "'#f59e0b'", with: "'#fbbf24'")
            .replacingOccurrences(of: "fontFamily: Inter", with: "fontFamily: system-ui, -apple-system, sans-serif")
            .replacingOccurrences(of: "md: 12px", with: "md: 0.5rem"))
    }

    @Test("Save keeps an edit made to DESIGN.md while the pane was open") @MainActor
    func outsideEditKept() throws {
        let package = try Self.package(designMD: DesignDocumentEditorTests.imported, css: Self.importedCSS)
        let model = DesignSettingsModel(package: package)
        let url = package.sourceURL.appendingPathComponent("DESIGN.md")
        let withNote = DesignDocumentEditorTests.imported + "\n\nAn agent's note."
        try withNote.write(to: url, atomically: true, encoding: .utf8)
        model.colors[0].value = "#14532d"
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == withNote.replacingOccurrences(of: "#9a3412", with: "#14532d"))
    }

    @Test("short hand-written values in global.css don't count as changes") @MainActor
    func shortValuesUnchanged() throws {
        let css = Self.css
            .replacingOccurrences(of: "--color-background: #ffffff;", with: "--color-background: #fff;")
            .replacingOccurrences(of: "--font-body: system-ui, -apple-system, sans-serif;", with: "--font-body: Inter;")
        let model = DesignSettingsModel(package: try Self.package(designMD: nil, css: css))
        #expect(!model.hasChanges)
    }

    @Test("the design file's own corners stay on offer after trying another choice") @MainActor
    func customCorners() throws {
        let model = DesignSettingsModel(package: try Self.package(
            designMD: DesignDocumentEditorTests.imported, css: Self.importedCSS))
        model.corners = .pill
        #expect(model.offersCustomCorners)
        #expect(model.hasChanges)
        model.corners = .custom
        #expect(!model.hasChanges)
    }

    @Test("rules that are more than a list are locked and never replaced") @MainActor
    func lockedRules() throws {
        let markdown = "## Do's and Don'ts\n\n### Always\n\nBe kind.\n\n- Smile.\n\n### Never\n\n- Shout.\n"
        let model = DesignSettingsModel(package: try Self.package(designMD: markdown))
        #expect(model.alwaysRulesLocked)
        #expect(!model.neverRulesLocked)
        #expect(model.neverRules == "Shout.")
        model.alwaysRules = "Smile."
        #expect(!model.hasChanges)
        #expect(model.designMarkdown == markdown)
        model.neverRules = "Shout.\nWhisper."
        #expect(model.designMarkdown == markdown + "- Whisper.\n")
    }

    @Test("clearing the description removes it from the file") @MainActor
    func clearDescription() throws {
        let model = DesignSettingsModel(package: try Self.package(designMD: DesignDocumentEditorTests.blockScalar))
        #expect(model.summary == "Warm and local.")
        model.summary = ""
        #expect(model.hasChanges)
        let md = model.designMarkdown
        #expect(DesignDocumentParser.parse(md).description == nil)
        #expect(!md.contains("Warm and"))
        #expect(md.contains("name: Bakery"))
    }

    @Test("a new heading font does not overwrite a shared body font token") @MainActor
    func headingFont() throws {
        let model = DesignSettingsModel(package: try Self.package(
            designMD: DesignDocumentEditorTests.imported, css: Self.importedCSS))
        model.headingFont = "Fraunces, serif"
        let doc = DesignDocumentParser.parse(model.designMarkdown)
        #expect(doc.tokens["typography.headline-lg.fontFamily"] == "Fraunces, serif")
        #expect(doc.tokens["typography.body-md.fontFamily"] == "Inter")
    }

    @Test("a colour that is not a colour is flagged and not written") @MainActor
    func invalidColor() throws {
        let model = DesignSettingsModel(package: try Self.package(designMD: nil))
        model.colors[1].value = "orange; }"
        #expect(model.invalidColorTokens == ["color-accent"])
        #expect(model.cssVars["color-accent"] == nil)
        #expect(!model.hasChanges)
    }

    @Test("contrast fixes land in the colour fields") @MainActor
    func contrast() throws {
        let model = DesignSettingsModel(package: try Self.package(designMD: nil))
        model.colors[0].value = "#a5d8ff"
        #expect(!model.colorWarnings.isEmpty)
        model.fixAllContrast()
        #expect(model.colorWarnings.isEmpty)
        #expect(model.colors[0].value != "#a5d8ff")
    }

    @Test("a generated DESIGN.md stays Anglesite's until something changes") @MainActor
    func generatedFile() throws {
        let generated = DesignContextDocument.render(
            axes: nil, cssVars: ["color-primary": "#2563eb"], brandVoicePreamble: nil,
            freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        let model = DesignSettingsModel(package: try Self.package(designMD: generated))
        #expect(!model.hasChanges)
        #expect(GeneratedDesignDocument.isOwned(model.designMarkdown))
        model.neverRules = "Shout."
        #expect(!GeneratedDesignDocument.isOwned(model.designMarkdown))
    }

    @Test("reads the root block's declarations around comments")
    func rootVars() {
        let vars = DesignApplyService.rootVars(in: Self.css + "\n@media (prefers-color-scheme: dark) { :root { --color-primary: #60a5fa; } }")
        #expect(vars["color-primary"] == "#2563eb")
        #expect(vars["color-link"] == "var(--color-primary)")
        #expect(vars["radius-lg"] == "1rem")
    }
}
