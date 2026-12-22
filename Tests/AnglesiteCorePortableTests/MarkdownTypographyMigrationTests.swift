// An older Markdown site's Astro config, given the template's automatic typography (#2605).
// Portable target: pure Foundation, run by the Linux CI leg.
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("MarkdownTypographyMigration (#2605)")
struct MarkdownTypographyMigrationTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    /// The template's current `astro.config.ts`.
    private static func currentConfig() throws -> String {
        try String(contentsOf: template.appendingPathComponent("astro.config.ts"), encoding: .utf8)
    }

    /// The template's `astro.config.ts` as it was before #2557: the current one with each edit
    /// undone, latest first. Each edit's new text must occur exactly once, or the edits no longer
    /// describe the template's change.
    private static func olderConfig() throws -> String {
        var config = try currentConfig()
        for edit in MarkdownTypographyMigration.edits.reversed() {
            #expect(config.components(separatedBy: edit.new).count == 2, "\(edit.new)")
            let range = try #require(config.range(of: edit.new))
            config.replaceSubrange(range, with: edit.old)
        }
        return config
    }

    private static let packageJSON = #"""
    {
      "name": "site",
      "dependencies": {
        "astro": "7.0.0",
        "polytypo": "1.33.0",
        "remark-polytypo": "1.0.0"
      }
    }

    """#

    private static let lockfile = #"""
    {
      "name": "site",
      "lockfileVersion": 3,
      "packages": {
        "": { "name": "site" },
        "node_modules/polytypo": { "version": "1.33.0" },
        "node_modules/remark-polytypo": { "version": "1.0.0" }
      }
    }

    """#

    private static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("typography-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func write(_ content: String, to path: String, in source: URL) throws {
        let url = source.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func read(_ path: String, in source: URL) -> String? {
        try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8)
    }

    /// A Markdown site with the older config, the two packages installed and the template's
    /// copies of the scripts the plugin loads: everything this step waits for.
    private static func readySite(in root: URL) throws -> URL {
        let source = root.appendingPathComponent("Source", isDirectory: true)
        try write(try olderConfig(), to: "astro.config.ts", in: source)
        try write(packageJSON, to: "package.json", in: source)
        try write(lockfile, to: "package-lock.json", in: source)
        for path in MarkdownTypographyMigration.scriptsThePluginLoads {
            try write(try String(contentsOf: template.appendingPathComponent(path), encoding: .utf8), to: path, in: source)
        }
        return source
    }

    @Test("the edits turn the template's older config into its current one, byte for byte")
    func editsMatchTheTemplate() throws {
        let older = try Self.olderConfig()
        let current = try Self.currentConfig()
        #expect(!MarkdownTypographyMigration.decidesTypography(older))
        #expect(MarkdownTypographyMigration.updatingConfig(older) == current)
    }

    @Test("the current template's config already decides typography, so it is left alone")
    func currentConfigIsLeftAlone() throws {
        let current = try Self.currentConfig()
        #expect(MarkdownTypographyMigration.decidesTypography(current))
        #expect(MarkdownTypographyMigration.updatingConfig(current) == nil)
    }

    @Test("a config the owner changed in the template's lines, or one that sets SmartyPants, is left alone")
    func customizedConfigIsLeftAlone() throws {
        let older = try Self.olderConfig()
        let changedPlugins = older.replacingOccurrences(
            of: "unified({ remarkPlugins: [remarkEmbeds] })", with: "unified({ remarkPlugins: [remarkEmbeds, remarkToc] })")
        #expect(MarkdownTypographyMigration.updatingConfig(changedPlugins) == nil)
        let smartypants = older.replacingOccurrences(
            of: "unified({ remarkPlugins: [remarkEmbeds] })", with: "unified({ smartypants: true, remarkPlugins: [remarkEmbeds] })")
        #expect(MarkdownTypographyMigration.updatingConfig(smartypants) == nil)
        let reindented = older.replacingOccurrences(of: "  markdown: {\n", with: "    markdown: {\n")
        #expect(MarkdownTypographyMigration.updatingConfig(reindented) == nil)
        let twice = older + "\nimport remarkEmbeds from \"./scripts/remark-embeds.ts\";\n"
        #expect(MarkdownTypographyMigration.updatingConfig(twice) == nil)
        #expect(MarkdownTypographyMigration.updatingConfig("export default {};\n") == nil)
    }

    @Test("both packages must be in package.json and in the lockfile npm install wrote")
    func packagesInstalled() throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!MarkdownTypographyMigration.packagesInstalled(sourceDirectory: root))
        try Self.write(Self.packageJSON, to: "package.json", in: root)
        // Dependency sync adds the packages and deletes the lockfile; nothing is installed yet.
        #expect(!MarkdownTypographyMigration.packagesInstalled(sourceDirectory: root))
        let oneMissing = Self.lockfile.replacingOccurrences(of: "\"node_modules/remark-polytypo\"", with: "\"node_modules/other\"")
        try Self.write(oneMissing, to: "package-lock.json", in: root)
        #expect(!MarkdownTypographyMigration.packagesInstalled(sourceDirectory: root))
        try Self.write(Self.lockfile, to: "package-lock.json", in: root)
        #expect(MarkdownTypographyMigration.packagesInstalled(sourceDirectory: root))
        try Self.write(#"{"dependencies": {"polytypo": "1.33.0"}}"#, to: "package.json", in: root)
        #expect(!MarkdownTypographyMigration.packagesInstalled(sourceDirectory: root))
    }

    @Test("apply waits for the packages and the scripts, then changes the config once")
    func applyWaitsThenTurnsOn() throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try Self.readySite(in: root)
        let older = try Self.olderConfig()

        try FileManager.default.removeItem(at: source.appendingPathComponent("package-lock.json"))
        #expect(MarkdownTypographyMigration.apply(sourceDirectory: source, templateDirectory: Self.template) == .waiting)
        #expect(Self.read("astro.config.ts", in: source) == older)
        try Self.write(Self.lockfile, to: "package-lock.json", in: source)

        try Self.write("// an older copy\n", to: "scripts/typography.ts", in: source)
        #expect(MarkdownTypographyMigration.apply(sourceDirectory: source, templateDirectory: Self.template) == .waiting)
        #expect(MarkdownTypographyMigration.apply(sourceDirectory: source, templateDirectory: nil) == .waiting)
        #expect(Self.read("astro.config.ts", in: source) == older)
        try Self.write(
            try String(contentsOf: Self.template.appendingPathComponent("scripts/typography.ts"), encoding: .utf8),
            to: "scripts/typography.ts", in: source)

        let current = try Self.currentConfig()
        #expect(MarkdownTypographyMigration.apply(sourceDirectory: source, templateDirectory: Self.template) == .turnedOn)
        #expect(Self.read("astro.config.ts", in: source) == current)
        #expect(MarkdownTypographyMigration.apply(sourceDirectory: source, templateDirectory: Self.template) == .alreadyDecided)
    }

    @Test("apply leaves a changed config as it is, and reports a site without one")
    func applyLeavesOthersAlone() throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try Self.readySite(in: root)
        let customized = try Self.olderConfig().replacingOccurrences(of: "[remarkEmbeds]", with: "[remarkEmbeds, remarkToc]")
        try Self.write(customized, to: "astro.config.ts", in: source)
        #expect(MarkdownTypographyMigration.apply(sourceDirectory: source, templateDirectory: Self.template) == .leftAsWritten)
        #expect(Self.read("astro.config.ts", in: source) == customized)

        try FileManager.default.removeItem(at: source.appendingPathComponent("astro.config.ts"))
        #expect(MarkdownTypographyMigration.apply(sourceDirectory: source, templateDirectory: Self.template) == .noConfig)
    }

    @Test("a site-open pass syncs the scripts first, then turns typography on and says so")
    func existingSiteMigrationTurnsItOn() async throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        // A template holding only the scripts the plugin loads, which the site doesn't have yet:
        // the template sync must bring them before this step can run in the same pass.
        let template = root.appendingPathComponent("Template", isDirectory: true)
        for path in MarkdownTypographyMigration.scriptsThePluginLoads {
            try Self.write(
                try String(contentsOf: Self.template.appendingPathComponent(path), encoding: .utf8), to: path, in: template)
        }
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let config = root.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Self.write(try Self.olderConfig(), to: "astro.config.ts", in: source)
        try Self.write(Self.packageJSON, to: "package.json", in: source)
        try Self.write(Self.lockfile, to: "package-lock.json", in: source)
        try Self.write("SECURITY_TXT_MODE=disabled\n", to: ".site-config", in: source)

        let report = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: source, configDirectory: config, templateDirectory: template,
            source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })

        #expect(report.typographyTurnedOn)
        #expect(report.otherTouchedPaths.contains("astro.config.ts"))
        #expect(report.touchedPaths.contains("astro.config.ts"))
        #expect(Set(report.refreshedPaths).isSuperset(of: MarkdownTypographyMigration.scriptsThePluginLoads))
        let current = try Self.currentConfig()
        #expect(Self.read("astro.config.ts", in: source) == current)
        let notice = try #require(SiteOpenUpdateNotice.build(migration: report, dependencyOffers: nil))
        #expect(notice.details.contains("Quotes, dashes and other punctuation in your pages now follow each page's language."))

        // Nothing left to do on the next open.
        let again = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: source, configDirectory: config, templateDirectory: template,
            source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
        #expect(!again.typographyTurnedOn)
        #expect(!again.otherTouchedPaths.contains("astro.config.ts"))
    }

    @Test("a customized config is left as it is, with a log line saying what to change")
    func existingSiteMigrationLogsACustomizedConfig() async throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try Self.readySite(in: root)
        let customized = try Self.olderConfig().replacingOccurrences(of: "[remarkEmbeds]", with: "[remarkEmbeds, remarkToc]")
        try Self.write(customized, to: "astro.config.ts", in: source)
        try Self.write("SECURITY_TXT_MODE=disabled\n", to: ".site-config", in: source)
        let config = root.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let logCenter = LogCenter()

        let report = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: source, configDirectory: config, templateDirectory: nil,
            source: "test", logCenter: logCenter, gitCommitBatch: { _, _, _ in "sha" })

        // With no template the scripts can't be vouched for, so this pass only waits.
        #expect(!report.typographyTurnedOn)
        let firstLines = await logCenter.snapshot()
        #expect(firstLines.isEmpty)

        let template = root.appendingPathComponent("Template", isDirectory: true)
        for path in MarkdownTypographyMigration.scriptsThePluginLoads {
            try Self.write(
                try String(contentsOf: Self.template.appendingPathComponent(path), encoding: .utf8), to: path, in: template)
        }
        let withTemplate = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: source, configDirectory: config, templateDirectory: template,
            source: "test", logCenter: logCenter, gitCommitBatch: { _, _, _ in "sha" })
        #expect(!withTemplate.typographyTurnedOn)
        #expect(!withTemplate.touchedPaths.contains("astro.config.ts"))
        #expect(Self.read("astro.config.ts", in: source) == customized)
        let lines = await logCenter.snapshot()
        #expect(lines.contains { $0.text.contains("left astro.config.ts as it is") })
    }

    @Test("an EmDash site's config is the app's own and is not touched by this step")
    func emdashSiteIsSkipped() async throws {
        let root = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite", isDirectory: true), displayName: "News", kind: .emdash)
        try FileManager.default.createDirectory(at: package.sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: package.configURL, withIntermediateDirectories: true)
        let source = package.sourceURL
        let older = try Self.olderConfig()
        try Self.write(older, to: "astro.config.ts", in: source)
        try Self.write(Self.packageJSON, to: "package.json", in: source)
        try Self.write(Self.lockfile, to: "package-lock.json", in: source)
        try Self.write("SECURITY_TXT_MODE=disabled\n", to: ".site-config", in: source)
        let template = root.appendingPathComponent("Template", isDirectory: true)
        for path in MarkdownTypographyMigration.scriptsThePluginLoads {
            let text = try String(contentsOf: Self.template.appendingPathComponent(path), encoding: .utf8)
            try Self.write(text, to: path, in: template)
            try Self.write(text, to: path, in: source)
        }

        let report = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: source, configDirectory: package.configURL, templateDirectory: template,
            source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
        #expect(!report.typographyTurnedOn)
        #expect(Self.read("astro.config.ts", in: source) == older)
    }
}
