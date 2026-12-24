import Testing
import Foundation
@testable import AnglesiteCore

@Suite("FrontmatterSchemaReader")
struct FrontmatterSchemaReaderTests {
    @Test("extracts collection names and field names from a content.config.ts-shaped source")
    func extractsCollectionsAndFields() {
        let source = """
        import { defineCollection } from "astro:content";
        import { glob } from "astro/loaders";
        import { z } from "astro/zod";

        const blog = defineCollection({
          loader: glob({ pattern: "**/*.md", base: "./src/content/blog" }),
          schema: z.object({
            title: z.string(),
            pubDate: z.coerce.date(),
            description: z.string().optional(),
            draft: z.boolean().default(false),
          }).strict(),
        });

        const events = defineCollection({
          loader: glob({ pattern: "**/*.md", base: "./src/content/events" }),
          schema: z.object({
            name: z.string(),
            start: z.coerce.date(),
          }).strict(),
        });

        export const collections = { blog, events };
        """

        let collections = FrontmatterSchemaReader.collections(fromContentConfig: source)

        #expect(collections["blog"] == ["title", "pubDate", "description", "draft"])
        #expect(collections["events"] == ["name", "start"])
    }

    @Test("collectionNames lists every defineCollection, including ones whose schema is imported")
    func collectionNamesIncludesImportedSchemas() {
        let source = """
        const blog = defineCollection({ loader: collectionLoader("blog"), schema: z.object({ title: z.string() }) });
        const articles = defineCollection({ loader: glob({ base: "./src/content/articles" }), schema: articlesSchema });
        export const collections = { blog, articles };
        """
        #expect(FrontmatterSchemaReader.collectionNames(fromContentConfig: source) == ["blog", "articles"])
        // The field map still omits the collection it can't read a schema for.
        #expect(FrontmatterSchemaReader.collections(fromContentConfig: source)["articles"] == nil)
    }

    @Test("a schema composed entirely from spreads is omitted rather than reported as having no fields (#1716)")
    func spreadOnlySchemaIsOmitted() {
        let source = """
        const blog = defineCollection({ loader: collectionLoader("blog"), schema: z.object({ ...sharedBlogFields }).strict() });
        const notes = defineCollection({ loader: collectionLoader("notes"), schema: z.object({ ...socialFields, content: z.string() }) });
        export const collections = { blog, notes };
        """
        let collections = FrontmatterSchemaReader.collections(fromContentConfig: source)
        // `[]` would claim the schema has no fields — a guess, not a reading — so `blog` is left
        // out like an imported schema, while a spread plus real keys still reads normally.
        #expect(collections["blog"] == nil)
        #expect(collections["notes"] == ["content"])
        // It is still a declared collection.
        #expect(FrontmatterSchemaReader.collectionNames(fromContentConfig: source) == ["blog", "notes"])
    }

    @Test("returns an empty map for unrecognized shapes rather than guessing")
    func returnsEmptyForUnrecognizedShape() {
        let collections = FrontmatterSchemaReader.collections(fromContentConfig: "export const collections = {};")
        #expect(collections.isEmpty)
    }

    @Test("read(siteDirectory:) returns empty when content.config.ts is missing")
    func readReturnsEmptyWhenFileMissing() {
        let missingRoot = URL(fileURLWithPath: "/tmp/does-not-exist-\(UUID().uuidString)", isDirectory: true)
        #expect(FrontmatterSchemaReader.read(siteDirectory: missingRoot).isEmpty)
    }

    // MARK: declaredFields(forCollection:) (#2566)

    private static let importingConfig = """
    import { z } from "astro/zod";
    import { socialFields, notesSchema,
      articlesSchema } from "./lib/content-schemas.ts";
    const blog = defineCollection({ loader: collectionLoader("blog"), schema: z.object({ title: z.string(), typography: z.boolean().optional() }).strict() });
    const notes = defineCollection({ loader: glob({ base: "./src/content/notes" }), schema: notesSchema });
    const articles = defineCollection({
      loader: glob({ base: "./src/content/articles" }),
      schema: articlesSchema,
    });
    export const collections = { blog, notes, articles };
    """

    private static let schemasModule = """
    export const socialFields = { posse: z.array(z.string()).optional() };
    export const notesSchema = z.object({
      ...socialFields,
      publishDate: z.coerce.date(),
      typography: z.boolean().optional(),
    }).strict();
    export const articlesSchema = z.object({
      title: z.string(),
      publishDate: z.coerce.date(),
    }).strict();
    """

    @Test("declaredFields reads an inline schema, and follows an imported one to its module")
    func declaredFieldsFollowsImports() {
        var requested: [String] = []
        let load: (String) -> String? = { specifier in
            requested.append(specifier)
            return specifier == "./lib/content-schemas.ts" ? Self.schemasModule : nil
        }
        #expect(FrontmatterSchemaReader.declaredFields(
            forCollection: "blog", inContentConfig: Self.importingConfig, loadModule: load) == ["title", "typography"])
        #expect(requested.isEmpty, "an inline schema needs no module")
        // `...socialFields` is an object in the same module, so its key counts too (#2675).
        #expect(FrontmatterSchemaReader.declaredFields(
            forCollection: "notes", inContentConfig: Self.importingConfig, loadModule: load)
            == ["posse", "publishDate", "typography"])
        #expect(FrontmatterSchemaReader.declaredFields(
            forCollection: "articles", inContentConfig: Self.importingConfig, loadModule: load)
            == ["title", "publishDate"])
        #expect(requested == ["./lib/content-schemas.ts", "./lib/content-schemas.ts"])
    }

    @Test("declaredFields is nil for an unknown collection, a missing module, or a renamed import")
    func declaredFieldsNilWhenUnreadable() {
        #expect(FrontmatterSchemaReader.declaredFields(
            forCollection: "events", inContentConfig: Self.importingConfig, loadModule: { _ in Self.schemasModule }) == nil)
        #expect(FrontmatterSchemaReader.declaredFields(
            forCollection: "notes", inContentConfig: Self.importingConfig, loadModule: { _ in nil }) == nil)
        let renamed = """
        import { notesSchema as noteShape } from "./lib/content-schemas.ts";
        const notes = defineCollection({ loader: glob({ base: "./src/content/notes" }), schema: noteShape });
        """
        #expect(FrontmatterSchemaReader.declaredFields(
            forCollection: "notes", inContentConfig: renamed, loadModule: { _ in Self.schemasModule }) == nil)
    }

    @Test("declaredFields(siteDirectory:) reads the imported module from disk, staying inside the site")
    func declaredFieldsFromDisk() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FrontmatterSchemaReaderTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = root.appendingPathComponent("src/lib", isDirectory: true)
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try Self.importingConfig.write(
            to: root.appendingPathComponent("src/content.config.ts"), atomically: true, encoding: .utf8)
        try Self.schemasModule.write(
            to: lib.appendingPathComponent("content-schemas.ts"), atomically: true, encoding: .utf8)
        #expect(FrontmatterSchemaReader.declaredFields(forCollection: "notes", siteDirectory: root)
            == ["posse", "publishDate", "typography"])

        // A specifier that climbs out of the site is not followed.
        let escaping = Self.importingConfig.replacingOccurrences(
            of: "./lib/content-schemas.ts", with: "../../outside/content-schemas.ts")
        try escaping.write(
            to: root.appendingPathComponent("src/content.config.ts"), atomically: true, encoding: .utf8)
        #expect(FrontmatterSchemaReader.declaredFields(forCollection: "notes", siteDirectory: root) == nil)
    }
}
