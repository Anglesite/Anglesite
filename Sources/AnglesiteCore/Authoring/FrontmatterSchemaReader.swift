import Foundation

/// Reads `src/content.config.ts` as ground truth for each content collection's declared field
/// names — this is NOT inference (see `ProjectConventionsExtractor` for the inferred fields).
///
/// The reading is `ContentConfigParser`'s: a text scan that knows the usual ways to write a content
/// config, not a TypeScript/Zod parser. Anything it doesn't recognize is left out rather than
/// guessed, matching `Frontmatter.parse`'s "deliberately minimal" precedent.
public enum FrontmatterSchemaReader {
    /// Reads `<siteDirectory>/src/content.config.ts` (or the legacy `src/content/config.ts`) and
    /// returns each collection's declared field names, keyed by collection name. A missing or
    /// unreadable config yields `[:]` rather than an error — no declared schema is a normal state
    /// (callers fall back to inferred conventions), not a failure to surface.
    public static func read(siteDirectory: URL) -> [String: [String]] {
        guard let source = contentConfigFile(siteDirectory: siteDirectory)?.source else { return [:] }
        return collections(fromContentConfig: source)
    }

    /// Every collection the site's content config declares, in declaration order — including
    /// ones whose schema is imported rather than an inline `z.object({...})` (which
    /// ``read(siteDirectory:)`` leaves out because it has no fields to report). This is the
    /// "is this collection wired up at all?" question ``PostCollectionResolver`` asks (#1716).
    /// A missing or unreadable config yields `[]`.
    public static func declaredCollectionNames(siteDirectory: URL) -> [String] {
        guard let source = contentConfigFile(siteDirectory: siteDirectory)?.source else { return [] }
        return collectionNames(fromContentConfig: source)
    }

    /// The names content-config source text exports in `collections`, in order, regardless of
    /// schema shape. A name can differ from its constant's: `{ blog: blogCollection }` is `blog`.
    /// Without a readable export, the names of the `defineCollection(` constants.
    public static func collectionNames(fromContentConfig source: String) -> [String] {
        ContentConfigParser(source: source).parse().collections.map(\.name)
    }

    /// Everything the site's content config says about its collections, with schemas followed into
    /// the site's own modules (#2675). Empty and complete when the site has no config.
    static func declaredCollections(siteDirectory: URL) -> ContentConfigParser.Result {
        guard let config = contentConfigFile(siteDirectory: siteDirectory) else { return .init() }
        return ContentConfigParser(
            source: config.source, loadModule: moduleLoader(for: config.url, siteDirectory: siteDirectory)
        ).parse()
    }

    /// The site's content config: Astro 5's `src/content.config.*`, else the legacy
    /// `src/content/config.*` location (Astro 2–4, still honored by Astro 5). `nil` when neither
    /// exists or can't be read as UTF-8.
    private static func contentConfigFile(siteDirectory: URL) -> (url: URL, source: String)? {
        for relative in ["src/content.config", "src/content/config"] {
            for ext in ["ts", "mts", "js", "mjs"] {
                let url = siteDirectory.appendingPathComponent("\(relative).\(ext)")
                if let source = try? String(contentsOf: url, encoding: .utf8) { return (url, source) }
            }
        }
        return nil
    }

    /// Reads a module the config at `configURL` imports from. Only a relative import inside the
    /// site is followed; a package import (`astro/zod`) or a path that climbs out of the site is
    /// left unread rather than guessed.
    private static func moduleLoader(for configURL: URL, siteDirectory: URL) -> (String) -> String? {
        let configDirectory = configURL.deletingLastPathComponent()
        let siteRoot = siteDirectory.standardizedFileURL.path
        return { specifier in
            guard specifier.hasPrefix("./") || specifier.hasPrefix("../") else { return nil }
            let base = configDirectory.appendingPathComponent(specifier).standardizedFileURL
            guard base.path.hasPrefix(siteRoot + "/") else { return nil }
            for candidate in [base, base.appendingPathExtension("ts")] {
                if let source = try? String(contentsOf: candidate, encoding: .utf8) { return source }
            }
            return nil
        }
    }

    /// One collection's declared field names, also following a schema imported from a sibling
    /// module — the template's `notes`/`articles` use `schema: notesSchema` from
    /// `src/lib/content-schemas.ts`, which ``read(siteDirectory:)`` leaves out. Used to ask "does
    /// this site's schema accept key X?" before writing an optional key into a `.strict()`
    /// collection (#2566): an existing site's config predates fields added to the registry later,
    /// and the app adds only some of them to it, where it can (`EntrySettingsMigration`).
    /// `nil` when the schema can't be read (no config, no such collection, or a shape this scan
    /// doesn't recognize) — callers treat that as "not declared".
    public static func declaredFields(forCollection collection: String, siteDirectory: URL) -> [String]? {
        guard let config = contentConfigFile(siteDirectory: siteDirectory) else { return nil }
        return declaredFields(
            forCollection: collection, inContentConfig: config.source,
            loadModule: moduleLoader(for: config.url, siteDirectory: siteDirectory))
    }

    /// Which of `names` stop the build when one collection's entries have them. Not the opposite of
    /// ``declaredFields(forCollection:siteDirectory:)``: a schema that takes other fields too gives
    /// none here, and neither does one that can't be read to its end.
    ///
    /// - Parameters:
    ///   - names: The field names to look for.
    ///   - collection: The collection's name in the site's content config.
    ///   - siteDirectory: The site's `Source/`.
    /// - Returns: The names that the collection's schema surely refuses.
    public static func refusedFields(
        _ names: Set<String>, inCollection collection: String, siteDirectory: URL
    ) -> Set<String> {
        guard let declared = declaredCollections(siteDirectory: siteDirectory).collections
            .first(where: { $0.name == collection }) else { return [] }
        return names.filter(declared.refusesField)
    }

    /// The text-only half of ``declaredFields(forCollection:siteDirectory:)``: `loadModule` returns
    /// the source of a module the config imports from. A renamed import (`a as b`), a schema built
    /// some way `ContentConfigParser` doesn't read, or one with no readable keys yields `nil`.
    static func declaredFields(
        forCollection collection: String, inContentConfig source: String,
        loadModule: @escaping (String) -> String?
    ) -> [String]? {
        fieldNames(
            of: ContentConfigParser(source: source, loadModule: loadModule).parse(only: collection))[collection]
    }

    /// Extracts collection-name → field-name lists from content-config source text. Split out
    /// from ``read(siteDirectory:)`` so the text scan is unit-testable without a site on disk.
    /// Collections whose schema isn't in this text as a `z.object({...})` are omitted (left out
    /// rather than guessed) — and so is one whose `z.object` block yields no field names at all,
    /// e.g. `z.object({ ...sharedFields })` with `sharedFields` from another file: reporting `[]`
    /// would claim the schema has no fields, which is a guess, not a reading. Every entry in the
    /// result is therefore non-empty, so a `[name]` lookup answers "was this schema read?" with a
    /// plain `nil` check (#1716).
    public static func collections(fromContentConfig source: String) -> [String: [String]] {
        fieldNames(of: ContentConfigParser(source: source).parse())
    }

    private static func fieldNames(of config: ContentConfigParser.Result) -> [String: [String]] {
        config.collections.reduce(into: [:]) { result, collection in
            guard case .fields(let fields, _) = collection.schema, !fields.isEmpty else { return }
            result[collection.name] = fields.map(\.name)
        }
    }
}
