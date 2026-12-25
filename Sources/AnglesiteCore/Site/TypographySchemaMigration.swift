import Foundation

/// Lets the entries of a site made before December 21, 2026 take the `typography` setting (#2741).
///
/// The setting is a field that #2566 added to each collection in the template's
/// `src/content.config.ts`. That file is the site's own, so the template's change to it never
/// reaches a site that already exists, and the collections there refuse a key they don't know:
/// `typography: false` in one bookmark stops the build of the whole site. So this step adds the
/// field, and nothing else. Notes and articles usually need nothing, because their fields come from
/// `src/lib/content-schemas.ts`, which the template sync keeps current.
///
/// Every template since July 15, 2026 starts a collection's fields with the same line, and the new
/// field goes right below it. There it is valid whatever fields follow, so a collection that its
/// owner added fields to gets it too. A collection written in another way, or one that has a
/// `typography` field already, is left alone. Until a collection has the field, the entry editor
/// doesn't show the control (`TypedEntryEditorModel.showsControl(for:)`).
///
/// Only for a static Markdown site; the caller decides that. Best-effort, like every step of
/// ``ExistingSiteMigration``.
public enum TypographySchemaMigration {
    /// The file this step changes, relative to `Source/`.
    public static let configPath = "src/content.config.ts"

    /// The collections whose entries take the setting: every built-in type with the field, and the
    /// blog, which isn't one of those types.
    static let collections = ["blog"] + ContentTypeRegistry.default.all.compactMap { type in
        type.fields.contains { $0.name == "typography" } ? type.collection : nil
    }

    /// The template's first lines of a collection's fields.
    private static let fieldsStart = "\n  schema: z.object({\n    ...socialFields,\n"
    /// The field, as the template writes it.
    private static let field = "    typography: z.boolean().optional(),\n"

    /// What one pass did.
    struct Outcome: Equatable {
        /// Whether the file was changed.
        var changed = false
        /// The collections that still don't take the setting, by name: those that this step can't
        /// change. One that can't be read isn't here, because nothing is known about its fields.
        var without: [String] = []
    }

    /// `contents` with the field in each collection that can take it. The same text when there is
    /// none.
    static func updating(_ contents: String) -> String {
        let declared = FrontmatterSchemaReader.collections(fromContentConfig: contents)
        return collections.reduce(into: contents) { contents, name in
            guard let start = contents.range(of: "\nconst \(name) = defineCollection({\n"),
                  let end = contents.range(of: "\n});\n", range: start.upperBound..<contents.endIndex),
                  // Without its `;` a collection has no end here, and the next one's was found.
                  !contents[start.upperBound..<end.lowerBound].contains("defineCollection("),
                  // From the line break at the end of the first line, which `fieldsStart` can need.
                  case let block = contents.index(before: start.upperBound)..<end.lowerBound,
                  !(declared[name]?.contains("typography") ?? contents[block].contains("typography")),
                  let fields = contents.range(of: fieldsStart, range: block)
            else { return }
            contents.insert(contentsOf: field, at: fields.upperBound)
        }
    }

    /// Makes the change to the site whose `Source/` is `sourceDirectory`.
    ///
    /// - Returns: What was done. Empty for a site without the file.
    /// - Throws: The error of a write that failed. The file is then as it was.
    static func apply(sourceDirectory: URL) throws -> Outcome {
        let file = sourceDirectory.appendingPathComponent(configPath)
        guard let contents = try? String(contentsOf: file, encoding: .utf8) else { return Outcome() }
        let updated = updating(contents)
        if updated != contents { try updated.write(to: file, atomically: true, encoding: .utf8) }
        let without = FrontmatterSchemaReader.declaredCollections(siteDirectory: sourceDirectory).collections.filter {
            guard collections.contains($0.name), case .fields(let fields, isComplete: true) = $0.schema else { return false }
            return !fields.contains { $0.name == "typography" }
        }
        return Outcome(changed: updated != contents, without: without.map(\.name))
    }
}
