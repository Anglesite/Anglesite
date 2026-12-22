// `global.css` following edits to `Source/DESIGN.md` (#2555, two-way). Portable target, so these
// run on the Linux CI leg too.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("DesignDocumentFollower (#2555)")
struct DesignDocumentFollowerTests {
    static let imported = DesignDocumentEditorTests.imported
    static let importedCSS = DesignSettingsModelTests.importedCSS

    /// `imported` with its primary colour changed, as an owner or agent would edit it.
    static let newPrimary = imported.replacingOccurrences(of: "#9a3412", with: "#14532d")

    /// `importedCSS` plus the rules that read the size tokens, as a site made after #2573 has.
    static let cssWithSizeRules = importedCSS + """

    body { font-size: var(--font-size-body, 1rem); }
    main { max-width: var(--content-width, 72rem); }
    .card { box-shadow: var(--shadow-md, none); }
    """

    @Test("a changed value is written, with the token it came from")
    func changedValue() {
        let followUp = DesignDocumentFollower.followUp(previous: Self.imported, current: Self.newPrimary, css: Self.importedCSS)
        #expect(followUp.cssVars == ["color-primary": "#14532d"])
        #expect(followUp.sources == ["color-primary": "colors.primary"])
        #expect(followUp.rejected.isEmpty)
    }

    @Test("an unchanged file writes nothing")
    func unchanged() {
        let followUp = DesignDocumentFollower.followUp(previous: Self.imported, current: Self.imported, css: Self.importedCSS)
        #expect(followUp.isEmpty)
        #expect(followUp.rejected.isEmpty)
    }

    @Test("an edit to the prose or the rules writes nothing, even when global.css differs from the file")
    func proseOnly() {
        let edited = Self.imported
            .replacingOccurrences(of: "Buttons are pills.", with: "Buttons are pills with a soft edge.")
            .replacingOccurrences(of: "- Use stock photos.", with: "- Use stock photos.\n- Use more than two fonts.")
        // A later Design Settings change the file never picked up: it must survive the edit.
        let css = Self.importedCSS.replacingOccurrences(of: "--color-primary: #9a3412;", with: "--color-primary: #000000;")
        let followUp = DesignDocumentFollower.followUp(previous: Self.imported, current: edited, css: css)
        #expect(followUp.isEmpty)
    }

    @Test("nothing is written when global.css already has the new value")
    func cssAlreadyHasIt() {
        let css = Self.importedCSS.replacingOccurrences(of: "--color-primary: #9a3412;", with: "--color-primary: #14532D;")
        let followUp = DesignDocumentFollower.followUp(previous: Self.imported, current: Self.newPrimary, css: css)
        #expect(followUp.isEmpty)
    }

    @Test("short forms count as the same value")
    func shortForms() {
        let short = Self.imported.replacingOccurrences(of: "#9a3412", with: "#ffffff")
        let css = Self.importedCSS.replacingOccurrences(of: "--color-primary: #9a3412;", with: "--color-primary: #fff;")
        #expect(DesignDocumentFollower.followUp(previous: Self.imported, current: short, css: css).isEmpty)
    }

    @Test("a value the checks refuse is never written, and is reported")
    func refused() {
        let bad = Self.imported.replacingOccurrences(of: "\"#9a3412\"", with: "\"red; x\"")
        let followUp = DesignDocumentFollower.followUp(previous: Self.imported, current: bad, css: Self.importedCSS)
        #expect(followUp.cssVars["color-primary"] == nil)
        #expect(followUp.isEmpty)
        #expect(followUp.rejected.map(\.tokenPath) == ["colors.primary"])
    }

    @Test("a refused value the edit didn't touch is not reported again")
    func refusedUntouched() {
        let bad = Self.imported.replacingOccurrences(of: "\"#9a3412\"", with: "\"red; x\"")
        let edited = bad.replacingOccurrences(of: "Buttons are pills.", with: "Buttons are round.")
        let followUp = DesignDocumentFollower.followUp(previous: bad, current: edited, css: Self.importedCSS)
        #expect(followUp.rejected.isEmpty)
        #expect(followUp.isEmpty)
    }

    @Test("a CRLF file follows like any other, and line endings alone change nothing")
    func crlf() {
        let previous = Self.imported.replacingOccurrences(of: "\n", with: "\r\n")
        let current = Self.newPrimary.replacingOccurrences(of: "\n", with: "\r\n")
        let followUp = DesignDocumentFollower.followUp(previous: previous, current: current, css: Self.importedCSS)
        #expect(followUp.cssVars == ["color-primary": "#14532d"])
        #expect(DesignDocumentFollower.followUp(previous: Self.imported, current: previous, css: Self.importedCSS).isEmpty)
    }

    @Test("a removed token leaves global.css alone")
    func removedToken() {
        let removed = Self.imported.replacingOccurrences(of: "  primary: \"#9a3412\" # brand rust\n", with: "")
        #expect(DesignDocumentFollower.followUp(previous: Self.imported, current: removed, css: Self.importedCSS).isEmpty)
    }

    @Test("a heading font the file only falls back to follows only when the site uses one font")
    func headingFallback() {
        let lora = Self.imported.replacingOccurrences(of: "fontFamily: Inter", with: "fontFamily: Lora")
        // The site has its own heading font: only the body font changes.
        let twoFonts = DesignDocumentFollower.followUp(previous: Self.imported, current: lora, css: Self.importedCSS)
        #expect(twoFonts.cssVars == ["font-body": "Lora, system-ui, sans-serif"])
        // The site uses Inter for both: both follow.
        let oneFontCSS = Self.importedCSS.replacingOccurrences(
            of: "--font-heading: system-ui, -apple-system, sans-serif;", with: "--font-heading: Inter, system-ui, sans-serif;")
        let oneFont = DesignDocumentFollower.followUp(previous: Self.imported, current: lora, css: oneFontCSS)
        #expect(oneFont.cssVars == ["font-body": "Lora, system-ui, sans-serif", "font-heading": "Lora, system-ui, sans-serif"])
    }

    @Test("a text size follows only on a site whose stylesheet reads it")
    func sizes() {
        let larger = Self.imported.replacingOccurrences(of: "    fontFamily: Inter", with: "    fontFamily: Inter\n    fontSize: 18")
        #expect(DesignDocumentFollower.followUp(previous: Self.imported, current: larger, css: Self.importedCSS).isEmpty)
        let followUp = DesignDocumentFollower.followUp(previous: Self.imported, current: larger, css: Self.cssWithSizeRules)
        #expect(followUp.cssVars == ["font-size-body": "18px"])
    }

    @Test("a hard-to-read colour is still written, with a finding")
    func contrast() {
        let pale = Self.imported.replacingOccurrences(of: "  accent: '#f59e0b'", with: "  accent: '#f59e0b'\n  text: \"#eeeeee\"")
        let followUp = DesignDocumentFollower.followUp(previous: Self.imported, current: pale, css: Self.importedCSS)
        #expect(followUp.cssVars["color-text"] == "#eeeeee")
        #expect(followUp.contrastFindings.contains { $0.pair.place == .bodyText })
        // Findings are about what the edit changed, not pairings the site already had.
        #expect(followUp.contrastFindings.allSatisfy {
            $0.pair.foregroundToken == "color-text" || $0.pair.backgroundToken == "color-text"
        })
    }

    @Test("a new DESIGN.md (none before) writes only what differs from global.css")
    func newFile() {
        let followUp = DesignDocumentFollower.followUp(previous: nil, current: Self.newPrimary, css: Self.importedCSS)
        #expect(followUp.cssVars == ["color-primary": "#14532d"])
    }

    @Test("the apply request doesn't render DESIGN.md or log a brand entry")
    func applyInput() {
        let input = DesignDocumentFollower.applyInput(for: DesignDocumentFollowUp(
            cssVars: ["color-primary": "#14532d"], sources: [:], rejected: [], contrastFindings: []))
        #expect(input.designContextMarkdown == nil)
        #expect(input.rationaleMarkdown == nil)
        #expect(input.productContextMarkdown == nil)
        #expect(!input.recordsBrandEntry)
    }

    @Test("only a change to Source/DESIGN.md, or a batch without detail, is looked at")
    func relevance() {
        let source = URL(fileURLWithPath: "/tmp/Bakery.anglesite/Source", isDirectory: true)
        let design = source.appendingPathComponent("DESIGN.md")
        #expect(DesignDocumentFollowSession.mayChangeDesignDocument(
            FileChangeBatch(paths: [design], needsFullRescan: false), sourceDirectory: source))
        #expect(!DesignDocumentFollowSession.mayChangeDesignDocument(
            FileChangeBatch(paths: [source.appendingPathComponent("docs/DESIGN.md")], needsFullRescan: false),
            sourceDirectory: source))
        #expect(!DesignDocumentFollowSession.mayChangeDesignDocument(
            FileChangeBatch(paths: [source.appendingPathComponent("src/styles/global.css")], needsFullRescan: false),
            sourceDirectory: source))
        #expect(DesignDocumentFollowSession.mayChangeDesignDocument(
            FileChangeBatch(paths: [], needsFullRescan: true), sourceDirectory: source))
    }
}

@Suite("DesignDocumentFollowSession (#2555)")
struct DesignDocumentFollowSessionTests {
    actor Outcomes {
        var all: [DesignDocumentFollowOutcome] = []
        func add(_ outcome: DesignDocumentFollowOutcome) { all.append(outcome) }
    }

    static func read(_ source: URL, _ path: String) throws -> String {
        try String(contentsOf: source.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("opening a site never restyles it, even when DESIGN.md disagrees with global.css")
    func firstScan() async throws {
        let package = try DesignSettingsModelTests.package(designMD: DesignDocumentFollowerTests.newPrimary)
        let source = package.sourceURL
        let before = try Self.read(source, "src/styles/global.css")
        let session = DesignDocumentFollowSession(sourceDirectory: source) { _ in }
        #expect(await session.followNow() == nil)
        #expect(try Self.read(source, "src/styles/global.css") == before)
    }

    @Test("an edit to DESIGN.md restyles the site once and leaves DESIGN.md as written")
    func followsEdit() async throws {
        let package = try DesignSettingsModelTests.package(
            designMD: DesignDocumentFollowerTests.imported, css: DesignDocumentFollowerTests.importedCSS)
        let source = package.sourceURL
        let session = DesignDocumentFollowSession(sourceDirectory: source) { _ in }
        try DesignDocumentFollowerTests.newPrimary.write(
            to: source.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)

        let outcome = try #require(await session.followNow())
        let applied = try #require(try? outcome.result?.get())
        #expect(applied.writtenFiles.contains("src/styles/global.css"))
        #expect(!applied.writtenFiles.contains("docs/brand.md"))
        let css = try Self.read(source, "src/styles/global.css")
        #expect(css.contains("--color-primary: #14532d;"))
        #expect(css.contains("--color-accent: #f59e0b;"))
        #expect(try Self.read(source, "DESIGN.md") == DesignDocumentFollowerTests.newPrimary)
        #expect(outcome.notice.message == "Updated the site's design from DESIGN.md.")
        #expect(outcome.notice.details == ["--color-primary: #14532d (from colors.primary)"])
        // The write it made is not another edit.
        #expect(await session.followNow() == nil)
    }

    @Test("a Design Settings save is not taken for an edit to follow") @MainActor
    func ownWrite() async throws {
        let package = try DesignSettingsModelTests.package(
            designMD: DesignDocumentFollowerTests.imported, css: DesignDocumentFollowerTests.importedCSS)
        let source = package.sourceURL
        let session = DesignDocumentFollowSession(sourceDirectory: source) { _ in }
        let model = DesignSettingsModel(package: package)
        model.colors[0].value = "#14532d"
        model.save()
        #expect((try? model.saveResult?.get()) != nil)
        let cssAfterSave = try Self.read(source, "src/styles/global.css")
        let designAfterSave = try Self.read(source, "DESIGN.md")
        #expect(await session.followNow() == nil)
        #expect(try Self.read(source, "src/styles/global.css") == cssAfterSave)
        #expect(try Self.read(source, "DESIGN.md") == designAfterSave)
    }

    @Test("a refused value is reported and nothing is written")
    func refused() async throws {
        let package = try DesignSettingsModelTests.package(
            designMD: DesignDocumentFollowerTests.imported, css: DesignDocumentFollowerTests.importedCSS)
        let source = package.sourceURL
        let before = try Self.read(source, "src/styles/global.css")
        let session = DesignDocumentFollowSession(sourceDirectory: source) { _ in }
        try DesignDocumentFollowerTests.imported.replacingOccurrences(of: "\"#9a3412\"", with: "\"red; x\"")
            .write(to: source.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        let outcome = try #require(await session.followNow())
        #expect(outcome.result == nil)
        #expect(outcome.followUp.rejected.map(\.tokenPath) == ["colors.primary"])
        #expect(try Self.read(source, "src/styles/global.css") == before)
    }

    @Test("a site without global.css is left alone")
    func noStylesheet() async throws {
        let package = try DesignSettingsModelTests.package(designMD: DesignDocumentFollowerTests.imported)
        let source = package.sourceURL
        try FileManager.default.removeItem(at: source.appendingPathComponent("src/styles/global.css"))
        let session = DesignDocumentFollowSession(sourceDirectory: source) { _ in }
        try DesignDocumentFollowerTests.newPrimary.write(
            to: source.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        #expect(await session.followNow() == nil)
        #expect(!FileManager.default.fileExists(atPath: source.appendingPathComponent("src/styles/global.css").path))
    }

    @Test("a watcher batch for DESIGN.md reaches onFollow; other files don't")
    func handle() async throws {
        let package = try DesignSettingsModelTests.package(
            designMD: DesignDocumentFollowerTests.imported, css: DesignDocumentFollowerTests.importedCSS)
        let source = package.sourceURL
        let outcomes = Outcomes()
        let session = DesignDocumentFollowSession(sourceDirectory: source, debounce: .zero) { await outcomes.add($0) }
        try DesignDocumentFollowerTests.newPrimary.write(
            to: source.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)

        await session.handle(FileChangeBatch(
            paths: [source.appendingPathComponent("src/pages/index.astro")], needsFullRescan: false))
        await session.waitForPending()
        #expect(await outcomes.all.isEmpty)

        await session.handle(FileChangeBatch(paths: [source.appendingPathComponent("DESIGN.md")], needsFullRescan: false))
        await session.waitForPending()
        let all = await outcomes.all
        #expect(all.count == 1)
        #expect(all.first?.followUp.cssVars == ["color-primary": "#14532d"])
        await session.stop()
    }
}
