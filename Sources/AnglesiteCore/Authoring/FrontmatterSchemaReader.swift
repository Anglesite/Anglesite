import Foundation

/// Reads `src/content.config.ts` as ground truth for each content collection's declared field
/// names — this is NOT inference (see `ProjectConventionsExtractor` for the inferred fields).
///
/// This is a lightweight text scan, not a TypeScript/Zod parser: it recognizes the site
/// template's consistent shape (`const NAME = defineCollection({ ..., schema: z.object({...}) })`
/// — see `Resources/Template/src/content.config.ts`) and extracts top-level `key: z....` field
/// names inside the `z.object({...})` block. Anything it doesn't recognize is left out rather
/// than guessed, matching `Frontmatter.parse`'s "deliberately minimal" precedent.
public enum FrontmatterSchemaReader {
    /// Reads `<siteDirectory>/src/content.config.ts` (or the legacy `src/content/config.ts`) and
    /// returns each collection's declared field names, keyed by collection name. A missing or
    /// unreadable config yields `[:]` rather than an error — no declared schema is a normal state
    /// (callers fall back to inferred conventions), not a failure to surface.
    public static func read(siteDirectory: URL) -> [String: [String]] {
        guard let source = contentConfigSource(siteDirectory: siteDirectory) else { return [:] }
        return collections(fromContentConfig: source)
    }

    /// Every collection the site's content config declares, in declaration order — including
    /// ones whose schema is imported rather than an inline `z.object({...})` (which
    /// ``read(siteDirectory:)`` leaves out because it has no fields to report). This is the
    /// "is this collection wired up at all?" question ``PostCollectionResolver`` asks (#1716).
    /// A missing or unreadable config yields `[]`.
    public static func declaredCollectionNames(siteDirectory: URL) -> [String] {
        guard let source = contentConfigSource(siteDirectory: siteDirectory) else { return [] }
        return collectionNames(fromContentConfig: source)
    }

    /// Declaration-order names of every `const NAME = defineCollection(` in content-config source
    /// text, regardless of schema shape.
    public static func collectionNames(fromContentConfig source: String) -> [String] {
        source.matches(of: declarationPattern).map { String($0.output.1) }
    }

    /// The site's content config source: Astro 5's `src/content.config.ts`, else the legacy
    /// `src/content/config.ts` location (Astro 2–4, still honored by Astro 5). `nil` when neither
    /// exists or can't be read as UTF-8.
    private static func contentConfigSource(siteDirectory: URL) -> String? {
        contentConfigFile(siteDirectory: siteDirectory)?.source
    }

    /// ``contentConfigSource(siteDirectory:)`` plus the file it came from, so an import in it can
    /// be resolved relative to that file.
    private static func contentConfigFile(siteDirectory: URL) -> (url: URL, source: String)? {
        for relative in ["src/content.config.ts", "src/content/config.ts"] {
            let url = siteDirectory.appendingPathComponent(relative)
            if let source = try? String(contentsOf: url, encoding: .utf8) { return (url, source) }
        }
        return nil
    }

    /// One collection's declared field names, also following a schema imported from a sibling
    /// module — the template's `notes`/`articles` use `schema: notesSchema` from
    /// `src/lib/content-schemas.ts`, which ``read(siteDirectory:)`` leaves out. Used to ask "does
    /// this site's schema accept key X?" before writing an optional key into a `.strict()`
    /// collection (#2566): an existing site's config predates fields added to the registry later,
    /// and the app never rewrites it. `nil` when the schema can't be read (no config, no such
    /// collection, or a shape this scan doesn't recognize) — callers treat that as "not declared".
    public static func declaredFields(forCollection collection: String, siteDirectory: URL) -> [String]? {
        guard let config = contentConfigFile(siteDirectory: siteDirectory) else { return nil }
        let configDirectory = config.url.deletingLastPathComponent()
        let siteRoot = siteDirectory.standardizedFileURL.path
        return declaredFields(forCollection: collection, inContentConfig: config.source) { specifier in
            // Only a relative import inside the site is followed; a package import (`astro/zod`)
            // or a path that climbs out of the site is left unread rather than guessed.
            guard specifier.hasPrefix("./") || specifier.hasPrefix("../") else { return nil }
            let base = configDirectory.appendingPathComponent(specifier).standardizedFileURL
            guard base.path.hasPrefix(siteRoot + "/") else { return nil }
            for candidate in [base, base.appendingPathExtension("ts")] {
                if let source = try? String(contentsOf: candidate, encoding: .utf8) { return source }
            }
            return nil
        }
    }

    /// The text-only half of ``declaredFields(forCollection:siteDirectory:)``: an inline
    /// `z.object({...})` schema reads as in ``collections(fromContentConfig:)``; otherwise a bare
    /// `schema: IDENT` is traced through `import { IDENT } from "SPECIFIER"` to
    /// `export const IDENT = z.object({...})` in the source `loadModule` returns for SPECIFIER.
    /// A renamed import (`a as b`), a schema built any other way, or one with no readable keys
    /// yields `nil`.
    static func declaredFields(
        forCollection collection: String, inContentConfig source: String,
        loadModule: (String) -> String?
    ) -> [String]? {
        if let inline = collections(fromContentConfig: source)[collection] { return inline }
        guard let identifier = importedSchemaIdentifier(forCollection: collection, in: source),
              let specifier = importSpecifier(of: identifier, in: source),
              let moduleSource = loadModule(specifier),
              let match = moduleSource.range(
                of: "export\\s+const\\s+\(identifier)\\s*=\\s*z\\.object\\(", options: .regularExpression)
        else { return nil }
        let openParenIndex = moduleSource.index(before: match.upperBound)
        guard let schemaBody = balancedSubstring(in: moduleSource, openIndex: openParenIndex, open: "(", close: ")")
        else { return nil }
        let fields = fieldNames(in: schemaBody)
        return fields.isEmpty ? nil : fields
    }

    /// The identifier in `schema: IDENT` inside `collection`'s `defineCollection(...)` call, or
    /// `nil` when its schema is written some other way (e.g. inline `z.object`).
    private static func importedSchemaIdentifier(forCollection collection: String, in source: String) -> String? {
        for match in source.matches(of: declarationPattern) where match.output.1 == collection {
            let openParenIndex = source.index(before: match.range.upperBound)
            guard let body = balancedSubstring(in: source, openIndex: openParenIndex, open: "(", close: ")"),
                  let schema = body.firstMatch(of: schemaIdentifierPattern)
            else { return nil }
            return String(schema.output.1)
        }
        return nil
    }

    /// The module specifier of the named import that brings `identifier` into scope, or `nil`.
    private static func importSpecifier(of identifier: String, in source: String) -> String? {
        for match in source.matches(of: namedImportPattern) {
            let names = match.output.1.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if names.contains(identifier) { return String(match.output.2) }
        }
        return nil
    }

    /// Extracts collection-name → field-name lists from content-config source text. Split out
    /// from ``read(siteDirectory:)`` so the text scan is unit-testable without a site on disk.
    /// Collections whose declaration doesn't match the template's `defineCollection` +
    /// `z.object({...})` shape are omitted (left out rather than guessed) — and so is one whose
    /// `z.object` block yields no field names at all, e.g. `z.object({ ...sharedFields })`
    /// composed entirely from spreads: reporting `[]` would claim the schema has no fields, which
    /// is a guess, not a reading. Every entry in the result is therefore non-empty, so a `[name]`
    /// lookup answers "was this schema read?" with a plain `nil` check (#1716).
    public static func collections(fromContentConfig source: String) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for block in collectionBlocks(in: source) {
            let fields = fieldNames(in: block.schemaBody)
            guard !fields.isEmpty else { continue }
            result[block.name] = fields
        }
        return result
    }

    // MARK: - Parsing

    private struct CollectionBlock {
        let name: String
        let schemaBody: String
    }

    private static var declarationPattern: Regex<(Substring, Substring)> {
        #/const\s+(\w+)\s*=\s*defineCollection\(/#.matchingSemantics(.unicodeScalar)
    }
    /// `schema: IDENT` followed by `,` or `}` — a bare identifier, so `schema: z.object(` never
    /// matches (the `.` after `z` fails the terminator).
    private static var schemaIdentifierPattern: Regex<(Substring, Substring)> {
        #/schema:\s*(\w+)\s*[,}]/#.matchingSemantics(.unicodeScalar)
    }
    /// `import { a, b } from "specifier"` (single or double quotes; type-only and default imports
    /// don't match).
    private static var namedImportPattern: Regex<(Substring, Substring, Substring)> {
        #/import\s*\{([^}]*)\}\s*from\s*["']([^"']+)["']/#.matchingSemantics(.unicodeScalar)
    }
    /// Matches field names: this flat regex is not nesting-aware, so a hypothetical nested `z.object({...})`
    /// would have its inner keys over-included alongside the top-level keys (expected for current templates).
    private static var fieldPattern: Regex<(Substring, Substring)> {
        #/(\w+):\s*z\./#.matchingSemantics(.unicodeScalar)
    }

    private static func collectionBlocks(in source: String) -> [CollectionBlock] {
        var blocks: [CollectionBlock] = []
        for match in source.matches(of: declarationPattern) {
            let name = String(match.output.1)
            // `match.range.upperBound` sits right after the "defineCollection(" we just matched —
            // step back one character to land ON that opening paren.
            let openParenIndex = source.index(before: match.range.upperBound)
            guard let body = balancedSubstring(in: source, openIndex: openParenIndex, open: "(", close: ")"),
                  let schemaKeywordRange = body.range(of: "z.object(")
            else { continue }
            let schemaOpenIndex = body.index(before: schemaKeywordRange.upperBound)
            guard let schemaBody = balancedSubstring(in: body, openIndex: schemaOpenIndex, open: "(", close: ")")
            else { continue }
            blocks.append(CollectionBlock(name: name, schemaBody: schemaBody))
        }
        return blocks
    }

    private static func fieldNames(in schemaBody: String) -> [String] {
        schemaBody.matches(of: fieldPattern).map { String($0.output.1) }
    }

    /// Starting at `openIndex` (which must be the `open` character), returns the substring
    /// strictly between the matching `open`/`close` pair, honoring nesting. `nil` if the pair
    /// never balances before the string ends.
    private static func balancedSubstring(
        in source: String, openIndex: String.Index, open: Character, close: Character
    ) -> String? {
        guard source[openIndex] == open else { return nil }
        var depth = 0
        var index = openIndex
        let contentStart = source.index(after: openIndex)
        while index < source.endIndex {
            let c = source[index]
            if c == open { depth += 1 }
            else if c == close {
                depth -= 1
                if depth == 0 { return String(source[contentStart..<index]) }
            }
            index = source.index(after: index)
        }
        return nil
    }
}
