import Foundation

/// A content collection that a site's own content config declares: its name, where its entries
/// are, and which fields they have (#2675).
///
/// Anglesite's template declares the collections in ``ContentTypeRegistry``. A site from somewhere
/// else can declare any others, or keep one with a known name in another folder. Those are the
/// site's own: ``ContentTypeRegistry/site(siteDirectory:)`` gives each one a descriptor, so the
/// navigator, the entry form and **New** treat it like a built-in type.
public struct DeclaredCollection: Sendable, Equatable {
    /// One field of the collection's schema.
    struct Field: Sendable, Equatable {
        let name: String
        /// The control the entry form shows, or `nil` for a type it has none for (a nested object,
        /// a record). The form leaves that field in the file as it is.
        var kind: ContentTypeField.Kind?
        var isRequired: Bool
        /// The YAML a new entry can start with, or `nil` when no value is known to be valid.
        var starter: String?

        func optional() -> Field {
            var field = self
            field.isRequired = false
            return field
        }

        /// Whether a new entry can have a valid value: the owner enters a URL, a date is the day
        /// the entry is made, and the rest needs a starter.
        var canStart: Bool {
            !isRequired || starter != nil || kind == .url || kind == .datetime
        }
    }

    /// What is known about the collection's fields.
    enum Schema: Sendable, Equatable {
        /// The collection has no schema, so an entry can have any fields.
        case none
        /// The schema is written in a way that ``FrontmatterSchemaReader`` doesn't read.
        case unreadable
        /// The fields read, in order. `isComplete` is `false` when the schema has more.
        case fields([Field], isComplete: Bool)
    }

    /// The name the site gives the collection, as in `getCollection("projects")`.
    public let name: String
    /// The folder the entries are in, relative to the site's `Source/`, or `nil` when an entry is
    /// not a file of its own.
    public let directory: String?
    /// The loader's file patterns, relative to `directory`. None means every entry file.
    let patterns: [String]
    let schema: Schema

    /// Whether the site brought this collection itself. A name Anglesite knows, in the folder it
    /// knows it by, isn't: those keep working as they do on a site made with Anglesite.
    var isSiteOwn: Bool {
        guard let directory else { return false }
        return !ContentScanner.knownCollections.contains(name) || directory != "src/content/\(name)"
    }

    /// Whether the entry form can show the collection's fields. Without a schema that was read, an
    /// entry gets the plain title and description form.
    public var hasReadableFields: Bool {
        if case .fields(let fields, _) = schema { return !fields.isEmpty }
        return false
    }

    /// The required fields that Anglesite has no valid first value for, so it can't make a new
    /// entry. A field name, or an empty list when it can.
    public var fieldsBlockingNewEntry: [String] {
        guard case .fields(let fields, _) = schema else { return [] }
        return fields.filter { !$0.canStart }.map(\.name)
    }

    /// Whether Anglesite can make an entry that the site's build accepts.
    public var canCreateEntry: Bool {
        guard newEntryPath(slug: "entry") != nil, fieldsBlockingNewEntry.isEmpty else { return false }
        switch schema {
        case .none: return true
        case .unreadable: return false
        case .fields(_, let isComplete): return isComplete
        }
    }

    /// Whether the file at `path` (relative to `Source/`) is an entry of this collection.
    func contains(_ path: String) -> Bool {
        guard let relative = pathInDirectory(path) else { return false }
        return ContentScanner.isEntryFile(relative) && ContentGlob.matches(relative, patterns: patterns)
    }

    /// The id Astro gives the entry at `path`, which its pages use as the address: the path in the
    /// collection's folder without the extension, each part in lowercase with hyphens, and without
    /// a last `index`.
    func entryID(_ path: String) -> String {
        let relative = pathInDirectory(path) ?? path
        let parts = (relative as NSString).deletingPathExtension.split(separator: "/").map { part in
            String(String.UnicodeScalarView(part.lowercased().unicodeScalars.compactMap { scalar in
                if scalar == " " { return "-" }
                let isKept = scalar == "-" || scalar == "_" || scalar.properties.isAlphabetic
                    || scalar.properties.numericType != nil
                return isKept ? scalar : nil
            }))
        }
        return (parts.count > 1 && parts.last == "index" ? parts.dropLast() : parts[...]).joined(separator: "/")
    }

    /// Where a new entry goes, or `nil` when the collection's patterns take no file there.
    func newEntryPath(slug: String) -> String? {
        guard let directory else { return nil }
        return ["md", "mdx", "mdoc", "markdown"].map { "\(directory)/\(slug).\($0)" }.first(where: contains)
    }

    private func pathInDirectory(_ path: String) -> String? {
        guard let directory, path.hasPrefix(directory + "/") else { return nil }
        return String(path.dropFirst(directory.count + 1))
    }

    /// `caseStudies` and `case-studies` as `Case studies`.
    var displayName: String {
        var words = ""
        for character in name {
            if character == "-" || character == "_" {
                words.append(" ")
            } else if character.isUppercase, let last = words.last, last.isLowercase || last.isNumber {
                words += " " + character.lowercased()
            } else {
                words.append(character)
            }
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The form fields: those with a control, then the body. Without a readable schema, only the
    /// title, which every entry can have.
    var formFields: [ContentTypeField] {
        var fields: [ContentTypeField]
        if case .fields(let declared, _) = schema {
            fields = declared.compactMap { field in
                field.kind.map { ContentTypeField(field.name, $0, required: field.isRequired) }
            }
        } else {
            fields = [ContentTypeField("title", .string, required: true)]
        }
        // The body has no key in the file, so any name that isn't a field's will do.
        let body = ["body", "content", "markdown body"].first { name in !fields.contains { $0.name == name } }
        fields.append(ContentTypeField(body ?? "markdown body", .markdown))
        return fields
    }

    /// The text of a new entry: the title, the required fields, and `draft` where the schema has
    /// it. An optional field gets no line, so the site's own default applies.
    ///
    /// - Parameters:
    ///   - title: The title the owner typed, written to the schema's title field.
    ///   - slug: The new entry's file name, for a schema that also keeps it as a field.
    ///   - now: When the entry is made, for required dates.
    ///   - fieldValues: The values the owner entered, by field name (required URLs).
    func newEntryText(title: String, slug: String, now: Date, fieldValues: [String: String]) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func quoted(_ text: String) -> String { "\"\(ContentScaffold.escapeYAML(text))\"" }

        var lines: [String] = []
        if case .fields(let fields, _) = schema {
            for field in fields {
                let isTitle = ContentTypeDescriptor.titleLikeFieldNames.contains(field.name) && field.kind == .string
                if field.name == "draft", field.kind == .bool || field.kind == .optionalBool {
                    lines.append("draft: true")
                } else if isTitle, field.isRequired || !title.isEmpty {
                    lines.append("\(field.name): \(quoted(title))")
                } else if let value = fieldValues[field.name], !value.isEmpty {
                    lines.append("\(field.name): \(quoted(value))")
                } else if field.isRequired {
                    switch field.kind {
                    case .datetime: lines.append("\(field.name): \(formatter.string(from: now))")
                    case .string where field.name == "slug": lines.append("slug: \(quoted(slug))")
                    default: lines.append("\(field.name): \(field.starter ?? quoted(""))")
                    }
                }
            }
        } else {
            lines.append("title: \(quoted(title))")
        }
        return "---\n" + lines.map { $0 + "\n" }.joined() + "---\n\nWrite here.\n"
    }
}

extension ContentTypeRegistry {
    /// The content types of one site: the built-in ones and the collections the site brought
    /// itself (#2675). Reads the site's content config, so call it off the main actor.
    ///
    /// - Parameter siteDirectory: The site's `Source/`.
    /// - Returns: The built-in catalog when the site declares nothing else.
    public static func site(siteDirectory: URL) -> ContentTypeRegistry {
        var registry = ContentTypeRegistry()
        for collection in FrontmatterSchemaReader.declaredCollections(siteDirectory: siteDirectory).collections
        where collection.isSiteOwn {
            // A collection can have a built-in type's id (`event`, whose collection is `events`).
            let isTaken = registry.descriptor(id: collection.name) != nil
            registry.register(ContentTypeDescriptor(
                id: isTaken ? "\(collection.name)-collection" : collection.name,
                displayName: collection.displayName,
                storage: .collection(collection.name),
                fields: collection.formFields,
                projections: ContentTypeProjections(microformat: "", microformatProperties: [:], schemaType: nil),
                declaration: collection))
        }
        return registry
    }

    /// The types to offer for a new entry: the ones the site's content config declares, because no
    /// page reads an entry of any other. Every type when the config is missing or can't be read
    /// in full.
    ///
    /// - Parameter siteDirectory: The site's `Source/`. Read off the main actor.
    public static func newEntryTypes(siteDirectory: URL) -> [ContentTypeDescriptor] {
        let config = FrontmatterSchemaReader.declaredCollections(siteDirectory: siteDirectory)
        let types = site(siteDirectory: siteDirectory).all.filter { $0.collection != nil }
        guard config.isComplete, !config.collections.isEmpty else { return types }
        let builtIn = Set(config.collections.filter { !$0.isSiteOwn }.map(\.name))
        return types.filter { type in
            type.declaration != nil || type.collection.map(builtIn.contains) == true
        }
    }
}
