import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// `TypedEntryEditorModel` shows an `.optionalBool` field's control (e.g. `typography`) only when
/// the site's own content config declares the key (#2566): every registry collection schema is
/// `.strict()`, and the app adds the key to an existing site's `content.config.ts` only where its
/// collections still look like the template's (#2741), so writing an undeclared key would break the
/// site's next build.
@Suite("TypedEntryEditorModel optional-flag gating (#2566)")
@MainActor
struct TypedEntryEditorModelOptionalFlagTests {
    private static let typography = ContentTypeField("typography", .optionalBool)

    /// A site with one entry in `collection`, and the given `content.config.ts` (plus any extra
    /// `src/`-relative files, e.g. an imported schema module).
    private func makeModel(
        typeID: String, collection: String, contentConfig: String?, extraFiles: [String: String] = [:]
    ) throws -> (TypedEntryEditorModel, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TypedEntryEditorModelOptionalFlagTests-\(UUID().uuidString)", isDirectory: true)
        let entryURL = dir.appendingPathComponent("src/content/\(collection)/entry.md")
        try FileManager.default.createDirectory(
            at: entryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\npublishDate: 2026-01-01\n---\nBody.\n".write(to: entryURL, atomically: true, encoding: .utf8)
        if let contentConfig {
            try contentConfig.write(
                to: dir.appendingPathComponent("src/content.config.ts"), atomically: true, encoding: .utf8)
        }
        for (relative, text) in extraFiles {
            let url = dir.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let file = FileRef(url: entryURL, group: .posts, name: entryURL.lastPathComponent)
        let descriptor = try #require(ContentTypeRegistry().descriptor(id: typeID))
        let model = TypedEntryEditorModel(
            file: file, descriptor: descriptor, route: "/\(collection)/entry/", sourceDirectory: dir)
        return (model, dir)
    }

    @Test("a site whose schema declares typography shows its control")
    func declaredInlineShowsControl() async throws {
        let (model, dir) = try makeModel(typeID: "photo", collection: "photos", contentConfig: """
            const photos = defineCollection({
              loader: collectionLoader("photos"),
              schema: z.object({
                image: z.string(),
                publishDate: z.coerce.date(),
                typography: z.boolean().optional(),
                draft: z.boolean().default(false),
              }).strict(),
            });
            export const collections = { photos };
            """)
        defer { try? FileManager.default.removeItem(at: dir) }
        await model.load()
        #expect(model.declaredOptionalFlagFields == ["typography"])
        #expect(model.showsControl(for: Self.typography))
    }

    @Test("a site made before typography joined the registry hides its control, and only that one")
    func undeclaredHidesControl() async throws {
        let (model, dir) = try makeModel(typeID: "photo", collection: "photos", contentConfig: """
            const photos = defineCollection({
              loader: collectionLoader("photos"),
              schema: z.object({
                image: z.string(),
                publishDate: z.coerce.date(),
                draft: z.boolean().default(false),
              }).strict(),
            });
            export const collections = { photos };
            """)
        defer { try? FileManager.default.removeItem(at: dir) }
        await model.load()
        #expect(model.declaredOptionalFlagFields.isEmpty)
        #expect(!model.showsControl(for: Self.typography))
        // Every other kind still shows, declared or not (only optional flags are gated).
        #expect(model.showsControl(for: ContentTypeField("draft", .bool)))
        #expect(model.showsControl(for: ContentTypeField("publishDate", .datetime)))
    }

    @Test("the language control is hidden only where the collection doesn't have the key (#2766)",
          arguments: [("", false), ("    lang: z.string().optional(),\n", true), ("    ...ownFields,\n", true)])
    func languageControl(field: String, shows: Bool) async throws {
        let (model, dir) = try makeModel(typeID: "photo", collection: "photos", contentConfig: """
            import { ownFields } from "own-fields";
            const photos = defineCollection({
              schema: z.object({
            \(field)    image: z.string(),
              }).strict(),
            });
            export const collections = { photos };
            """)
        defer { try? FileManager.default.removeItem(at: dir) }
        await model.load()
        #expect(model.showsControl(for: ContentTypeField("lang", .language)) == shows)
    }

    @Test("a schema imported from a sibling module (the template's notes) is followed")
    func importedSchemaIsFollowed() async throws {
        let config = """
            import { notesSchema } from "./lib/content-schemas.ts";
            const notes = defineCollection({
              loader: glob({ pattern: "**/*.md", base: "./src/content/notes" }),
              schema: notesSchema,
            });
            export const collections = { notes };
            """
        let withKey = """
            export const notesSchema = z.object({
              publishDate: z.coerce.date(),
              typography: z.boolean().optional(),
              draft: z.boolean().default(false),
            }).strict();
            """
        let (model, dir) = try makeModel(
            typeID: "note", collection: "notes", contentConfig: config,
            extraFiles: ["src/lib/content-schemas.ts": withKey])
        defer { try? FileManager.default.removeItem(at: dir) }
        await model.load()
        #expect(model.showsControl(for: Self.typography))

        let (oldModel, oldDir) = try makeModel(
            typeID: "note", collection: "notes", contentConfig: config,
            extraFiles: ["src/lib/content-schemas.ts": withKey.replacingOccurrences(
                of: "  typography: z.boolean().optional(),\n", with: "")])
        defer { try? FileManager.default.removeItem(at: oldDir) }
        await oldModel.load()
        #expect(!oldModel.showsControl(for: Self.typography))
    }

    @Test("no readable content config hides the control rather than guessing")
    func missingConfigHidesControl() async throws {
        let (model, dir) = try makeModel(typeID: "note", collection: "notes", contentConfig: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        await model.load()
        #expect(!model.showsControl(for: Self.typography))
        #expect(model.showsControl(for: ContentTypeField("lang", .language)))
    }
}
