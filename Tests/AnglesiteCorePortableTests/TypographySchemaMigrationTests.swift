// The `typography` setting for the entries of an older Markdown site (#2741).
// Portable target: pure Foundation, run by the Linux CI leg. What the change does to a real build
// is checked by scripts/check-older-sites.sh.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("TypographySchemaMigration (#2741)")
struct TypographySchemaMigrationTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    private static func currentConfig() throws -> String {
        try String(contentsOf: template.appendingPathComponent(TypographySchemaMigration.configPath), encoding: .utf8)
    }

    /// The template's config as it was before #2557: the current one without the field.
    private static func olderConfig() throws -> String {
        try currentConfig().split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("typography") }.joined(separator: "\n")
    }

    @Test("every collection of an older site gets the fields that the template's has")
    func olderConfigGetsTheField() throws {
        let older = try Self.olderConfig()
        let updated = TypographySchemaMigration.updating(older)
        let expected = FrontmatterSchemaReader.collections(fromContentConfig: try Self.currentConfig()).mapValues(Set.init)
        #expect(FrontmatterSchemaReader.collections(fromContentConfig: older).mapValues(Set.init) != expected)
        #expect(FrontmatterSchemaReader.collections(fromContentConfig: updated).mapValues(Set.init) == expected)
        // Only that line was added, and once.
        #expect(updated.replacingOccurrences(of: "    typography: z.boolean().optional(),\n", with: "") == older)
        #expect(TypographySchemaMigration.updating(updated) == updated)
    }

    @Test("the current template's config stays as it is")
    func currentConfigStays() throws {
        let current = try Self.currentConfig()
        #expect(TypographySchemaMigration.updating(current) == current)
    }

    @Test("a collection with fields of the owner's own gets the field; the owner's other code stays")
    func ownersChanges() throws {
        let ownFields = """
            const photos = defineCollection({
              schema: z.object({
                ...socialFields,
                image: z.string(), // shown in display typography
                camera: z.string().default("x")
              }).strict(),
            });

            """
        let ownTypography = """
            const events = defineCollection({
              schema: z.object({
                ...socialFields,
                typography: z.enum(["serif", "sans"]).optional(),
              }).strict(),
            });

            """
        let ownLayout = """
            const reviews = defineCollection({ schema: z.object({ title: z.string() }).strict() });
            const likes = defineCollection({
              schema: likesSchema,
            });
            const recipes = defineCollection({
              schema: z.object({
                ...socialFields,
                title: z.string(),
              }).strict(),
            });

            """
        let config = "import { z } from \"astro/zod\";\n" + ownFields + ownTypography + ownLayout
        let updated = TypographySchemaMigration.updating(config)
        #expect(updated == config.replacingOccurrences(
            of: "    ...socialFields,\n    image:",
            with: "    ...socialFields,\n    typography: z.boolean().optional(),\n    image:"))
        #expect(updated != config)
    }

    @Test("a collection that ends without a semicolon doesn't pass the field on to the next one")
    func unfinishedCollectionDoesNotReachTheNext() {
        let config = """
            import { z } from "astro/zod";
            const reviews = defineCollection({
              schema: reviewsSchema,
            })

            const members = defineCollection({
              schema: z.object({
                ...socialFields,
                name: z.string(),
              }).strict(),
            });

            """
        #expect(TypographySchemaMigration.updating(config) == config)
    }

    @Test("the log names the collections that stay without the field, and only those")
    func logsWhatItLeaves() async throws {
        let config = try Self.olderConfig().replacingOccurrences(
            of: "const events = defineCollection({\n", with: "const events = defineCollection( {\n")
        let lines = try await Self.open(config).lines
        #expect(lines.count == 1)
        #expect(lines.first?.contains("the template's: events. ") == true)
        let windows = try await Self.open(
            try Self.olderConfig().replacingOccurrences(of: "\n", with: "\r\n")).lines
        #expect(windows.first?.contains("the template's: blog, photos, albums,") == true)
        #expect(try await Self.open(try Self.olderConfig()).lines.isEmpty)
    }

    @Test("opening an older site adds the field and commits it, once")
    func openingASiteAddsTheField() async throws {
        let result = try await Self.open(try Self.olderConfig(), times: 2)
        #expect(result.reports[0].touchedPaths.contains(TypographySchemaMigration.configPath))
        let notice = try #require(SiteOpenUpdateNotice.build(migration: result.reports[0]))
        #expect(notice.details.contains { $0.contains("Settings for your entries") })
        #expect(FrontmatterSchemaReader.collections(fromContentConfig: result.config)["bookmarks"]?.contains("typography") == true)
        #expect(!result.reports[1].touchedPaths.contains(TypographySchemaMigration.configPath))
    }

    /// Opens a site that has this content config, and gives what each open did, the log and the
    /// config after it.
    private static func open(
        _ contents: String, times: Int = 1
    ) async throws -> (reports: [ExistingSiteMigration.Report], lines: [String], config: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("typography-schema-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let config = root.appendingPathComponent("Config", isDirectory: true)
        // The site has the app's copy of this file, which the notes and articles take their fields from.
        let schemas = "src/lib/content-schemas.ts"
        for folder in [source.appendingPathComponent("src/lib"), config] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.copyItem(
            at: template.appendingPathComponent(schemas), to: source.appendingPathComponent(schemas))
        try "SECURITY_TXT_MODE=disabled\n".write(
            to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let file = source.appendingPathComponent(TypographySchemaMigration.configPath)
        try contents.write(to: file, atomically: true, encoding: .utf8)
        let logCenter = LogCenter()
        var reports: [ExistingSiteMigration.Report] = []
        for _ in 0..<times {
            reports.append(await ExistingSiteMigration.runNoninteractively(
                sourceDirectory: source, configDirectory: config, templateDirectory: nil,
                source: "test", logCenter: logCenter, gitCommitBatch: { _, _, _ in "sha" }))
        }
        return (reports, await logCenter.snapshot().map(\.text), try String(contentsOf: file, encoding: .utf8))
    }
}
