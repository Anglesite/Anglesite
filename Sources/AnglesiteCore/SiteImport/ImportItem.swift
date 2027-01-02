import Foundation

/// A problem encountered during import, e.g. unreadable JSON or missing markdown conversion.
public struct ImportProblem: Codable, Sendable, Equatable {
    /// What a write problem cost the new site, so the import summary can say what it means to
    /// the owner instead of quoting `message` (#2292, #2475 review). Extraction problems found
    /// before any write leave it `nil`.
    public enum Kind: String, Codable, Sendable {
        /// A post or page file wasn't written.
        case postNotSaved
        /// An image wasn't copied into the site; the post was saved and still points at the
        /// old site's image.
        case imageNotCopied
        /// A file that the text has a link to, such as a PDF, wasn't copied into the site; the link
        /// still opens it on the old site.
        case fileNotCopied
        /// The import's redirects weren't merged into `redirects.json`, so old links may not
        /// reach the new pages.
        case redirectsNotSaved
        /// The imported site name and settings weren't written to `.site-config`.
        case settingsNotSaved
        /// The old site's menu wasn't written, so the new site shows the links to its first pages.
        case menuNotSaved
        /// A part of the page isn't in the export file. The rest of the page comes.
        case partMissing
    }

    /// The URL where the problem occurred.
    public var sourceURL: String
    /// A human-readable message describing the problem.
    public var message: String
    /// What the problem cost the new site; `nil` for an extraction problem, and in a report
    /// saved before this field existed.
    public var kind: Kind?

    /// Initializes an ImportProblem with a source URL and message.
    public init(sourceURL: String, message: String, kind: Kind? = nil) {
        self.sourceURL = sourceURL
        self.message = message
        self.kind = kind
    }
}

/// An item to import: a post, page, or other content with metadata and markdown.
public struct ImportItem: Sendable, Equatable {
    /// The provenance of the item (which extraction rung produced it).
    public enum Rung: String, Codable, Sendable {
        case wpREST = "wp-rest"
        case feed
        case microformats
        case readability
        case wxr
        /// EmDash's content export, converted from Portable Text (``EmDashRung``, #2051).
        case emdash
    }

    /// A semantic hint about the item's content type.
    public enum Hint: Sendable, Equatable {
        /// A WordPress post.
        case wpPost
        /// A WordPress page.
        case wpPage
        /// A standalone page from a source that isn't WordPress (an EmDash `pages` collection,
        /// #2051) — classified to a page route exactly like ``ImportItem/Hint/wpPage``.
        case page
        /// A short note or status update.
        case note
        /// An article.
        case article
        /// A photo with caption, and what the old site said it shows.
        case photo(image: String, alt: String? = nil)
        /// A bookmark or link.
        case bookmark(of: String)
        /// A like or favorite.
        case like(of: String)
        /// A reply to another post.
        case reply(to: String)
        /// No specific hint.
        case none
    }

    /// The normalized source URL of the item.
    public var sourceURL: String
    /// The item's title, if available.
    public var title: String?
    /// The item's publication date, if available.
    public var published: Date?
    /// The item's language code, if available.
    public var lang: String?
    /// The item's content as Markdown.
    public var markdown: String
    /// The item's excerpt, if available.
    public var excerpt: String?
    /// URLs of images associated with the item.
    public var images: [String]
    /// Addresses of the other files on the old site that the item has links to, such as PDFs.
    public var files: [String]
    /// Tags associated with the item.
    public var tags: [String]
    /// The writer's name as the old site showed it, if available. Never the name that a writer signs in with.
    public var author: String?
    /// Whether this was the home page of the old site, so that it becomes the one of the new site.
    public var isHomePage: Bool
    /// The extraction rung that produced this item.
    public var rung: Rung
    /// A semantic hint about the item's content type.
    public var hint: Hint
    /// Whether the old site asked visitors for a password. Anglesite has no such lock, so this item
    /// must never become something that a visitor can open: a post comes in as a draft, and
    /// ``ClassifiedItem/isLeftOut`` says which items don't come in at all.
    public var hadPassword: Bool

    /// Initializes an ImportItem with metadata and content.
    /// - Parameters:
    ///   - sourceURL: The normalized source URL of the item, pre-normalized via `ImportSnapshot.normalizeURL`.
    ///   - title: The item's title, if available.
    ///   - published: The item's publication date, if available.
    ///   - lang: The item's language code, if available.
    ///   - markdown: The item's content as Markdown.
    ///   - excerpt: The item's excerpt, if available.
    ///   - images: URLs of images associated with the item.
    ///   - tags: Tags associated with the item.
    ///   - rung: The extraction rung that produced this item.
    ///   - hint: A semantic hint about the item's content type.
    ///   - hadPassword: Whether the old site asked visitors for a password.
    ///   - files: Addresses of the other files on the old site that the item has links to.
    ///   - author: The writer's name as the old site showed it.
    ///   - isHomePage: Whether this was the home page of the old site.
    public init(sourceURL: String, title: String? = nil, published: Date? = nil,
                lang: String? = nil, markdown: String, excerpt: String? = nil,
                images: [String] = [], tags: [String] = [], rung: Rung, hint: Hint,
                hadPassword: Bool = false, files: [String] = [], author: String? = nil,
                isHomePage: Bool = false) {
        self.sourceURL = sourceURL
        self.title = title
        self.published = published
        self.lang = lang
        self.markdown = markdown
        self.excerpt = excerpt
        self.images = images
        self.tags = tags
        self.rung = rung
        self.hint = hint
        self.hadPassword = hadPassword
        self.files = files
        self.author = author
        self.isHomePage = isHomePage
    }
}
