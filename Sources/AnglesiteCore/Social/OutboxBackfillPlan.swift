import Foundation

/// Enumerates a site's existing content-collection posts and maps each to the AS2 shape
/// `ActivityPubOutboxBackfill` (#926) needs to backfill into the ActivityPub outbox. Mirrors
/// `SocialPublishPlan`'s filesystem-walk pattern but does NOT apply its "has outbound social
/// work" filter (`SocialPublishPlan.build`'s `guard !targets.isEmpty || !posseTargets.isEmpty`)
/// — every publishable entry qualifies for backfill regardless of outbound links.
///
/// See design doc §4 (`docs/superpowers/specs/2026-07-24-activitypub-outbox-backfill-design.md`)
/// for the collection → AS2 kind mapping table this implements.
public enum OutboxBackfillPlan {
    /// The ActivityStreams object type an entry maps to. Only two of AS2's many types are used:
    /// titled long-form collections become `Article`, everything else (notes, likes, photos,
    /// events, …) degrades to `Note` — the design doc's mapping keeps fediverse rendering
    /// predictable rather than chasing exotic types clients ignore anyway.
    public enum AS2Kind: String, Equatable, Sendable {
        /// Short/untitled content — the safe default every microblogging client renders.
        case note = "Note"
        /// Titled long-form content (`blog`, `articles`, `posts` collections).
        case article = "Article"
    }

    /// A media attachment for the AS2 object, already resolved to an absolute URL against the
    /// site base (relative frontmatter paths would be meaningless to remote AP servers).
    public struct Attachment: Equatable, Sendable {
        /// Absolute URL of the media file.
        public let url: String
        /// MIME type when known; `nil` lets the consumer omit `mediaType` rather than guess.
        public let mediaType: String?
        /// What the picture shows, which a Fediverse server reads as its alt text. `nil` when the
        /// entry doesn't say.
        public let name: String?

        /// Creates an attachment; `mediaType` defaults to `nil` because frontmatter image
        /// fields carry no type information.
        public init(url: String, mediaType: String? = nil, name: String? = nil) {
            self.url = url
            self.mediaType = mediaType
            self.name = name
        }
    }

    /// One publishable content file, pre-shaped for the AS2 outbox: target/review frontmatter is
    /// already folded into `content`, dates parsed, and the canonical URL resolved — so the
    /// consumer (`ActivityPubOutboxBackfill`, #926) does no frontmatter interpretation of its own.
    public struct Entry: Equatable, Sendable {
        /// Project-relative POSIX path of the source file — the stable identity used to dedupe
        /// against already-backfilled objects.
        public let sourceFile: String
        /// The post's public permalink (`EntryAddresses` on the site base); becomes the
        /// AS2 object's `url`/`id` basis.
        public let canonicalURL: URL
        /// The AS2 object type this entry maps to (see ``OutboxBackfillPlan/AS2Kind``).
        public let kind: AS2Kind
        /// AS2 `name` (title); `nil` for collections without a title field (notes, likes, …).
        public let name: String?
        /// Body excerpt (capped at 500 characters), possibly prefixed with the target/review
        /// summary for collections whose target URL isn't a resolvable AP object (design doc D4).
        public let content: String
        /// Publication date from frontmatter; entries dated in the future are filtered out of
        /// the plan entirely, so this is always ≤ the build's reference date.
        public let publishedAt: Date
        /// AS2 `inReplyTo` — populated only for the `replies` collection, whose target genuinely
        /// is another AP-addressable object.
        public let inReplyTo: String?
        /// Image attachments (photos: one; albums: many); empty for all other collections.
        public let attachments: [Attachment]
        /// The whole text in Markdown, with the same summary before it as `content`. What followers
        /// get is made from it (`FediverseText`).
        public let markdown: String
        /// Whether `publishedAt` says when the entry was published. An event's date is the day of the
        /// event, which doesn't tell when the owner wrote about it.
        public let isDatedByPublishing: Bool

        /// Memberwise initializer; `inReplyTo` and `attachments` default to absent since most
        /// collections have neither.
        public init(
            sourceFile: String,
            canonicalURL: URL,
            kind: AS2Kind,
            name: String?,
            content: String,
            publishedAt: Date,
            inReplyTo: String? = nil,
            attachments: [Attachment] = [],
            markdown: String? = nil,
            isDatedByPublishing: Bool = true
        ) {
            self.sourceFile = sourceFile
            self.canonicalURL = canonicalURL
            self.kind = kind
            self.name = name
            self.content = content
            self.publishedAt = publishedAt
            self.inReplyTo = inReplyTo
            self.attachments = attachments
            self.markdown = markdown ?? content
            self.isDatedByPublishing = isDatedByPublishing
        }
    }

    /// The complete backfill work list produced by ``OutboxBackfillPlan/build(projectRoot:siteBase:referenceDate:)``.
    public struct Plan: Equatable, Sendable {
        /// All qualifying entries, sorted by ``Entry/sourceFile`` for deterministic output
        /// (filesystem enumeration order isn't stable across runs or platforms).
        public let entries: [Entry]
        /// The files of the posts that are left out because their date can't be read (#2811), sorted.
        public let filesWithUnreadableDate: [String]
        /// Wraps an already-built entry list — used directly only by tests; production code
        /// goes through `build`.
        public init(entries: [Entry], filesWithUnreadableDate: [String] = []) {
            self.entries = entries
            self.filesWithUnreadableDate = filesWithUnreadableDate
        }
    }

    /// How a collection's "target" frontmatter field (if any) becomes part of the AS2 object.
    private enum TargetTreatment {
        /// No target field on this collection.
        case none
        /// A real AS2 `inReplyTo` property, read from the named frontmatter key.
        case asReplyTo(key: String)
        /// Not a real AS2 property — the target URL is prefixed onto `content` as plain text
        /// (design doc D4: `likeOf`/`bookmarkOf` targets usually aren't resolvable AP objects).
        case asContentPrefix(key: String, label: String)
        /// Reviews (design doc §4: "review text/rating as text") — combines two differently-typed
        /// frontmatter fields (`itemReviewed`: string, `rating`: number) into one content prefix,
        /// degrading gracefully if either is absent rather than requiring both.
        case asReviewSummary(itemKey: String, ratingKey: String)
    }

    private struct CollectionSpec {
        let name: String
        let kind: AS2Kind
        /// Frontmatter key for the AS2 `name` (title); `nil` if this collection has no title field.
        let titleKey: String?
        /// Date frontmatter keys to try, in order (see `PostDate`).
        let dateKeys: [String]
        let target: TargetTreatment
        /// Frontmatter key for a single-image field (photos) or an image-array field (albums);
        /// `nil` for collections with no images.
        let imageKey: String?
        /// Whether `imageKey`'s value is a `.array` (albums) rather than a `.string` (photos).
        let imageIsArray: Bool
        /// See `Entry.isDatedByPublishing`.
        var isDatedByPublishing: Bool { name != "events" }

        init(
            _ name: String, kind: AS2Kind, titleKey: String? = nil, dateKeys: [String],
            target: TargetTreatment = .none, imageKey: String? = nil, imageIsArray: Bool = false
        ) {
            self.name = name
            self.kind = kind
            self.titleKey = titleKey
            self.dateKeys = dateKeys
            self.target = target
            self.imageKey = imageKey
            self.imageIsArray = imageIsArray
        }
    }

    private static let collections: [CollectionSpec] = [
        CollectionSpec("blog", kind: .article, titleKey: "title", dateKeys: ["pubDate"]),
        CollectionSpec("articles", kind: .article, titleKey: "title", dateKeys: ["publishDate"]),
        // Not in the template: the blog of many sites that were imported. Its date is the site's own.
        CollectionSpec("posts", kind: .article, titleKey: "title", dateKeys: ["publishDate", "pubDate", "date"]),
        CollectionSpec("notes", kind: .note, dateKeys: ["publishDate"]),
        CollectionSpec("replies", kind: .note, dateKeys: ["publishDate"], target: .asReplyTo(key: "inReplyTo")),
        CollectionSpec("bookmarks", kind: .note, titleKey: "title", dateKeys: ["publishDate"],
                        target: .asContentPrefix(key: "bookmarkOf", label: "Bookmarked")),
        CollectionSpec("likes", kind: .note, dateKeys: ["publishDate"],
                        target: .asContentPrefix(key: "likeOf", label: "Liked")),
        CollectionSpec("photos", kind: .note, dateKeys: ["publishDate"], imageKey: "image"),
        CollectionSpec("albums", kind: .note, titleKey: "title", dateKeys: ["publishDate"],
                        imageKey: "images", imageIsArray: true),
        CollectionSpec("events", kind: .note, titleKey: "name", dateKeys: ["start"],
                        target: .asContentPrefix(key: "location", label: "Location")),
        CollectionSpec("announcements", kind: .note, titleKey: "title", dateKeys: ["publishDate"]),
        CollectionSpec("reviews", kind: .note, dateKeys: ["publishDate"],
                        target: .asReviewSummary(itemKey: "itemReviewed", ratingKey: "rating")),
    ]

    /// The in-scope collection names (design doc D3, and `posts`) — exposed for a coverage test guarding
    /// against silently dropping one.
    public static var collectionNames: Set<String> { Set(collections.map(\.name)) }

    static let excerptMaxLength = 500

    static func excerpt(_ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > excerptMaxLength else { return trimmed }
        return String(trimmed.prefix(excerptMaxLength)) + "…"
    }

    /// Builds the backfill plan by walking each in-scope collection directory under
    /// `<projectRoot>/src/content/`, parsing frontmatter, filtering drafts/future-dated entries
    /// (same rule as `SocialPublishPlan`) and the ones that aren't public, and mapping each surviving
    /// file to an `Entry`.
    public static func build(
        projectRoot: URL,
        siteBase: URL,
        referenceDate: Date = Date()
    ) -> Plan {
        let addresses = EntryAddresses(projectRoot: projectRoot)
        let contentRoot = projectRoot.appendingPathComponent("src/content", isDirectory: true)
        var entries: [Entry] = []
        var filesWithUnreadableDate: [String] = []

        for spec in collections {
            // The template has no page for `posts`, so without one of the site's own their address
            // would be a guess, and an outbox entry stays when the guess is wrong. This also leaves
            // out the posts that New Post put in this folder before #1716, which no page shows.
            if spec.name == "posts", addresses.folder(ofCollection: spec.name) == nil { continue }

            let collectionRoot = contentRoot.appendingPathComponent(spec.name, isDirectory: true)
            let files = SocialPublishPlan.walk(collectionRoot)
                .filter { SocialPublishPlan.entryExtensions.contains($0.pathExtension.lowercased()) }

            for file in files {
                guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let frontmatter = Frontmatter.parse(source)

                if SocialPublishPlan.isDraft(frontmatter["draft"]) { continue }
                if !isForEveryone(frontmatter["visibility"]) { continue }
                let publishDate = PostDate(in: frontmatter, keys: spec.dateKeys)

                let relPath = SocialPublishPlan.relativePosix(file, from: projectRoot)
                guard let path = addresses.path(ofFile: relPath, frontmatter: frontmatter),
                      let canonical = URL(string: path, relativeTo: siteBase)?.absoluteURL else { continue }
                if publishDate == .unreadable { filesWithUnreadableDate.append(relPath) }
                guard let publishedAt = publishDate.date, publishedAt <= referenceDate else { continue }

                let body = MarkdownFormula.withLaTeX(MarkdownRuby.withBrackets(Frontmatter.body(source))) // followers get no `<ruby>` or `<math>`
                let name = spec.titleKey.flatMap { SocialPublishPlan.string(frontmatter[$0]) }

                var summary: String?
                var inReplyTo: String?
                switch spec.target {
                case .none:
                    break
                case .asReplyTo(let key):
                    inReplyTo = SocialPublishPlan.string(frontmatter[key])
                case .asContentPrefix(let key, let label):
                    if let target = SocialPublishPlan.string(frontmatter[key]) {
                        summary = "\(label): \(target)"
                    }
                case .asReviewSummary(let itemKey, let ratingKey):
                    let item = SocialPublishPlan.string(frontmatter[itemKey])
                    // `Frontmatter.parse` never produces `.number` (it's write-only — see
                    // `FrontmatterValue`'s doc comment); a numeric `rating:` scalar parses as
                    // `.string`, so try both representations rather than only `.number`.
                    var rating: Double?
                    switch frontmatter[ratingKey] {
                    case .number(let value)?:
                        rating = value
                    case .string(let value)?:
                        rating = Double(value)
                    default:
                        break
                    }
                    let parts: [String] = [
                        item.map { "Reviewed: \($0)" },
                        rating.map { "Rating: \(Self.formatRating($0))/5" },
                    ].compactMap { $0 }
                    if !parts.isEmpty { summary = parts.joined(separator: " — ") }
                }
                func withSummary(_ text: String) -> String {
                    [summary, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                }

                var attachments: [Attachment] = []
                if let imageKey = spec.imageKey {
                    if spec.imageIsArray, case let .array(images)? = frontmatter[imageKey] {
                        var descriptions: [String] = []
                        if case let .array(texts)? = frontmatter["imageAlts"] { descriptions = texts }
                        attachments = images.enumerated().compactMap { index, image in
                            attachment(DrawingCopies.picture(for: image, siteDirectory: projectRoot), name: descriptions.indices.contains(index) ? descriptions[index] : nil, siteBase: siteBase)
                        }
                    } else if let image = SocialPublishPlan.string(frontmatter[imageKey]) {
                        let description = SocialPublishPlan.string(frontmatter["imageAlt"])
                        attachments = [attachment(DrawingCopies.picture(for: image, siteDirectory: projectRoot), name: description, siteBase: siteBase)].compactMap { $0 }
                    }
                }

                entries.append(Entry(
                    sourceFile: relPath, canonicalURL: canonical, kind: spec.kind, name: name,
                    content: withSummary(excerpt(body)), publishedAt: publishedAt, inReplyTo: inReplyTo,
                    attachments: attachments,
                    markdown: withSummary(body.trimmingCharacters(in: .whitespacesAndNewlines)),
                    isDatedByPublishing: spec.isDatedByPublishing
                ))
            }
        }

        return Plan(
            entries: entries.sorted { $0.sourceFile < $1.sourceFile },
            filesWithUnreadableDate: filesWithUnreadableDate.sorted())
    }

    /// Whether a file with this `visibility` may go in the outbox, which everyone can read. A post for
    /// contacts never becomes a file, and the pre-deploy check stops one that does. This also leaves
    /// out a file whose owner wrote `private` or `unlisted` by hand. As in the Worker's
    /// `resolveFanOutAddressing`, a value that Anglesite doesn't know counts as not public.
    private static func isForEveryone(_ visibility: FrontmatterValue?) -> Bool {
        switch visibility {
        case nil: true
        case .string(let value)?: ["", "public"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
        default: false
        }
    }

    private static func attachment(_ raw: String, name: String?, siteBase: URL) -> Attachment? {
        guard let url = URL(string: raw, relativeTo: siteBase)?.absoluteURL else { return nil }
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Attachment(url: url.absoluteString, name: name.isEmpty ? nil : name)
    }

    /// Formats a rating without a trailing ".0" for whole numbers (`5` not `5.0`), but keeps a
    /// fractional rating as written (`4.5`).
    private static func formatRating(_ value: Double) -> String {
        guard value.isFinite, value.truncatingRemainder(dividingBy: 1) == 0, let intValue = Int(exactly: value) else {
            return String(value)
        }
        return String(intValue)
    }
}
