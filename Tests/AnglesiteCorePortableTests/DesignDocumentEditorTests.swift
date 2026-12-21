// The in-place DESIGN.md editor, the token sync that keeps a DESIGN.md in step with global.css,
// and how a design apply uses it (#2555). Golden tests: an edit changes only the lines for what
// changed (AGENTS.md ▸ "Edits are minimal and never destructive"). Portable target, so these run
// on the Linux CI leg too.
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

    @Test("with addingMissing off, only paths the file has change")
    func noAdding() {
        let edited = DesignDocumentEditor.settingValues(
            Self.imported, ["colors.text": "#1c1917", "rounded.md": "4px"], addingMissing: false)
        #expect(edited == Self.imported.replacingOccurrences(of: "  md: 12px", with: "  md: 4px"))
    }

    @Test("a file with no front matter gets one")
    func newFrontMatter() {
        let edited = DesignDocumentEditor.settingValues("# Notes\n\nBlue.\n", ["colors.primary": "#123456"])
        #expect(edited == "---\ncolors:\n  primary: \"#123456\"\n---\n# Notes\n\nBlue.\n")
    }

    static let blockScalar = """
    ---
    name: Bakery
    description: >
      Warm and
      local.
    colors:
      primary: "#9a3412"
    ---
    """

    @Test("a block scalar becomes one line and the front matter stays valid")
    func blockScalarValue() {
        let edited = DesignDocumentEditor.settingValues(Self.blockScalar, ["description": "Fresh bread."])
        #expect(edited == "---\nname: Bakery\ndescription: Fresh bread.\ncolors:\n  primary: \"#9a3412\"\n---")
        let doc = DesignDocumentParser.parse(edited)
        #expect(doc.description == "Fresh bread.")
        #expect(doc.tokens["colors.primary"] == "#9a3412")
        #expect(doc.warnings.isEmpty)
    }

    @Test("removing a value takes its whole block scalar and nothing else")
    func removal() {
        let edited = DesignDocumentEditor.removingValues(Self.blockScalar, ["description", "colors.missing"])
        #expect(edited == "---\nname: Bakery\ncolors:\n  primary: \"#9a3412\"\n---")
    }

    @Test("a value that YAML would misread is quoted when written plain")
    func quoting() {
        let edited = DesignDocumentEditor.settingValues("---\nname: Old\n---", ["name": "Bread: daily # fresh"])
        #expect(edited == "---\nname: \"Bread: daily # fresh\"\n---")
        #expect(DesignDocumentParser.parse(edited).name == "Bread: daily # fresh")
    }

    @Test("an example inside another fence is never edited; a ~~~yaml fence is")
    func fences() {
        let markdown = """
        ---
        colors:
          primary: "#9a3412"
        ---

        ## Example

        ```markdown
        colors:
          primary: "#000000"
        ```

        ~~~yaml
        rounded:
          md: 8px
        ~~~
        """
        let edited = DesignDocumentEditor.settingValues(markdown, ["colors.primary": "#111111", "rounded.md": "2px"])
        #expect(edited == markdown
            .replacingOccurrences(of: "\"#9a3412\"", with: "\"#111111\"")
            .replacingOccurrences(of: "md: 8px", with: "md: 2px"))
    }

    @Test("a flat rules list is read and replaced; the rest of the section stays")
    func flatList() throws {
        #expect(DesignDocumentEditor.flatListItems(Self.imported, section: ["Do's and Don'ts"], subsection: "Never")
            == ["Use stock photos."])
        let never = try #require(DesignDocumentEditor.replacingFlatList(
            Self.imported, section: ["Do’s and Don’ts"], subsection: "Never", items: ["Use stock photos.", "Shout."]))
        #expect(never == Self.imported + "\n- Shout.")
        let always = try #require(DesignDocumentEditor.replacingFlatList(
            Self.imported, section: ["Do's and Don'ts"], subsection: "Always", items: ["Smile."]))
        #expect(always.contains("Keep it warm.\n\n### Always\n\n- Smile.\n\n### Never\n\n- Use stock photos."))
        #expect(DesignDocumentEditor.flatListItems(always, section: ["Do's and Don'ts"], subsection: "Always") == ["Smile."])
        // A list at the end of a file keeps the file's final newline.
        #expect(DesignDocumentEditor.replacingFlatList(
            Self.imported + "\n", section: ["Do's and Don'ts"], subsection: "Never", items: ["Shout."])
            == Self.imported.replacingOccurrences(of: "- Use stock photos.", with: "- Shout.") + "\n")
    }

    @Test("a missing subsection or section is added at the end")
    func addSubsection() throws {
        let noRules = "---\nversion: alpha\n---\n\n## Colors\n\nBlue.\n"
        #expect(DesignDocumentEditor.flatListItems(noRules, section: ["Do's and Don'ts"], subsection: "Always") == [])
        let edited = try #require(DesignDocumentEditor.replacingFlatList(
            noRules, section: ["Do's and Don'ts"], subsection: "Always", items: ["Smile."]))
        #expect(edited == "---\nversion: alpha\n---\n\n## Colors\n\nBlue.\n\n## Do's and Don'ts\n\n### Always\n\n- Smile.\n")
        let more = try #require(DesignDocumentEditor.replacingFlatList(
            edited, section: ["Do's and Don'ts"], subsection: "Never", items: ["Shout."]))
        #expect(more.hasSuffix("### Always\n\n- Smile.\n\n### Never\n\n- Shout.\n"))
    }

    @Test("rules that are more than a flat list are locked, not replaced", arguments: [
        "Be kind.\n\n- Smile.",
        "#### Mornings\n\n- Coffee.",
        "- Smile.\n  - Wide.",
        "1. Smile.",
    ])
    func lockedList(body: String) {
        let markdown = "## Do's and Don'ts\n\n### Always\n\n\(body)\n\n### Never\n\n- Shout.\n"
        #expect(DesignDocumentEditor.flatListItems(markdown, section: ["Do's and Don'ts"], subsection: "Always") == nil)
        #expect(DesignDocumentEditor.replacingFlatList(
            markdown, section: ["Do's and Don'ts"], subsection: "Always", items: ["Smile."]) == nil)
        #expect(DesignDocumentEditor.flatListItems(markdown, section: ["Do's and Don'ts"], subsection: "Never") == ["Shout."])
    }

    @Test("the ownership marker comes off, with LF or CRLF line ends")
    func marker() {
        #expect(DesignDocumentEditor.removingOwnershipMarker("\(GeneratedDesignDocument.marker)\n\n# Design\n") == "# Design\n")
        #expect(DesignDocumentEditor.removingOwnershipMarker("\(GeneratedDesignDocument.marker)\r\n\r\n# Design\r\n")
            == "# Design\r\n")
        #expect(DesignDocumentEditor.removingOwnershipMarker("# Mine\n") == "# Mine\n")
        let generated = DesignContextDocument.render(
            axes: nil, cssVars: ["color-primary": "#123456"], brandVoicePreamble: nil,
            freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        let owned = DesignDocumentEditor.removingOwnershipMarker(generated)
        #expect(!GeneratedDesignDocument.isOwned(owned))
        #expect(owned.hasPrefix("---\nversion: alpha\n"))
    }

    @Test("ownership is read the same with Windows line ends")
    func crlfOwnership() {
        #expect(GeneratedDesignDocument.isOwned("\(GeneratedDesignDocument.marker)\r\n\r\n# Design\r\n"))
        #expect(GeneratedDesignDocument.isOwned(
            "---\r\n\(GeneratedDesignDocument.frontMatterMarker)\r\nversion: alpha\r\n---\r\n"))
        #expect(!GeneratedDesignDocument.isOwned("---\r\nversion: alpha\r\n---\r\n"))
    }
}

/// Second-review follow-ups: line ends, odd fences, groups in yaml blocks, values YAML would
/// misread, and the old marker below new front matter.
extension DesignDocumentEditorTests {
    @Test("Windows line ends are kept, and edits land on the right lines")
    func crlf() throws {
        let crlf = Self.imported.replacingOccurrences(of: "\n", with: "\r\n")
        let edited = DesignDocumentEditor.settingValues(crlf, ["colors.primary": "#14532d", "colors.text": "#1c1917"])
        #expect(edited == crlf
            .replacingOccurrences(of: "#9a3412", with: "#14532d")
            .replacingOccurrences(of: "  accent: '#f59e0b'\r\n", with: "  accent: '#f59e0b'\r\n  text: \"#1c1917\"\r\n"))
        #expect(DesignDocumentEditor.flatListItems(crlf, section: ["Do's and Don'ts"], subsection: "Never") == ["Use stock photos."])
        let rules = try #require(DesignDocumentEditor.replacingFlatList(
            crlf, section: ["Do's and Don'ts"], subsection: "Never", items: ["Shout."]))
        #expect(rules == crlf.replacingOccurrences(of: "- Use stock photos.", with: "- Shout."))
        #expect(DesignDocumentEditor.removingValues(crlf, ["name"]) == crlf.replacingOccurrences(of: "name: Corner Bakery\r\n", with: ""))
    }

    @Test("a byte-order mark or a fence with trailing spaces still reads as front matter")
    func bomAndFence() {
        let bom = "\u{FEFF}---\ncolors:\n  primary: \"#111111\"\n---\n"
        #expect(DesignDocumentParser.parse(bom).tokens["colors.primary"] == "#111111")
        #expect(DesignDocumentEditor.settingValues(bom, ["colors.text": "#000000"])
            == "\u{FEFF}---\ncolors:\n  primary: \"#111111\"\n  text: \"#000000\"\n---\n")
        let spaced = "--- \ncolors:\n  primary: \"#111111\"\n---\n"
        #expect(DesignDocumentEditor.settingValues(spaced, ["colors.text": "#000000"])
            == "--- \ncolors:\n  primary: \"#111111\"\n  text: \"#000000\"\n---\n")
    }

    @Test("a new value joins its group in a yaml block instead of starting a second one")
    func groupInYAMLBlock() {
        let edited = DesignDocumentEditor.settingValues(Self.imported, ["rounded.sm": "0.5rem"])
        #expect(edited == Self.imported.replacingOccurrences(of: "  md: 12px\n```", with: "  md: 12px\n  sm: 0.5rem\n```"))
        let doc = DesignDocumentParser.parse(edited)
        #expect(doc.tokens["rounded.md"] == "12px")
        #expect(doc.tokens["rounded.sm"] == "0.5rem")
        #expect(doc.warnings.isEmpty)
    }

    @Test("a group key with a trailing comment is still a group")
    func commentedGroup() {
        let markdown = "---\ncolors:  # brand palette\n  primary: \"#123456\"\n---"
        #expect(DesignDocumentParser.parse(markdown).tokens["colors.primary"] == "#123456")
        #expect(DesignDocumentEditor.settingValues(markdown, ["colors.text": "#000000"])
            == "---\ncolors:  # brand palette\n  primary: \"#123456\"\n  text: \"#000000\"\n---")
    }

    @Test("line breaks are written as escapes, and words YAML would read as other types are quoted")
    func escapes() {
        let multi = DesignDocumentEditor.settingValues("---\nname: Old\n---", ["description": "Line one\nLine two"])
        #expect(multi == "---\nname: Old\ndescription: \"Line one\\nLine two\"\n---")
        #expect(DesignDocumentParser.parse(multi).description == "Line one\nLine two")
        #expect(DesignDocumentEditor.settingValues("---\nname: Old\n---", ["name": "True"]) == "---\nname: \"True\"\n---")
        #expect(DesignDocumentEditor.settingValues("---\nname: Old\n---", ["name": "2024"]) == "---\nname: \"2024\"\n---")
        #expect(DesignDocumentEditor.settingValues("---\nname: 'Old'\n---", ["name": "A\nB"]) == "---\nname: \"A\\nB\"\n---")
    }

    @Test("the old first-line marker below new front matter comes off too")
    func oldMarkerBelowFrontMatter() {
        let markdown = "---\ncolors:\n  primary: \"#111111\"\n---\n\(GeneratedDesignDocument.marker)\n\n# Design\n"
        #expect(DesignDocumentEditor.removingOwnershipMarker(markdown)
            == "---\ncolors:\n  primary: \"#111111\"\n---\n\n# Design\n")
    }
}

@Suite("DesignDocumentSync (#2555)")
struct DesignDocumentSyncTests {
    @Test("only the tokens a file already has change, under the names it uses")
    func updatesExisting() {
        let markdown = """
        ---
        colors:
          primary: "#9a3412"
          tertiary: "#f59e0b"
        typography:
          body-md:
            fontFamily: Inter
        ---
        """
        let synced = DesignDocumentSync.updatingExistingTokens(markdown, to: [
            "color-primary": "#14532d",
            "color-text": "#000000",
            "font-body": "Inter, system-ui, sans-serif",
            "radius-md": "4px",
        ])
        #expect(synced == markdown.replacingOccurrences(of: "#9a3412", with: "#14532d"))
        // An accent the file keeps under `tertiary` stays there.
        let accent = DesignDocumentSync.updatingExistingTokens(markdown, to: ["color-accent": "#fbbf24"])
        #expect(accent == markdown.replacingOccurrences(of: "#f59e0b", with: "#fbbf24"))
    }

    @Test("two template values never write to the same path")
    func noSharedPath() {
        // `colors.surface` is the page background here, so the card colour has no path.
        let surfaceOnly = "---\ncolors:\n  primary: \"#111111\"\n  surface: \"#ffffff\"\n---"
        #expect(DesignDocumentSync.values(for: ["color-background": "#fafafa", "color-surface": "#eeeeee"], in: surfaceOnly)
            == ["colors.surface": "#fafafa"])
        // A file that keeps its colours under `colors.light` gets new ones there.
        let light = "---\ncolors:\n  light:\n    background: \"#ffffff\"\n---"
        #expect(DesignDocumentSync.values(for: ["color-surface": "#eeeeee"], in: light) == ["colors.light.surface": "#eeeeee"])
    }

    @Test("value tables in the body follow the new values")
    func tableRows() {
        let markdown = """
        # Design

        | Token | Value |
        |---|---|
        | `--color-primary` | `#111111` |
        | `--radius-md` | `0.5rem` |

        ```markdown
        | `--color-primary` | `#000000` |
        ```
        """
        #expect(DesignDocumentSync.updatingExistingTokens(markdown, to: ["color-primary": "#222222"])
            == markdown.replacingOccurrences(of: "`#111111`", with: "`#222222`"))
    }

    @Test("a heading change doesn't rewrite the body font it used to share")
    func sharedFont() {
        let markdown = "---\ntypography:\n  body-md:\n    fontFamily: Inter\n---"
        #expect(DesignDocumentSync.updatingExistingTokens(markdown, to: ["font-heading": "Fraunces, serif"]) == markdown)
    }

    @Test("matching ignores case and the derived lightness range")
    func matching() {
        let markdown = "---\ncolors:\n  primary: \"#ABCDEF\"\n  background: \"#ffffff\"\n---"
        #expect(DesignDocumentSync.matches(markdown, cssVars: ["color-primary": "#abcdef", "color-background": "#FFFFFF"]))
        #expect(!DesignDocumentSync.matches(markdown, cssVars: ["color-primary": "#000000", "color-background": "#ffffff"]))
        #expect(DesignDocumentSync.matches("# No tokens\n", cssVars: [:]))
    }
}

@Suite("DesignApplyService keeps DESIGN.md in step (#2555)")
struct DesignApplySyncTests {
    static func site(designMD: String?) throws -> URL {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("Source", isDirectory: true)
        let styles = source.appendingPathComponent("src/styles", isDirectory: true)
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try """
        :root {
          /* Brand: primary; accent */
          --color-primary: #2563eb;
          --radius-md: 0.5rem;
        }
        """.write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        if let designMD {
            try designMD.write(to: source.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        }
        return source
    }

    static func theme(_ primary: String) -> DesignApplyInput {
        DesignApplyInput(
            cssVars: ["color-primary": primary], rationaleMarkdown: nil, brandSummary: "Theme.",
            sourceLabel: "Theme", designContextMarkdown: "\(GeneratedDesignDocument.marker)\n\n# Regenerated\n")
    }

    static func read(_ source: URL) throws -> String {
        try String(contentsOf: source.appendingPathComponent("DESIGN.md"), encoding: .utf8)
    }

    @Test("rootVars reads the :root block and skips comments")
    func rootVars() {
        let vars = DesignApplyService.rootVars(in: ":root {\n  /* a; b: c */\n  --color-primary: #2563eb;\n  --x: var(--y);\n}\n.dark { --color-primary: #000; }")
        #expect(vars == ["color-primary": "#2563eb", "x": "var(--y)"])
    }

    @Test("a theme apply after an import updates the imported file's tokens and keeps its text")
    func importedFileSynced() throws {
        let imported = DesignDocumentEditorTests.imported
        let source = try Self.site(designMD: imported)
        let applied = try Self.theme("#14532d").get(from: source)
        #expect(applied.writtenFiles.contains("DESIGN.md"))
        #expect(applied.skippedNotices == ["DESIGN.md has been edited by hand — only its design values were updated."])
        #expect(try Self.read(source) == imported.replacingOccurrences(of: "#9a3412", with: "#14532d"))
    }

    @Test("the generated file is replaced while it still matches global.css")
    func pristineReplaced() throws {
        let source = try Self.site(designMD: "\(GeneratedDesignDocument.marker)\n\n# Design\n")
        let applied = try Self.theme("#14532d").get(from: source)
        #expect(applied.skippedNotices.isEmpty)
        #expect(try Self.read(source) == "\(GeneratedDesignDocument.marker)\n\n# Regenerated\n")
    }

    @Test("a generated file someone changed a value in is synced, not replaced")
    func editedGeneratedFileSynced() throws {
        let edited = "\(GeneratedDesignDocument.marker)\n\n```yaml\ncolors:\n  primary: \"#111111\"\n```\n\nKeep this note.\n"
        let source = try Self.site(designMD: edited)
        let applied = try Self.theme("#14532d").get(from: source)
        #expect(applied.skippedNotices.count == 1)
        #expect(try Self.read(source) == edited.replacingOccurrences(of: "#111111", with: "#14532d"))
    }

    @Test("an apply with no DESIGN.md text still keeps an existing file in step")
    func syncWithoutDocument() throws {
        let source = try Self.site(designMD: "---\ncolors:\n  primary: \"#2563eb\"\n---\n")
        let input = DesignApplyInput(
            cssVars: ["color-primary": "#14532d"], rationaleMarkdown: nil, brandSummary: "x", sourceLabel: "x")
        #expect(DesignApplyService.relativePaths(writtenBy: input).contains("DESIGN.md"))
        let applied = try input.get(from: source)
        #expect(applied.skippedNotices.isEmpty)
        #expect(try Self.read(source) == "---\ncolors:\n  primary: \"#14532d\"\n---\n")
    }
}

extension DesignApplySyncTests {
    @Test("a generated DESIGN.md is regenerated until someone changes a value in it")
    func generatedFrontMatter() throws {
        let source = try Self.site(designMD: nil)
        func render(_ primary: String) -> String {
            DesignContextDocument.render(
                axes: nil, cssVars: ["color-primary": primary, "radius-md": "0.5rem"], brandVoicePreamble: nil,
                freedesignmdSystem: nil, appliedThemeOrPackID: nil)
        }
        func apply(_ primary: String) throws -> AppliedDesign {
            try DesignApplyInput(
                cssVars: ["color-primary": primary], rationaleMarkdown: nil, brandSummary: "x", sourceLabel: "x",
                designContextMarkdown: render(primary)
            ).get(from: source)
        }
        _ = try apply("#14532d")
        #expect(try Self.read(source) == render("#14532d"))
        _ = try apply("#9a3412")
        #expect(try Self.read(source) == render("#9a3412"))

        // Someone changes a colour and leaves the marker in place.
        let edited = try Self.read(source).replacingOccurrences(of: "'#9a3412'", with: "'#7c2d12'")
        try edited.write(to: source.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        let applied = try apply("#1e3a8a")
        #expect(applied.skippedNotices.count == 1)
        // The body's value table follows too, so the prose never disagrees with the tokens.
        #expect(try Self.read(source) == edited
            .replacingOccurrences(of: "'#7c2d12'", with: "'#1e3a8a'")
            .replacingOccurrences(of: "| `--color-primary` | `#9a3412` |", with: "| `--color-primary` | `#1e3a8a` |"))
    }
}

private extension DesignApplyInput {
    func get(from source: URL) throws -> AppliedDesign {
        try DesignApplyService.apply(self, to: source).get()
    }
}
