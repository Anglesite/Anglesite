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
        /// The length a text can have, counted as JavaScript does.
        var minLength = 0
        var maxLength = Int.max
        /// Whether the schema has a rule for the value that isn't read, so that a value the owner
        /// types could be refused.
        var hasOtherRules = false

        /// Whether the value is a text that `min` and `max` give a length for.
        var isText: Bool { kind == .string || kind == .url }

        func optional() -> Field {
            var field = self
            field.isRequired = false
            return field
        }
    }

    /// The files a loader reads entries from.
    struct EntryFiles: Sendable, Equatable {
        /// `nil` when an entry is not a file of its own.
        let folder: ContentGlob.Folder?
        /// The loader's file patterns, relative to the folder's `base`. None means every entry file.
        var patterns: [String] = []
        /// Whether the site works out the entries' ids itself (`generateId`).
        var hasCustomIDs = false
        /// Whether the loader is written in a way that isn't read, so that its ids can be custom.
        var isLoaderUnread = false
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
    public var directory: String? { files.folder?.directory }
    let files: EntryFiles
    let schema: Schema
    /// Whether an entry with a field that the schema doesn't have stops the site's build.
    var refusesOtherFields = false

    /// The collection `name` as Anglesite's template has it, in its own folder of `src/content/`.
    static func conventional(_ name: String) -> DeclaredCollection {
        let folder = "src/content/\(name)"
        return DeclaredCollection(name: name, files: .init(folder: .init(base: folder, directory: folder)), schema: .none)
    }

    /// Whether the site brought this collection itself. A name Anglesite knows, in the folder it
    /// knows it by, isn't: those keep working as they do on a site made with Anglesite.
    ///
    /// `items` is a common name, and sites had collections of that name before Anglesite did. So one
    /// without the fields that an item of Anglesite's has is the site's own, like any other.
    var isSiteOwn: Bool {
        guard let directory else { return false }
        if !ContentScanner.knownCollections.contains(name) || directory != "src/content/\(name)" { return true }
        guard name == "items", schema != .none else { return false }
        guard case .fields(let fields, _) = schema else { return true }
        return !Set(["name", "price", "section"]).isSubset(of: fields.map(\.name))
    }

    /// Whether the entries' addresses can't be known, because the site works out their ids in code.
    /// The template loads `blog` through a function of its own, which isn't read, so a loader that
    /// isn't read says nothing about a collection that Anglesite knows.
    var hasUnknownIDs: Bool { files.hasCustomIDs && (isSiteOwn || !files.isLoaderUnread) }

    /// Whether an entry with this field stops the site's build. `false` when that isn't sure,
    /// because the schema has more than was read.
    func refusesField(_ name: String) -> Bool {
        refusesOtherFields && isWithoutField(name)
    }

    /// Whether the schema was read in full and has no such field, so no entry has a value for it.
    func isWithoutField(_ name: String) -> Bool {
        guard case .fields(let fields, isComplete: true) = schema else { return false }
        return !fields.contains { $0.name == name }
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
        return fields.filter { !canStart($0) }.map(\.name)
    }

    /// Whether a new entry can have a valid value for `field`: the owner types the title and a URL,
    /// a date is the day the entry is made, and the rest needs a starter.
    private func canStart(_ field: Field) -> Bool {
        guard field.isRequired else { return true }
        if field.starter == "\"\"" ? field.minLength == 0 : field.starter != nil { return true }
        let isFilledIn = field.name == titleFieldName || field.name == "slug" || field.kind == .url || field.kind == .datetime
        return isFilledIn && !field.hasOtherRules && (field.isText || field.kind == .datetime)
    }

    /// The field that a new entry's title goes in. A schema can have both a `title` and a `name`:
    /// the name is then something else, like a client's.
    private var titleFieldName: String? {
        guard case .fields(let fields, _) = schema else { return nil }
        let candidates = fields.filter {
            ContentTypeDescriptor.titleLikeFieldNames.contains($0.name) && $0.kind == .string
        }
        return (candidates.first { $0.name == "title" } ?? candidates.first)?.name
    }

    /// The most characters the title can have, or `nil` when the schema has no limit.
    public var maxTitleLength: Int? {
        guard case .fields(let fields, _) = schema, let title = fields.first(where: { $0.name == titleFieldName }),
              title.maxLength < Int.max else { return nil }
        return title.maxLength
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
        guard let relative = pathInBase(path) else { return false }
        return ContentScanner.isEntryFile(relative) && ContentGlob.matches(relative, patterns: files.patterns)
    }

    /// The id Astro gives the entry at `path`, which its pages use as the address: the path in the
    /// loader's `base` without the extension, each part in lowercase with hyphens, and without a
    /// last `index`. A site with its own `generateId` gives another one, which isn't known here.
    func entryID(_ path: String) -> String {
        let relative = pathInBase(path) ?? path
        let parts = (relative as NSString).deletingPathExtension.split(separator: "/").map { part in
            String(String.UnicodeScalarView(part.lowercased().unicodeScalars.compactMap(Self.slugScalar)))
        }
        return (parts.count > 1 && parts.last == "index" ? parts.dropLast() : parts[...]).joined(separator: "/")
    }

    /// What identifies an entry of this collection in the app (`SiteContentGraph.Post.id`). The
    /// slug alone isn't enough: an entry of another collection can have the same one.
    func identifier(slug: String) -> String { "\(name)/\(slug)" }

    /// The same for the file at `path`, whose frontmatter can give the slug.
    func identifier(path: String, contents: String) -> String {
        if case .string(let slug)? = Frontmatter.parse(contents)["slug"], !slug.isEmpty { return identifier(slug: slug) }
        return identifier(slug: entryID(path))
    }

    /// The `github-slugger` package's rule, which Astro uses.
    private static func slugScalar(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        if scalar == " " { return "-" }
        if scalar == "-" || scalar.properties.isAlphabetic { return scalar }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation: return scalar
        default: return nil
        }
    }

    /// Where a new entry goes, or `nil` when the collection's patterns take no file there. A
    /// collection can want a folder for each entry (`*/index.md`).
    func newEntryPath(slug: String) -> String? {
        guard let directory else { return nil }
        let extensions = ["md", "mdx", "mdoc", "markdown"]
        return (extensions.map { "\(slug).\($0)" } + extensions.map { "\(slug)/index.\($0)" })
            .map { "\(directory)/\($0)" }.first(where: contains)
    }

    /// Whether the entry at `path` has a folder of its own (`one/index.md`), which can also hold
    /// its images.
    func hasOwnFolder(_ path: String) -> Bool {
        let file = path as NSString
        return (file.lastPathComponent as NSString).deletingPathExtension == "index"
            && file.deletingLastPathComponent != directory
    }

    private func pathInBase(_ path: String) -> String? {
        guard let folder = files.folder, path.hasPrefix(folder.directory + "/") else { return nil }
        return folder.base.isEmpty ? path : String(path.dropFirst(folder.base.count + 1))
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
        func quoted(_ text: String) -> String { "\"\(ContentScaffold.escapeYAML(text))\"" }

        var lines: [String] = []
        if case .fields(let fields, _) = schema {
            for field in fields {
                if field.name == "draft", field.kind == .bool || field.kind == .optionalBool {
                    lines.append("draft: true")
                } else if let text = givenText(for: field, title: title, slug: slug, fieldValues: fieldValues) {
                    lines.append("\(field.name): \(quoted(text))")
                } else if field.isRequired, field.kind == .datetime, !field.hasOtherRules {
                    let formatter = ISO8601DateFormatter()
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    lines.append("\(field.name): \(formatter.string(from: now))")
                } else if field.isRequired {
                    lines.append("\(field.name): \(field.starter ?? quoted(""))")
                }
            }
        } else {
            lines.append("title: \(quoted(title))")
        }
        return "---\n" + lines.map { $0 + "\n" }.joined() + "---\n\nWrite here.\n"
    }

    /// Why the schema would refuse the text the owner typed for a new entry, or `nil` when it
    /// wouldn't.
    func lengthProblem(title: String, slug: String, fieldValues: [String: String]) -> String? {
        guard case .fields(let fields, _) = schema else { return nil }
        for field in fields {
            guard let text = givenText(for: field, title: title, slug: slug, fieldValues: fieldValues) else { continue }
            if text.utf16.count > field.maxLength {
                return "The \(field.name) of a new \(name) entry can have at most \(field.maxLength) characters"
            }
            if text.utf16.count < field.minLength {
                return "The \(field.name) of a new \(name) entry needs at least \(field.minLength) characters"
            }
        }
        return nil
    }

    /// The text that comes from the owner for `field` in a new entry: the title, the file name, or
    /// a value typed for the field itself.
    private func givenText(
        for field: Field, title: String, slug: String, fieldValues: [String: String]
    ) -> String? {
        guard field.isText, !field.hasOtherRules else { return nil }
        if field.name == titleFieldName { return field.isRequired || !title.isEmpty ? title : nil }
        if let value = fieldValues[field.name], !value.isEmpty { return value }
        return field.name == "slug" && field.isRequired ? slug : nil
    }
}

extension ContentTypeRegistry {
    /// The content types of one site: the built-in ones and the collections the site brought
    /// itself (#2675). A built-in type has no `draft` field and no picture descriptions where the site's
    /// own collection refuses them, because an entry with one would stop the site's build. Reads the site's content config,
    /// so call it off the main actor.
    ///
    /// - Parameter siteDirectory: The site's `Source/`.
    /// - Returns: The built-in catalog when the site declares nothing else.
    public static func site(siteDirectory: URL) -> ContentTypeRegistry {
        var registry = ContentTypeRegistry()
        for collection in FrontmatterSchemaReader.declaredCollections(siteDirectory: siteDirectory).collections {
            // A collection can have a built-in type's id (`event`, whose collection is `events`).
            let isTaken = registry.descriptor(id: collection.name) != nil
            let type = ContentTypeDescriptor(
                id: isTaken ? "\(collection.name)-collection" : collection.name,
                displayName: collection.displayName,
                storage: .collection(collection.name),
                fields: collection.formFields,
                projections: ContentTypeProjections(microformat: "", microformatProperties: [:], schemaType: nil),
                declaration: collection.isSiteOwn ? collection : nil)
            if collection.isSiteOwn {
                registry.register(type)
            } else if let builtIn = registry.descriptor(forCollection: collection.name) {
                let type = builtIn.without { field in
                    (field.name == "draft" || field.kind.describedImageField != nil) && collection.refusesField(field.name)
                }
                if type.fields != builtIn.fields { registry.register(type) }
            } else {
                registry.addDraftSwitch(type)
            }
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
