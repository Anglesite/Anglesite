// The design settings pane's model and the in-place DESIGN.md editor it writes through (#2555).
// Golden tests: an edit changes only the lines for what changed (AGENTS.md ▸ "Edits are minimal
// and never destructive"). Portable target, so these run on the Linux CI leg too.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("DesignDocumentEditor (#2555)")
struct DesignDocumentEditorTests {
    static let imported = """
    ---
    version: alpha
    name: Corner Bakery
    colors:
      primary: "#9a3412" # brand rust
      accent: '#f59e0b'
    typography:
      body-md:
        fontFamily: Inter
    ---

    # Corner Bakery

    ## Colors

    ```yaml
    rounded:
      md: 12px
    ```

    ## Components

    Buttons are pills.

    ## Do's and Don'ts

    Keep it warm.

    ### Always

    - Use the accent once per page.

    ### Never

    - Use stock photos.
    """

    @Test("changing a value touches only its line and keeps quoting and comment")
    func changeInPlace() {
        let edited = DesignDocumentEditor.settingValues(Self.imported, [
            "colors.primary": "#14532d", "colors.accent": "#fbbf24", "rounded.md": "4px",
        ])
        var expected = Self.imported
        expected = expected.replacingOccurrences(of: "  primary: \"#9a3412\" # brand rust", with: "  primary: \"#14532d\" # brand rust")
        expected = expected.replacingOccurrences(of: "  accent: '#f59e0b'", with: "  accent: '#fbbf24'")
        expected = expected.replacingOccurrences(of: "  md: 12px", with: "  md: 4px")
        #expect(edited == expected)
    }

    @Test("a missing value is added under its group; a missing group is added to the front matter")
    func insert() {
        let edited = DesignDocumentEditor.settingValues(Self.imported, [
            "colors.text": "#1c1917", "typography.headline-lg.fontFamily": "Fraunces", "description": "Warm and local.",
        ])
        #expect(edited.contains("""
          accent: '#f59e0b'
          text: "#1c1917"
        typography:
          body-md:
            fontFamily: Inter
          headline-lg:
            fontFamily: Fraunces
        description: Warm and local.
        ---
        """))
        let doc = DesignDocumentParser.parse(edited)
        #expect(doc.tokens["colors.text"] == "#1c1917")
        #expect(doc.tokens["typography.headline-lg.fontFamily"] == "Fraunces")
        #expect(doc.description == "Warm and local.")
        #expect(doc.warnings.isEmpty)
        // Everything after the front matter is untouched.
        #expect(edited.components(separatedBy: "\n---\n").last == Self.imported.components(separatedBy: "\n---\n").last)
    }

    @Test("a file with no front matter gets one")
    func newFrontMatter() {
        let edited = DesignDocumentEditor.settingValues("# Notes\n\nBlue.\n", ["colors.primary": "#123456"])
        #expect(edited == "---\ncolors:\n  primary: \"#123456\"\n---\n# Notes\n\nBlue.\n")
    }

    @Test("replacing a subsection keeps the rest of the section")
    func replaceSubsection() {
        let edited = DesignDocumentEditor.replacingSubsection(
            Self.imported, section: ["Do’s and Don’ts"], subsection: "Never", body: "- Use stock photos.\n- Shout.")
        #expect(edited == Self.imported + "\n- Shout.")
        let always = DesignDocumentEditor.replacingSubsection(
            Self.imported, section: ["Do's and Don'ts"], subsection: "Always", body: "- Smile.")
        #expect(always.contains("Keep it warm.\n\n### Always\n\n- Smile.\n\n### Never\n\n- Use stock photos."))
        #expect(DesignDocumentEditor.bulletItems(always, section: ["Do's and Don'ts"], subsection: "Always") == ["Smile."])
    }

    @Test("a missing subsection or section is added at the end")
    func addSubsection() {
        let noRules = "---\nversion: alpha\n---\n\n## Colors\n\nBlue.\n"
        let edited = DesignDocumentEditor.replacingSubsection(
            noRules, section: ["Do's and Don'ts"], subsection: "Always", body: "- Smile.")
        #expect(edited == "---\nversion: alpha\n---\n\n## Colors\n\nBlue.\n\n## Do's and Don'ts\n\n### Always\n\n- Smile.\n")
        let more = DesignDocumentEditor.replacingSubsection(
            edited, section: ["Do's and Don'ts"], subsection: "Never", body: "- Shout.")
        #expect(more.hasSuffix("### Always\n\n- Smile.\n\n### Never\n\n- Shout.\n"))
    }

    @Test("the ownership marker comes off in either position")
    func marker() {
        let generated = DesignContextDocument.render(
            axes: nil, cssVars: ["color-primary": "#123456"], brandVoicePreamble: nil,
            freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        let owned = DesignDocumentEditor.removingOwnershipMarker(generated)
        #expect(!GeneratedDesignDocument.isOwned(owned))
        #expect(owned.hasPrefix("---\nversion: alpha\n"))
        #expect(DesignDocumentEditor.removingOwnershipMarker("\(GeneratedDesignDocument.marker)\n\n# Design\n") == "# Design\n")
        #expect(DesignDocumentEditor.removingOwnershipMarker("# Mine\n") == "# Mine\n")
    }
}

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

    static func package(designMD: String?) throws -> AnglesitePackage {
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
        #expect(model.contrastFindings.isEmpty)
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
        #expect(DesignDocumentEditor.bulletItems(md, section: ["Do's and Don'ts"], subsection: "Always") == ["Use the accent once per page."])
    }

    @Test("saving into an imported DESIGN.md changes only what changed") @MainActor
    func savesInPlace() throws {
        let package = try Self.package(designMD: DesignDocumentEditorTests.imported)
        let model = DesignSettingsModel(package: package)
        #expect(model.name == "Corner Bakery")
        #expect(model.colors[0].value == "#9a3412")
        #expect(model.bodyFont == "Inter, system-ui, sans-serif")
        #expect(model.alwaysRules == "Use the accent once per page.")
        #expect(model.corners == .custom)
        #expect(!model.hasChanges)

        model.colors[0].value = "#14532d"
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let md = try String(contentsOf: package.sourceURL.appendingPathComponent("DESIGN.md"), encoding: .utf8)
        #expect(md == DesignDocumentEditorTests.imported.replacingOccurrences(of: "#9a3412", with: "#14532d"))
        let css = try String(contentsOf: package.sourceURL.appendingPathComponent("src/styles/global.css"), encoding: .utf8)
        #expect(css.contains("--color-primary: #14532d;"))
        // Custom corners and the unchanged body font are not written.
        #expect(css.contains("--radius-md: 0.5rem;"))
        #expect(css.contains("--font-body: system-ui, -apple-system, sans-serif;"))
    }

    @Test("a new heading font does not overwrite a shared body font token") @MainActor
    func headingFont() throws {
        let model = DesignSettingsModel(package: try Self.package(designMD: DesignDocumentEditorTests.imported))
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
        #expect(!model.contrastFindings.isEmpty)
        model.fixAllContrast()
        #expect(model.contrastFindings.isEmpty)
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
        let vars = DesignSettingsModel.rootVars(in: Self.css + "\n@media (prefers-color-scheme: dark) { :root { --color-primary: #60a5fa; } }")
        #expect(vars["color-primary"] == "#2563eb")
        #expect(vars["color-link"] == "var(--color-primary)")
        #expect(vars["radius-lg"] == "1rem")
    }
}
