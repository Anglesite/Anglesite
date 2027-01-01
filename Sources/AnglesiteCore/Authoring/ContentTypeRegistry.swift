// Sources/AnglesiteCore/Authoring/ContentTypeRegistry.swift
import Foundation

/// The registry of typed content objects (V-1.1, epic #334 / #343).
///
/// A content type is declared **once** as a `ContentTypeDescriptor` and projects three ways —
/// its frontmatter schema (what the editor and Astro content collection see), its microformats2
/// mapping (what Webmention/federation consume), and its schema.org mapping (what search
/// rich-results consume). This is the "one schema, three projections" principle from the pivot
/// plan: there is a single source of truth per type, and downstream consumers read from it.
///
/// This file is **pure value data with no I/O** — it is the vocabulary, not the machinery.
/// Scaffolding (`ContentScaffold`), the content graph (`SiteContentGraph`), per-type editors,
/// and template generation are layered on top in later V-1 tasks (#344–#352); each reads
/// descriptors from here rather than hard-coding type knowledge.

/// One field in a content type's frontmatter schema.
public struct ContentTypeField: Sendable, Equatable {
    /// The shape of a field's value. Maps to an editor control and to a Zod type at the
    /// template layer (#351); kept deliberately small.
    public enum Kind: Sendable, Equatable {
        /// Single-line text.
        case string
        /// A BCP-47 language tag override (e.g. `fr`, `en-US`) for a single entry — stored and
        /// round-tripped identically to `.string`; the only difference is which editor control
        /// renders it (a language picker, added in a later task, instead of a plain text field).
        case language
        /// Multi-line plain text.
        case text
        /// Multi-line rich body.
        case markdown
        /// A boolean flag (e.g. `draft`).
        case bool
        /// A boolean with no default, where a missing key means "use the site's default" and is
        /// distinct from `false` (e.g. `typography`: absent = on, `false` = off, #2566). Renders
        /// as `z.boolean().optional()` (never `.default(false)` like `.bool`), decodes to
        /// `TypedContentEditor.FieldValue.optionalFlag`, and is never scaffolded into new entries.
        case optionalBool
        /// Calendar date, no time.
        case date
        /// ISO 8601 date-time with time + timezone (mf2 `dt-*` properties).
        case datetime
        /// A URL value; required `.url` fields gate the create flow — see
        /// ``ContentTypeDescriptor/requiredURLFields``.
        case url
        /// A site-relative media path.
        case image
        /// What the picture in the entry's `of` field shows, for people who can't see it. Stored as a
        /// string, and never scaffolded: a missing key means that nobody has described the picture yet.
        case imageDescription(of: String)
        /// A numeric value (e.g. a review rating).
        case number
        /// A closed set of allowed string values (e.g. RSVP status: yes/no/maybe/interested).
        /// Backed like `.string` (`TypedContentEditor.FieldValue.text`) — the only difference is
        /// which editor control renders it (a `Picker` over `cases`, instead of a free-text
        /// field) and which Zod expression the template layer generates (`z.enum([...])` instead
        /// of `z.string()`). First declared by the `rsvp` content type's `rsvp` field (#1598).
        case `enum`(cases: [String])
        /// An ordered list of strings (e.g. tags).
        case stringArray
        /// An ordered list of site-relative media paths (e.g. album photos).
        case imageArray
        /// The descriptions of the pictures in the entry's `of` field, in the same order. An empty one
        /// is a picture that nobody has described yet. Never scaffolded, as ``imageDescription(of:)``.
        case imageDescriptionArray(of: String)
        /// A repeating group of small structured records (e.g. h-resume `experience`/`education`
        /// entries) — an ordered list of member fields, each an existing scalar `Kind`. By
        /// convention `fields` excludes `.markdown`, `.stringArray`, `.imageArray`, and nested
        /// `.objectArray` — enforced by review/tests, not the type system, matching this registry's
        /// existing preference for documented invariants over new type machinery. First declared
        /// by the built-in `resume` descriptor's `experience`/`education` fields (#964).
        ///
        /// **Hand-authored keys inside a record are not preserved across an edit.**
        /// `FrontmatterDocument` promises that form-only editing never silently drops a
        /// hand-authored key — but that promise stops at the top level. One level down, inside a
        /// record, `TypedContentEditor.decode`/`encode` only round-trip the member fields declared
        /// here: an extra key a person wrote into one record item survives an *unedited*
        /// round-trip (the whole field is still verbatim), and is dropped the moment that field is
        /// edited through the app, because `encode` re-emits records from `fields` alone.
        /// Accepted for `resume` — but preserving unknown per-record keys needs its own design
        /// (records would have to carry their unparsed extras through the editor), so weigh it
        /// before a second adopter ships.
        case objectArray(fields: [ContentTypeField])

        /// The image field whose pictures a description field describes; `nil` for every other kind.
        public var describedImageField: String? {
            switch self {
            case .imageDescription(let field), .imageDescriptionArray(let field): field
            default: nil
            }
        }
    }

    /// The frontmatter key, exactly as it appears in an entry's YAML. Field-name keys in
    /// ``ContentTypeProjections`` reference these values.
    public let name: String
    /// The value's shape — drives both the editor control and the generated Zod type.
    public let kind: Kind
    /// Whether the projected template schema requires a value. Required fields shape the create
    /// flow (see ``ContentTypeDescriptor/requiredURLFields`` for the `.url` consequence).
    public let required: Bool

    /// Creates a field. The first two parameters are deliberately unlabeled so the built-in
    /// catalog's descriptor declarations read as a compact table.
    public init(_ name: String, _ kind: Kind, required: Bool = false) {
        self.name = name
        self.kind = kind
        self.required = required
    }
}

/// How a content type projects to microformats2 and schema.org. Field-name keys reference
/// `ContentTypeField.name` values on the same descriptor.
public struct ContentTypeProjections: Sendable, Equatable {
    /// The root microformats2 class for instances of this type (e.g. `h-entry`, `h-event`,
    /// `h-review`, `h-card`).
    public let microformat: String

    /// Maps a frontmatter field name → its microformats2 property (e.g. `"title"` → `"p-name"`,
    /// `"publishDate"` → `"dt-published"`, `"body"` → `"e-content"`). Fields absent from this map
    /// carry no mf2 property.
    public let microformatProperties: [String: String]

    /// The schema.org `@type` emitted as JSON-LD (e.g. `Article`, `Event`, `Review`,
    /// `LocalBusiness`). `nil` means this type emits no schema.org node.
    ///
    /// **Object-valued property contract.** Some schema.org properties expect a nested `Thing`
    /// rather than a literal (e.g. `Review.itemReviewed`). A string-typed field mapped to such a
    /// property is emitted by the JSON-LD layer (#347–#351) as a minimal node
    /// `{ "@type": "Thing", "name": <value> }`. This is the settled vocabulary-level contract so
    /// the template layer never has to guess; richer typing can be added per-field later.
    public let schemaType: String?

    /// Creates a projection set; the individual properties document the contract each map carries.
    public init(
        microformat: String,
        microformatProperties: [String: String],
        schemaType: String?
    ) {
        self.microformat = microformat
        self.microformatProperties = microformatProperties
        self.schemaType = schemaType
    }

    /// The raw mf2 property name `@dwk/micropub` stores for `fieldName` — `microformatProperties`
    /// with its mf2 prefix class (`p-`/`e-`/`u-`/`dt-`) stripped. `nil` if `fieldName` has no mf2
    /// mapping (e.g. `draft`, which is derived from the Post Status extension's `post-status`
    /// property rather than its own mf2 property). Used by the Micropub content-sync bridge
    /// (#912) to read a post's raw property map — bare names, no prefix — for a given
    /// `ContentTypeField`.
    public func rawMf2Property(forField fieldName: String) -> String? {
        microformatProperties[fieldName].map(Self.stripMf2Prefix)
    }

    private static func stripMf2Prefix(_ mfProperty: String) -> String {
        for prefix in ["p-", "e-", "u-", "dt-"] where mfProperty.hasPrefix(prefix) {
            return String(mfProperty.dropFirst(prefix.count))
        }
        return mfProperty
    }
}

/// Where instances of a content type live on disk, mirroring the Astro layout `ContentScaffold`
/// already uses: route-addressed pages under `src/pages`, or slug-addressed entries in a content
/// collection under `src/content/<collection>`.
public enum ContentStorage: Sendable, Equatable {
    /// A route-addressed page under `src/pages`.
    case page
    /// A slug-addressed entry in the named content collection under `src/content/<collection>`.
    case collection(String)
    /// One record per site, stored as a data module (not a route, not a collection). The
    /// associated value is the shared slot name; descriptors that share a slot are mutually
    /// exclusive (one identity file per site).
    case singleton(String)
}

/// A registered content type — pure declarative data, no behavior.
public struct ContentTypeDescriptor: Sendable, Equatable, Identifiable {
    /// Stable lowerCamelCase key (e.g. `note`, `article`, `businessProfile`). The registry's key
    /// and the identity used by editors/intents; never localized.
    public let id: String
    /// Human-facing label (e.g. `Business Profile`).
    public let displayName: String
    /// Where instances live on disk — see ``ContentStorage``.
    public let storage: ContentStorage
    /// The frontmatter schema, in declaration order.
    public let fields: [ContentTypeField]
    /// How this type projects to microformats2 and schema.org — see ``ContentTypeProjections``.
    public let projections: ContentTypeProjections
    /// The site's own declaration, for a collection the site brought itself (#2675); `nil` for the
    /// built-in types. Such a type has no microformats2 or schema.org projection, because nothing
    /// says what its fields mean.
    public let declaration: DeclaredCollection?

    /// Creates a descriptor. Pure declarative data — invariants (unique field names, the
    /// `.objectArray` member-kind convention) are enforced by review and tests, not here.
    public init(
        id: String,
        displayName: String,
        storage: ContentStorage,
        fields: [ContentTypeField],
        projections: ContentTypeProjections,
        declaration: DeclaredCollection? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.storage = storage
        self.fields = fields
        self.projections = projections
        self.declaration = declaration
    }

    /// The same type without the fields that `isRefused` picks, for a site whose own schema refuses them.
    func without(fieldsWhere isRefused: (ContentTypeField) -> Bool) -> ContentTypeDescriptor {
        ContentTypeDescriptor(
            id: id, displayName: displayName, storage: storage, fields: fields.filter { !isRefused($0) },
            projections: projections, declaration: declaration)
    }

    /// The field that describes the picture, or the pictures, in the field `imageField`.
    public func descriptionField(forImageField imageField: String) -> ContentTypeField? {
        fields.first { $0.kind.describedImageField == imageField }
    }

    /// The folder this type's entries are in, relative to `Source/`; `nil` for pages and singletons.
    public var entriesDirectory: String? {
        declaration?.directory ?? collection.map { "src/content/\($0)" }
    }

    /// The default collection name for `.collection`-stored types; `nil` for pages.
    public var collection: String? {
        if case let .collection(name) = storage { return name }
        return nil
    }

    /// The shared slot name for `.singleton`-stored types; `nil` otherwise.
    public var singletonSlot: String? {
        if case let .singleton(name) = storage { return name }
        return nil
    }

    /// Field names treated as a type's human-facing title, in no particular order. A built-in
    /// descriptor declares at most one of these; `ContentScaffold` fills whichever it declares from the
    /// caller-supplied title (#386).
    static let titleLikeFieldNames: Set<String> = ["title", "name", "itemReviewed"]

    /// The field carrying this type's human-facing title, or `nil` when it has none. `reply` and
    /// `like` have none — they are identified by their target URL, not by a name — so the create
    /// UI hides the Title row for them and derives a slug from that URL instead (#916).
    public var titleField: ContentTypeField? {
        // A site's own schema can have both a `title` and a `name`, which is then something else.
        fields.first { $0.name == "title" } ?? fields.first { Self.titleLikeFieldNames.contains($0.name) }
    }

    /// Whether this type's title field, if it has one, is required by the schema. `bookmark`'s
    /// `title` is `z.string().optional()` — present, but not required — so the create UI must gate
    /// on this rather than on `titleField != nil` (#1011).
    public var titleIsRequired: Bool {
        titleField?.required ?? false
    }

    /// Whether an entry has a `draft` switch, which Publish and Move to Drafts change.
    public var hasDraftSwitch: Bool {
        fields.contains { $0.name == "draft" && ($0.kind == .bool || $0.kind == .optionalBool) }
    }

    /// Required `.url` fields, in declaration order. The template schemas these project to are
    /// `z.string().url()`, which rejects an empty string, so the create path must collect a value
    /// for each one before writing rather than scaffolding a placeholder (#916).
    public var requiredURLFields: [ContentTypeField] {
        fields.filter { $0.kind == .url && $0.required }
    }
}

/// An ordered, lookup-by-id catalog of content types. Value type so it composes cleanly into the
/// (actor-isolated) graph and the app's environment; built-ins are registered at init and custom
/// types can be added with `register(_:)`.
public struct ContentTypeRegistry: Sendable, Equatable {
    private var byID: [String: ContentTypeDescriptor]
    private var order: [String]
    /// collection name → type id, for `.collection`-stored types only. Built at insert time
    /// so reverse lookups are O(1) and stay in sync with `byID`.
    private var collectionToID: [String: String]
    /// Collections that are not content types but whose entries have a `draft` switch, by name.
    /// The template's `blog` is one: it has no entry form and no place in **New**.
    private var draftSwitchCollections: [String: ContentTypeDescriptor] = [:]

    /// Builds a registry from the given descriptors (default: the built-in catalog). Later
    /// descriptors with a duplicate `id` override earlier ones while keeping first-seen order —
    /// the same last-wins/stable-order contract as `register(_:)`.
    public init(types: [ContentTypeDescriptor] = ContentTypeRegistry.builtIns) {
        byID = [:]
        order = []
        collectionToID = [:]
        for descriptor in types { insert(descriptor) }
    }

    private mutating func insert(_ descriptor: ContentTypeDescriptor) {
        if byID[descriptor.id] == nil { order.append(descriptor.id) }
        // A replaced descriptor may have changed collection; drop any stale reverse entry first.
        if let old = byID[descriptor.id]?.collection { collectionToID.removeValue(forKey: old) }
        byID[descriptor.id] = descriptor
        if let collection = descriptor.collection { collectionToID[collection] = descriptor.id }
    }

    /// Registers (or replaces) a content type. Replacing keeps the type's existing position in
    /// `all`; a new type appends. If two descriptors declare the *same* collection name (under
    /// different ids), the later registration wins the `descriptor(forCollection:)` reverse lookup —
    /// the same last-wins contract as duplicate ids. The built-in catalog has unique collection
    /// names, so this only matters for custom types registered via this method.
    public mutating func register(_ descriptor: ContentTypeDescriptor) {
        insert(descriptor)
    }

    /// The descriptor registered under `id`, or `nil` if none is. O(1).
    public func descriptor(id: String) -> ContentTypeDescriptor? {
        byID[id]
    }

    /// Reverse of `descriptor(id:)`: the `.collection`-stored type whose collection is `collection`.
    public func descriptor(forCollection collection: String) -> ContentTypeDescriptor? {
        guard let id = collectionToID[collection] else { return nil }
        return byID[id]
    }

    /// The type to publish an entry of `collection` with, or `nil` when its entries have no `draft`
    /// switch. Also answers for a collection such as `blog`, which is not a content type.
    public func draftSwitchDescriptor(forCollection collection: String) -> ContentTypeDescriptor? {
        let type = descriptor(forCollection: collection) ?? draftSwitchCollections[collection]
        return type?.hasDraftSwitch == true ? type : nil
    }

    /// Adds a collection that is not a content type, for
    /// ``draftSwitchDescriptor(forCollection:)`` only. ``all`` and
    /// ``descriptor(forCollection:)`` don't have it.
    mutating func addDraftSwitch(_ type: ContentTypeDescriptor) {
        if let collection = type.collection { draftSwitchCollections[collection] = type }
    }

    /// Ids of the `.collection`-stored types, in registration order. Page-stored types are excluded.
    public var collectionBackedTypeIDs: [String] {
        order.compactMap { byID[$0] }.filter { $0.collection != nil }.map(\.id)
    }

    /// Shared built-in registry. Lets value-type consumers resolve types without rebuilding it.
    public static let `default` = ContentTypeRegistry()

    /// All registered types in registration order.
    public var all: [ContentTypeDescriptor] {
        order.compactMap { byID[$0] }
    }

    /// All registered type ids in registration order — the key sequence behind ``all``, without
    /// materializing the descriptors.
    public var ids: [String] { order }
}

// MARK: - Built-in catalog

extension ContentTypeRegistry {
    /// The built-in content types: the personal IndieWeb post types (#344) and the small-business
    /// types (#345), declared as data here in V-1.1. Templates and editors for them land in their
    /// own tasks; this is the shared vocabulary they consume.
    public static let builtIns: [ContentTypeDescriptor] = personalTypes + identityTypes + resumeTypes + businessTypes + identityAndDirectoryTypes

    // MARK: Personal (h-entry family)

    static let personalTypes: [ContentTypeDescriptor] = [note, article, photo, album, bookmark, reply, like, rsvp, checkin, repost]

    static let note = ContentTypeDescriptor(
        id: "note",
        displayName: "Note",
        storage: .collection("notes"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("body", .markdown, required: true),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("tags", .stringArray),
            ContentTypeField("audience", .url),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "body": "e-content",
                "publishDate": "dt-published",
                "tags": "p-category",
            ],
            schemaType: "SocialMediaPosting"
        )
    )

    static let article = ContentTypeDescriptor(
        id: "article",
        displayName: "Article",
        storage: .collection("articles"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("title", .string, required: true),
            ContentTypeField("summary", .text),
            ContentTypeField("body", .markdown, required: true),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("updated", .datetime),
            ContentTypeField("tags", .stringArray),
            ContentTypeField("audience", .url),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "title": "p-name",
                "summary": "p-summary",
                "body": "e-content",
                "publishDate": "dt-published",
                "updated": "dt-updated",
                "tags": "p-category",
            ],
            schemaType: "Article"
        )
    )

    static let photo = ContentTypeDescriptor(
        id: "photo",
        displayName: "Photo",
        storage: .collection("photos"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("image", .image, required: true),
            ContentTypeField("imageAlt", .imageDescription(of: "image")),
            ContentTypeField("caption", .text),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("tags", .stringArray),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "image": "u-photo",
                "caption": "p-summary",
                "publishDate": "dt-published",
                "tags": "p-category",
            ],
            schemaType: "Photograph"
        )
    )

    static let album = ContentTypeDescriptor(
        id: "album",
        displayName: "Album",
        storage: .collection("albums"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("title", .string, required: true),
            ContentTypeField("images", .imageArray, required: true),
            ContentTypeField("imageAlts", .imageDescriptionArray(of: "images")),
            ContentTypeField("body", .markdown),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("tags", .stringArray),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "title": "p-name",
                "images": "u-photo",
                "body": "e-content",
                "publishDate": "dt-published",
                "tags": "p-category",
            ],
            schemaType: "ImageGallery"
        )
    )

    static let bookmark = ContentTypeDescriptor(
        id: "bookmark",
        displayName: "Bookmark",
        storage: .collection("bookmarks"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("bookmarkOf", .url, required: true),
            ContentTypeField("title", .string),
            ContentTypeField("body", .markdown),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("tags", .stringArray),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "bookmarkOf": "u-bookmark-of",
                "title": "p-name",
                "body": "e-content",
                "publishDate": "dt-published",
                "tags": "p-category",
            ],
            schemaType: nil
        )
    )

    static let reply = ContentTypeDescriptor(
        id: "reply",
        displayName: "Reply",
        storage: .collection("replies"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("inReplyTo", .url, required: true),
            ContentTypeField("body", .markdown, required: true),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "inReplyTo": "u-in-reply-to",
                "body": "e-content",
                "publishDate": "dt-published",
            ],
            schemaType: "Comment"
        )
    )

    static let like = ContentTypeDescriptor(
        id: "like",
        displayName: "Like",
        storage: .collection("likes"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("likeOf", .url, required: true),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "likeOf": "u-like-of",
                "publishDate": "dt-published",
            ],
            schemaType: nil
        )
    )

    /// A response to an `h-event` recording attendance intent (yes/no/maybe/interested) — the
    /// IndieWeb RSVP post type (indieweb.org/rsvp). `inReplyTo` names the event being RSVP'd to,
    /// the same `u-in-reply-to` shape `reply` already uses; `rsvp` carries the closed-vocabulary
    /// status. No schema.org projection, matching `reply`/`like` — a terse interaction post, not
    /// structured content (#1598).
    static let rsvp = ContentTypeDescriptor(
        id: "rsvp",
        displayName: "RSVP",
        storage: .collection("rsvps"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("inReplyTo", .url, required: true),
            ContentTypeField("rsvp", .enum(cases: ["yes", "no", "maybe", "interested"]), required: true),
            ContentTypeField("body", .markdown),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "inReplyTo": "u-in-reply-to",
                "rsvp": "p-rsvp",
                "body": "e-content",
                "publishDate": "dt-published",
            ],
            schemaType: nil
        )
    )

    /// A record of physical presence at a place — the IndieWeb check-in post type
    /// (indieweb.org/checkin), Foursquare/Swarm-style. `location` is the venue name as plain
    /// text; `venueUrl` is an optional permalink to the venue (rendered `u-in-reply-to`, the same
    /// mf2 property `reply`/`rsvp` use for their own targets — mf2 has no dedicated "venue link"
    /// property). No schema.org projection, matching `reply`/`like`/`rsvp` (#1598).
    static let checkin = ContentTypeDescriptor(
        id: "checkin",
        displayName: "Check-in",
        storage: .collection("checkins"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("location", .string, required: true),
            ContentTypeField("venueUrl", .url),
            ContentTypeField("body", .markdown),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "location": "p-location",
                "venueUrl": "u-in-reply-to",
                "body": "e-content",
                "publishDate": "dt-published",
            ],
            schemaType: nil
        )
    )

    /// A share of someone else's post, with optional commentary — the IndieWeb repost post type
    /// (indieweb.org/repost). `repostOf` names the reposted entry's URL. No schema.org
    /// projection, matching `reply`/`like`/`rsvp`/`checkin` (#1598). POSSE-eligible via the
    /// existing frontmatter-driven `SocialPublishPlan` pipeline — no new eligibility code needed;
    /// `webmentionTargets` already reads a `repostOf` frontmatter key (a dangling hook from
    /// earlier scaffolding), this descriptor is what finally makes it reachable.
    static let repost = ContentTypeDescriptor(
        id: "repost",
        displayName: "Repost",
        storage: .collection("reposts"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("repostOf", .url, required: true),
            ContentTypeField("body", .markdown),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "repostOf": "u-repost-of",
                "body": "e-content",
                "publishDate": "dt-published",
            ],
            schemaType: nil
        )
    )

    // MARK: Site identity (h-card singletons, #388)

    /// The two representative-h-card types. They share the `"profile"` slot, so a site has at most
    /// one identity — personal or business — enforced at scaffold time by the single slot file.
    static let identityTypes: [ContentTypeDescriptor] = [businessProfile, personalProfile]

    static let businessProfile = ContentTypeDescriptor(
        id: "businessProfile",
        displayName: "Business Profile",
        storage: .singleton("profile"),
        fields: [
            ContentTypeField("name", .string, required: true),
            ContentTypeField("description", .text),
            ContentTypeField("telephone", .string),
            ContentTypeField("email", .string),
            ContentTypeField("streetAddress", .string),
            ContentTypeField("locality", .string),
            ContentTypeField("region", .string),
            ContentTypeField("postalCode", .string),
            ContentTypeField("hours", .stringArray),
            ContentTypeField("url", .url),
        ],
        // `hours` is intentionally unmapped: h-card has no normative opening-hours property, so
        // hours are carried by schema.org (`LocalBusiness.openingHours`) only, not microformats2.
        projections: ContentTypeProjections(
            microformat: "h-card",
            microformatProperties: [
                "name": "p-name",
                "description": "p-note",
                "telephone": "p-tel",
                "email": "u-email",
                "streetAddress": "p-street-address",
                "locality": "p-locality",
                "region": "p-region",
                "postalCode": "p-postal-code",
                "url": "u-url",
            ],
            schemaType: "LocalBusiness"
        )
    )

    static let personalProfile = ContentTypeDescriptor(
        id: "personalProfile",
        displayName: "Personal Profile",
        storage: .singleton("profile"),
        fields: [
            ContentTypeField("name", .string, required: true),
            ContentTypeField("description", .text),
            ContentTypeField("email", .string),
            ContentTypeField("url", .url),
            ContentTypeField("photo", .image),
        ],
        projections: ContentTypeProjections(
            microformat: "h-card",
            microformatProperties: [
                "name": "p-name",
                "description": "p-note",
                "email": "u-email",
                "url": "u-url",
                "photo": "u-photo",
            ],
            schemaType: "Person"
        )
    )

    // MARK: Resume (h-resume singleton, #964)

    static let resumeTypes: [ContentTypeDescriptor] = [resume]

    /// The site owner's professional history — the first built-in user of `.objectArray`
    /// (#1117). A singleton, not a collection: a resume is inherently one-per-site, same
    /// storage shape as the identity types above (but its own `"resume"` slot, so it coexists
    /// with either `businessProfile` or `personalProfile` rather than competing for `"profile"`).
    ///
    /// `experience`/`education` carry no entry in `microformatProperties` — mf2 has no flat
    /// property for a repeating structured record. `Hresume.astro` nests each row as its own
    /// `p-experience h-event` / `p-education h-event` compound microformat instead, the same way
    /// `businessProfile.hours` above renders outside this projection's flat-property contract.
    ///
    /// Deliberately out of scope: mf2's `p-contact` (nested nested h-card) and `p-affiliation`.
    /// The site's own identity h-card (`personalProfile`/`businessProfile`, rendered by
    /// `Hcard.astro`) already carries the owner's contact info and is discoverable from every
    /// page footer; duplicating it as a nested h-card inside the resume adds real complexity
    /// (the app has no existing "one h-card links to related content" wiring to copy) for a
    /// property mf2 doesn't require a resume to carry.
    static let resume = ContentTypeDescriptor(
        id: "resume",
        displayName: "Resume",
        storage: .singleton("resume"),
        fields: [
            ContentTypeField("name", .string, required: true),
            ContentTypeField("summary", .text, required: true),
            ContentTypeField("experience", .objectArray(fields: [
                ContentTypeField("title", .string, required: true),
                ContentTypeField("organization", .string, required: true),
                ContentTypeField("startDate", .date, required: true),
                ContentTypeField("endDate", .date),
                ContentTypeField("description", .text),
            ])),
            ContentTypeField("education", .objectArray(fields: [
                ContentTypeField("degree", .string, required: true),
                ContentTypeField("institution", .string, required: true),
                ContentTypeField("startDate", .date, required: true),
                ContentTypeField("endDate", .date),
                ContentTypeField("description", .text),
            ])),
            ContentTypeField("skills", .stringArray),
        ],
        projections: ContentTypeProjections(
            microformat: "h-resume",
            microformatProperties: [
                "name": "p-name",
                "summary": "p-summary",
                "skills": "p-skill",
            ],
            schemaType: "Person"
        )
    )

    // MARK: Business (collection types, #345 / §4.1)

    static let businessTypes: [ContentTypeDescriptor] = [announcement, event, review, item]

    static let announcement = ContentTypeDescriptor(
        id: "announcement",
        displayName: "Announcement",
        storage: .collection("announcements"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("title", .string, required: true),
            ContentTypeField("body", .markdown, required: true),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-entry",
            microformatProperties: [
                "title": "p-name",
                "body": "e-content",
                "publishDate": "dt-published",
            ],
            // Not schema.org `SpecialAnnouncement` — that is a COVID-era crisis type requiring
            // crisis-specific properties. A general business announcement is editorial news.
            schemaType: "NewsArticle"
        )
    )

    static let event = ContentTypeDescriptor(
        id: "event",
        displayName: "Event",
        storage: .collection("events"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("name", .string, required: true),
            ContentTypeField("body", .markdown),
            ContentTypeField("start", .datetime, required: true),
            ContentTypeField("end", .datetime),
            ContentTypeField("location", .string),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-event",
            microformatProperties: [
                "name": "p-name",
                "body": "e-content",
                "start": "dt-start",
                "end": "dt-end",
                "location": "p-location",
            ],
            schemaType: "Event"
        )
    )

    static let review = ContentTypeDescriptor(
        id: "review",
        displayName: "Review",
        storage: .collection("reviews"),
        fields: [
            ContentTypeField("lang", .language),
            // String name of the item; the JSON-LD layer wraps it as a `{@type: Thing, name}` node
            // for schema.org `Review.itemReviewed` per the object-valued-property contract on
            // `ContentTypeProjections.schemaType`.
            ContentTypeField("itemReviewed", .string, required: true),
            ContentTypeField("rating", .number, required: true),
            ContentTypeField("body", .markdown),
            ContentTypeField("publishDate", .datetime, required: true),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-review",
            microformatProperties: [
                "itemReviewed": "p-item",
                "rating": "p-rating",
                "body": "e-content",
                "publishDate": "dt-published",
            ],
            schemaType: "Review"
        )
    )

    /// Something the owner sells or offers: a product, a dish, a service or a plan.
    static let item = ContentTypeDescriptor(
        id: "item",
        displayName: "Item",
        storage: .collection("items"),
        fields: [
            ContentTypeField("lang", .language),
            ContentTypeField("name", .string, required: true),
            // Text, not a number: "$4 / $6", "from $80" and "market price" are prices too.
            ContentTypeField("price", .string),
            // The heading that the item is under in the list: "Starters", "Haircuts".
            ContentTypeField("section", .string),
            // The place in the whole list. Items with none come after the numbered ones, by name.
            ContentTypeField("order", .number),
            ContentTypeField("image", .image),
            ContentTypeField("imageAlt", .imageDescription(of: "image")),
            ContentTypeField("body", .markdown),
            ContentTypeField("typography", .optionalBool),
            ContentTypeField("draft", .bool),
        ],
        projections: ContentTypeProjections(
            microformat: "h-product",
            microformatProperties: [
                "name": "p-name",
                "price": "p-price",
                "section": "p-category",
                "image": "u-photo",
                "body": "e-description",
            ],
            // Only the owner knows whether an item is a `Product`, a `MenuItem` or a `Service`, and
            // search engines report a wrong or incomplete one as an error.
            schemaType: nil
        )
    )

    // MARK: Identity and directory (h-card collections, #462)

    static let identityAndDirectoryTypes: [ContentTypeDescriptor] = [member, blogroll]

    static let member = ContentTypeDescriptor(
        id: "member",
        displayName: "Member",
        storage: .collection("members"),
        fields: [
            ContentTypeField("name", .string, required: true),
            ContentTypeField("role", .string),
            ContentTypeField("joinedDate", .date, required: true),
            ContentTypeField("photo", .image),
            ContentTypeField("links", .stringArray),
            ContentTypeField("bio", .markdown),
        ],
        projections: ContentTypeProjections(
            microformat: "h-card",
            microformatProperties: [
                "name": "p-name",
                "role": "p-job-title",
                "photo": "u-photo",
                "links": "u-url",
                "bio": "p-note",
            ],
            schemaType: "Person"
        )
    )

    static let blogroll = ContentTypeDescriptor(
        id: "blogroll",
        displayName: "Blogroll entry",
        storage: .collection("blogroll"),
        fields: [
            ContentTypeField("name", .string, required: true),
            ContentTypeField("url", .url, required: true),
            ContentTypeField("feedURL", .url),
            ContentTypeField("addedDate", .date, required: true),
            ContentTypeField("note", .markdown),
        ],
        projections: ContentTypeProjections(
            microformat: "h-card",
            microformatProperties: [
                "name": "p-name",
                "url": "u-url",
                "note": "p-note",
            ],
            schemaType: nil
        )
    )
}
