// The `typography` and `lang` settings for the entries of an older Markdown site (#2741, #2766).
// Portable target: pure Foundation, run by the Linux CI leg. What the change does to a real build
// is checked by scripts/check-older-sites.sh.
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("EntrySettingsMigration (#2741, #2766)")
struct EntrySettingsMigrationTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    private static func currentConfig() throws -> String {
        try String(contentsOf: template.appendingPathComponent(EntrySettingsMigration.configPath), encoding: .utf8)
    }

    /// The template's config as it was before it had these settings: the current one without them.
    private static func olderConfig(without settings: [String] = ["lang", "typography"]) throws -> String {
        try currentConfig().split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in !settings.contains { line.contains("\($0):") } }.joined(separator: "\n")
    }

    @Test("every collection of an older site gets the fields that the template's has",
          arguments: [["lang", "typography"], ["typography"]])
    func olderConfigGetsTheFields(settings: [String]) throws {
        let older = try Self.olderConfig(without: settings)
        let updated = EntrySettingsMigration.updating(older)
        let expected = FrontmatterSchemaReader.collections(fromContentConfig: try Self.currentConfig()).mapValues(Set.init)
        #expect(FrontmatterSchemaReader.collections(fromContentConfig: older).mapValues(Set.init) != expected)
        #expect(FrontmatterSchemaReader.collections(fromContentConfig: updated).mapValues(Set.init) == expected)
        // Only those lines were added, and once.
        let added = EntrySettingsMigration.settings.filter { settings.contains($0.name) }
        #expect(added.reduce(updated) { $0.replacingOccurrences(of: "    \($1.field)\n", with: "") } == older)
        #expect(EntrySettingsMigration.updating(updated) == updated)
    }

    /// The template's config from before events, reviews and announcements could be drafts.
    private static func configWithoutBusinessDrafts() throws -> String {
        ["announcements", "events", "reviews"].reduce(into: try currentConfig()) { config, name in
            guard let start = config.range(of: "const \(name) = defineCollection("),
                  let draft = config.range(
                    of: "    draft: z.boolean().default(false),\n", range: start.upperBound..<config.endIndex)
            else { return }
            config.removeSubrange(draft)
        }
    }

    @Test("events, reviews and announcements get drafts only where the site's entry page leaves drafts out",
          arguments: [
            nil, "const visible = entries;", "entries.filter((entry) => !(entry.data as any).draft)",
            // The template's old comment, without the filter that it is about.
            """
            // Business types (events/reviews/announcements) have no `draft` key — `.draft` is
            // `undefined` there, and `!undefined` is `true`, so they pass through unfiltered exactly as
            const visible = entries;
            """,
          ])
    func draftNeedsAnEntryPageThatHidesIt(entryPage: String?) throws {
        let older = try Self.configWithoutBusinessDrafts()
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("entry-drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: source) }
        let schemas = "src/lib/content-schemas.ts"
        let files = [
            EntrySettingsMigration.configPath: older,
            schemas: try String(contentsOf: Self.template.appendingPathComponent(schemas), encoding: .utf8),
            EntrySettingsMigration.entryPagePath: entryPage,
        ]
        for case let (path, contents?) in files {
            let file = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: file, atomically: true, encoding: .utf8)
        }

        let hidesDrafts = entryPage?.contains("!(entry") == true
        #expect(try EntrySettingsMigration.apply(sourceDirectory: source).changed == hidesDrafts)
        let registry = ContentTypeRegistry.site(siteDirectory: source)
        for collection in ["announcements", "events", "reviews"] {
            let refused = FrontmatterSchemaReader.refusedFields(
                ["draft"], inCollection: collection, siteDirectory: source)
            #expect(refused.isEmpty == hidesDrafts, "\(collection)")
            // A new entry gets no `draft` line that would stop the build, and Publish isn't offered.
            #expect(registry.descriptor(forCollection: collection)?.hasDraftSwitch == hidesDrafts, "\(collection)")
        }
        #expect(registry.descriptor(forCollection: "notes")?.hasDraftSwitch == true)
        #expect(registry.all.map(\.id) == ContentTypeRegistry().all.map(\.id))
    }

    @Test("only code that leaves a draft out counts, not a comment or a badge", arguments: [
        ("import.meta.env.PROD ? !(entry.data as any).draft : true", true), ("({ data }) => !data.draft", true),
        ("({ data }) => data.draft !== true", true), ("data.draft === false", true),
        ("if (import.meta.env.PROD && entry.data.draft) continue;", true),
        ("const a = 'https://example.com/'; return !entry.data.draft;", true),
        ("{entry.data.draft && <p>Draft</p>}", false), ("// keep !entry.data.draft\nreturn entries;", false),
        ("return entries; // was !entry.data.draft", false), ("/* if\n(entry.data.draft) */ entries", false),
        ("<!-- !data.draft -->", false), ("!isDraft(entry)", false),
    ])
    func leavesOutDrafts(code: String, expected: Bool) {
        #expect(EntrySettingsMigration.leavesOutDrafts(code) == expected)
    }

    @Test("the current template's config stays as it is")
    func currentConfigStays() throws {
        let current = try Self.currentConfig()
        #expect(EntrySettingsMigration.updating(current) == current)
    }

    @Test("a collection with fields of the owner's own gets the fields; the owner's other code stays")
    func ownersChanges() throws {
        let ownFields = """
            const photos = defineCollection({
              schema: z.object({
                ...socialFields,
                lang: z.string().default("fr"),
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
                lang: z.string().optional(),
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
        let updated = EntrySettingsMigration.updating(config)
        let draft = "    draft: z.boolean().default(false),\n"
        #expect(updated == config
            .replacingOccurrences(
                of: "    ...socialFields,\n    lang: z.string().default",
                with: "    ...socialFields,\n    typography: z.boolean().optional(),\n\(draft)    lang: z.string().default")
            .replacingOccurrences(
                of: "    ...socialFields,\n    typography: z.enum",
                with: "    ...socialFields,\n\(draft)    typography: z.enum"))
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
        #expect(EntrySettingsMigration.updating(config) == config)
    }

    @Test("the log names the collections that stay without the field, and only those")
    func logsWhatItLeaves() async throws {
        let config = try Self.olderConfig().replacingOccurrences(
            of: "const events = defineCollection({\n", with: "const events = defineCollection( {\n")
        let lines = try await Self.open(config).lines
        #expect(lines.count == 1)
        #expect(lines.first?.contains(
            "the template's: events (`lang: z.string().optional(),` `typography: z.boolean().optional(),`). ") == true)
        let windows = try await Self.open(
            try Self.olderConfig().replacingOccurrences(of: "\n", with: "\r\n")).lines
        #expect(windows.first?.contains("the template's: blog (`lang") == true)
        #expect(try await Self.open(try Self.olderConfig()).lines.isEmpty)
    }

    @Test("a field is refused only by a strict schema that was read to its end")
    func refusedFields() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("refused-fields-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        try FileManager.default.createDirectory(at: site.appendingPathComponent("src"), withIntermediateDirectories: true)
        try """
            import { ownFields } from "own-fields";
            const photos = defineCollection({ schema: z.object({ image: z.string() }).strict() });
            const likes = defineCollection({ schema: z.object({ ...ownFields, likeOf: z.string() }).strict() });
            const reviews = defineCollection({ schema: z.object({ rating: z.number() }) });
            const events = defineCollection({ schema: z.object({ name: z.string() }).strict().passthrough() });
            const albums = defineCollection({ schema: z.looseObject({ title: z.string() }) });
            const replies = defineCollection({ schema: () => z.strictObject({ inReplyTo: z.string() }) });
            export const collections = { photos, likes, reviews, events, albums, replies };
            """.write(to: site.appendingPathComponent(EntrySettingsMigration.configPath), atomically: true, encoding: .utf8)
        func refused(_ collection: String) -> Set<String> {
            FrontmatterSchemaReader.refusedFields(["lang", "image"], inCollection: collection, siteDirectory: site)
        }
        #expect(refused("photos") == ["lang"])
        #expect(refused("replies") == ["lang", "image"])
        for collection in ["likes", "reviews", "events", "albums", "notes"] {
            #expect(refused(collection).isEmpty, "\(collection)")
        }
    }

    @Test("opening an older site adds the field and commits it, once")
    func openingASiteAddsTheField() async throws {
        let result = try await Self.open(try Self.olderConfig(), times: 2)
        #expect(result.reports[0].touchedPaths.contains(EntrySettingsMigration.configPath))
        let notice = try #require(SiteOpenUpdateNotice.build(migration: result.reports[0]))
        #expect(notice.details.contains { $0.contains("Settings for your entries") })
        #expect(FrontmatterSchemaReader.collections(fromContentConfig: result.config)["bookmarks"]?.contains("lang") == true)
        #expect(!result.reports[1].touchedPaths.contains(EntrySettingsMigration.configPath))
    }

    /// Opens a site that has this content config, and gives what each open did, the log and the
    /// config after it.
    private static func open(
        _ contents: String, times: Int = 1
    ) async throws -> (reports: [ExistingSiteMigration.Report], lines: [String], config: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("entry-settings-\(UUID().uuidString)")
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
        let file = source.appendingPathComponent(EntrySettingsMigration.configPath)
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
