import Foundation

/// Lets the entries of an older Markdown site take the `lang` setting (#2766, for a site made
/// before August 1, 2026) and the `typography` setting (#2741, before December 21, 2026). Events,
/// reviews and announcements also take the `draft` setting, which the other types had from the start.
///
/// Each setting is a field that the template got later (#1191, #2566) in the collections of its
/// `src/content.config.ts`. That file is the site's own, so the template's change to it never
/// reaches a site that already exists, and the collections there refuse a key they don't know:
/// `typography: false` in one bookmark stops the build of the whole site. So this step adds the
/// fields, and nothing else. Notes and articles usually need nothing, because their fields come from
/// `src/lib/content-schemas.ts`, which the template sync keeps current.
///
/// Every template since July 15, 2026 starts a collection's fields with the same line, and a new
/// field goes right below it. There it is valid whatever fields follow, so a collection that its
/// owner added fields to gets it too. A collection written in another way is left alone, and so is
/// a field that a collection has already. Until a collection has the field, the entry editor
/// doesn't show the control (`TypedEntryEditorModel.showsControl(for:)`).
///
/// The site's layouts are its own files too, and those from before August 1 print `lang="en"` on
/// every page. This step doesn't change them, so there `lang` only stops being an error.
///
/// `draft` is different: without a page that leaves drafts out, it would hide nothing. So a site
/// whose own entry page doesn't look at the field doesn't get it, and its entries stay without drafts.
/// `Hevent.astro` and `Hreview.astro` are the site's own as well, so an older site leaves a draft out
/// of the published site but shows no Draft badge on it in the preview.
///
/// Only for a static Markdown site; the caller decides that. Best-effort, like every step of
/// ``ExistingSiteMigration``.
public enum EntrySettingsMigration {
    /// The file this step changes, relative to `Source/`.
    public static let configPath = "src/content.config.ts"

    /// The site's page for one entry of each type, relative to `Source/`.
    static let entryPagePath = "src/pages/[collection]/[...slug].astro"

    /// The collections whose entries take the settings: every built-in type with the fields, and
    /// the blog, which isn't one of those types.
    static let collections = ["blog"] + ContentTypeRegistry.default.all.compactMap { type in
        settings.allSatisfy { setting in type.fields.contains { $0.name == setting.name } } ? type.collection : nil
    }

    /// The settings, with each field as the template writes it.
    static let settings = [
        (name: "lang", field: "lang: z.string().optional(),"),
        (name: "typography", field: "typography: z.boolean().optional(),"),
        (name: "draft", field: "draft: z.boolean().default(false),"),
    ]

    /// The settings that a site can take: all, or all but `draft` where its entry page would
    /// publish a draft.
    static func settings(sourceDirectory: URL) -> [(name: String, field: String)] {
        let page = try? String(contentsOf: sourceDirectory.appendingPathComponent(entryPagePath), encoding: .utf8)
        return page.map(leavesOutDrafts) == true ? settings : settings.filter { $0.name != "draft" }
    }

    /// Whether a page's code tests the field in a way that leaves an entry out: `!entry.data.draft`,
    /// `data.draft !== true`, or `if (data.draft)`. A comment about drafts isn't enough, and neither is
    /// a badge (`data.draft && …`). A test in another form counts as none: that site then has no
    /// drafts, which is safer than drafts that visitors see.
    static func leavesOutDrafts(_ page: String) -> Bool {
        let code = page.replacingOccurrences(
            of: #"/\*[\s\S]*?\*/|<!--[\s\S]*?-->|(?<![^\s;{}(),])//[^\n]*"#, with: " ", options: .regularExpression)
        return code.range(
            of: #"![\w \t().?]*\.draft\b|\.draft\s*[!=]==?|\bif\s*\([^\n]*\.draft\b"#,
            options: .regularExpression) != nil
    }

    /// The template's first lines of a collection's fields.
    private static let fieldsStart = "\n  schema: z.object({\n    ...socialFields,\n"

    /// What one pass did.
    struct Outcome: Equatable {
        /// Whether the file was changed.
        var changed = false
        /// Each collection that still refuses a setting, because this step can't change it, with the
        /// fields to add: "events (`lang: z.string().optional(),`)". One that can't be read isn't
        /// here, because nothing is known about its fields.
        var without: [String] = []
    }

    /// `contents` with the fields in each collection that can take them. The same text when there
    /// is none.
    static func updating(
        _ contents: String, settings: [(name: String, field: String)] = settings
    ) -> String {
        let declared = FrontmatterSchemaReader.collections(fromContentConfig: contents)
        return collections.reduce(into: contents) { contents, name in
            guard let start = contents.range(of: "\nconst \(name) = defineCollection({\n"),
                  let end = contents.range(of: "\n});\n", range: start.upperBound..<contents.endIndex),
                  // Without its `;` a collection has no end here, and the next one's was found.
                  !contents[start.upperBound..<end.lowerBound].contains("defineCollection("),
                  // From the line break at the end of the first line, which `fieldsStart` can need.
                  case let block = contents.index(before: start.upperBound)..<end.lowerBound,
                  let fields = contents.range(of: fieldsStart, range: block)
            else { return }
            let missing = settings.filter { !(declared[name]?.contains($0.name) ?? contents[block].contains($0.name)) }
            contents.insert(contentsOf: missing.map { "    \($0.field)\n" }.joined(), at: fields.upperBound)
        }
    }

    /// Makes the change to the site whose `Source/` is `sourceDirectory`.
    ///
    /// - Returns: What was done. Empty for a site without the file.
    /// - Throws: The error of a write that failed. The file is then as it was.
    static func apply(sourceDirectory: URL) throws -> Outcome {
        let file = sourceDirectory.appendingPathComponent(configPath)
        guard let contents = try? String(contentsOf: file, encoding: .utf8) else { return Outcome() }
        let settings = settings(sourceDirectory: sourceDirectory)
        let updated = updating(contents, settings: settings)
        if updated != contents { try updated.write(to: file, atomically: true, encoding: .utf8) }
        let without = FrontmatterSchemaReader.declaredCollections(siteDirectory: sourceDirectory).collections
            .filter { collections.contains($0.name) }
            .compactMap { collection -> String? in
                let missing = settings.filter { collection.refusesField($0.name) }
                return missing.isEmpty ? nil
                    : "\(collection.name) (\(missing.map { "`\($0.field)`" }.joined(separator: " ")))"
            }
        return Outcome(changed: updated != contents, without: without)
    }
}
