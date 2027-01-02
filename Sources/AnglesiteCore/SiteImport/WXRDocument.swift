import Foundation
// XMLParser/XMLParserDelegate live in FoundationXML on non-Darwin platforms
// (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationXML)
import FoundationXML
#endif

/// One `<item>` from a WordPress eXtended RSS (WXR) export — the file WordPress's own "Export"
/// screen and Cloudflare's EmDash Exporter plugin both produce (#1636). `WXRParser` decodes every
/// `<item>` regardless of type or status; filtering to published posts/pages and mapping to
/// ``ImportItem/Hint`` is ``WXRRung``'s job, mirroring how the other rungs keep structural
/// decoding separate from classification.
public struct WXREntry: Sendable, Equatable {
    /// The post/page title (`<title>`), HTML-entity-decoded the same way `WordPressRESTRung`
    /// decodes REST titles.
    public var title: String?
    /// The canonical URL of the post/page (`<link>`).
    public var link: String
    /// WordPress's post type (`<wp:post_type>`): `"post"`, `"page"`, `"attachment"`,
    /// `"nav_menu_item"`, etc.
    public var postType: String
    /// WordPress's publish status (`<wp:status>`): `"publish"`, `"draft"`, `"private"`,
    /// `"trash"`, `"inherit"` (attachments), etc.
    public var status: String
    /// The publish date, parsed from `<wp:post_date_gmt>` (preferred) or `<pubDate>` (fallback)
    /// — `nil` if neither parses. WordPress writes the sentinel `"0000-00-00 00:00:00"` for
    /// `post_date_gmt` on content that was never actually published with a real date.
    public var published: Date?
    /// The rendered post/page body (`<content:encoded>`), unwrapped from its CDATA section.
    public var contentEncoded: String
    /// The rendered excerpt (`<excerpt:encoded>`), unwrapped from its CDATA section — `nil` if
    /// absent or empty.
    public var excerptEncoded: String?
    /// WordPress's own number for the item (`<wp:post_id>`), which a menu uses for its links.
    public var id: String?
    /// The place in a menu, for a `nav_menu_item`.
    public var menuItem: MenuItem?
    /// Whether WordPress asks visitors for a password (`<wp:post_password>`). Such an item has the
    /// status `"publish"` like an open one. The password itself is never kept.
    public var hasPassword: Bool
    /// The writer's name as the old site showed it. `nil` when the file doesn't say, or has only the
    /// name that the writer signs in with, which can be an email address.
    public var author: String?
    /// The names of the post's tags and categories, each once. WordPress's own category for a post
    /// without one isn't here.
    public var tags: [String]
    /// The ``id`` of the post's main picture, which is an item of its own in the file.
    public var mainPictureID: String?
    /// The address of the file, for an item that is a picture or another file (`<wp:attachment_url>`).
    public var attachmentURL: String?
    /// The words that describe the picture, for an item that is one.
    public var pictureDescription: String?
    /// How many comments of visitors the old site showed under the item.
    public var commentCount: Int

    /// What a `nav_menu_item` says about its link (#2945), from its `nav_menu` category, its
    /// `<wp:menu_order>` and its `_menu_item_` values.
    public struct MenuItem: Sendable, Equatable {
        /// The name of the menu that the link is in.
        public var menu: String
        /// The place in the menu, counted through all its levels.
        public var order: Int
        /// The ``WXREntry/id`` of the link that this one is under, or `"0"` at the top.
        public var parent: String
        /// What the link opens: `"post_type"`, `"taxonomy"`, `"post_type_archive"` or `"custom"`.
        public var type: String
        /// The kind of post or list, such as `"page"` or `"category"`.
        public var object: String
        /// The number of the post or list that the link opens.
        public var objectID: String
        /// The address of a `"custom"` link. WordPress leaves it empty for the others.
        public var url: String

        /// A link's place in a menu.
        public init(
            menu: String, order: Int, parent: String, type: String, object: String, objectID: String, url: String
        ) {
            self.menu = menu
            self.order = order
            self.parent = parent
            self.type = type
            self.object = object
            self.objectID = objectID
            self.url = url
        }
    }

    public init(title: String?, link: String, postType: String, status: String,
                published: Date?, contentEncoded: String, excerptEncoded: String?,
                id: String? = nil, menuItem: MenuItem? = nil, hasPassword: Bool = false,
                author: String? = nil, tags: [String] = [], mainPictureID: String? = nil,
                attachmentURL: String? = nil, pictureDescription: String? = nil, commentCount: Int = 0) {
        self.title = title
        self.link = link
        self.postType = postType
        self.status = status
        self.published = published
        self.contentEncoded = contentEncoded
        self.excerptEncoded = excerptEncoded
        self.id = id
        self.menuItem = menuItem
        self.hasPassword = hasPassword
        self.author = author
        self.tags = tags
        self.mainPictureID = mainPictureID
        self.attachmentURL = attachmentURL
        self.pictureDescription = pictureDescription
        self.commentCount = commentCount
    }
}

/// The parsed `<channel>` header of a WXR file: the site-level metadata WordPress's exporter
/// writes once, above the per-item `<item>` elements.
public struct WXRChannel: Sendable, Equatable {
    /// The exporting site's title (`<channel><title>`) — a candidate name for the new package.
    public var title: String?
    /// The exporting site's URL (`<channel><link>`).
    public var link: String?
    /// The site's own line about itself (`<channel><description>`), such as "Pots for every day".
    public var tagline: String?
    /// The names of the site's categories, tags and other lists, by their numbers.
    public var termNames: [String: String]

    public init(title: String?, link: String?, tagline: String? = nil, termNames: [String: String] = [:]) {
        self.title = title
        self.link = link
        self.tagline = tagline
        self.termNames = termNames
    }
}

/// A file couldn't be parsed as WXR — malformed XML, or well-formed XML with no `<channel>`
/// (not a WordPress export at all).
public struct WXRParseError: Error, Equatable {
    public var message: String
    public init(message: String) { self.message = message }
}

/// Parses a WordPress eXtended RSS (WXR) export file into its channel header and item entries
/// (#1636). Pure structural decoding over `Foundation.XMLParser` — no XML library dependency,
/// portable to the Linux `AnglesiteCore` target.
public enum WXRParser {
    /// Parses `data` as a WXR document.
    /// - Parameter data: The raw bytes of the `.xml` export file.
    /// - Returns: The channel header and every `<item>`, in document order.
    /// - Throws: ``WXRParseError`` if the data isn't well-formed XML, or has no `<channel>`.
    public static func parse(_ data: Data) throws -> (channel: WXRChannel, entries: [WXREntry]) {
        let delegate = Delegate()
        let parser = XMLParser(data: WebText.forXMLParser(data))
        parser.delegate = delegate
        guard parser.parse() else {
            let underlying = delegate.parseError ?? parser.parserError
            throw WXRParseError(message: underlying?.localizedDescription ?? "Malformed XML")
        }
        guard delegate.sawChannel else {
            throw WXRParseError(message: "No <channel> element — this doesn't look like a WXR export")
        }
        return (delegate.channel, delegate.entries)
    }

    /// The name that the old site showed for a writer, or `nil` when it isn't a name for visitors:
    /// WordPress shows the sign-in name until the writer chooses another one, and Squarespace has
    /// "Guest User" for an account that is gone.
    static func shownName(_ name: String, login: String, email: String) -> String? {
        let name = decodeHTMLEntities(name).trimmingCharacters(in: .whitespacesAndNewlines)
        let hidden = ["", "guest user", login.lowercased(), email.lowercased()]
        return name.contains("@") || hidden.contains(name.lowercased()) ? nil : name
    }

    /// SQL-datetime format WordPress writes `<wp:post_date_gmt>` in, e.g. `"2024-05-01 10:00:00"`
    /// — always UTC, no timezone marker in the text itself.
    private static let gmtFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// RFC 822 format `<pubDate>` is written in, e.g. `"Wed, 01 May 2024 10:00:00 +0000"`.
    private static let rfc822Formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// Parses `gmtText`/`pubDateText` in that preference order, treating WordPress's
    /// never-published sentinel (`"0000-00-00 00:00:00"`) as absent.
    fileprivate static func published(gmtText: String?, pubDateText: String?) -> Date? {
        if let gmtText, gmtText != "0000-00-00 00:00:00", let date = gmtFormatter.date(from: gmtText) {
            return date
        }
        if let pubDateText, let date = rfc822Formatter.date(from: pubDateText) {
            return date
        }
        return nil
    }

    /// `XMLParserDelegate` accumulator. WXR's `<content:encoded>`/`<excerpt:encoded>` fields
    /// arrive CDATA-wrapped, which `Foundation.XMLParser` only delivers via `foundCDATA` — NOT
    /// `foundCharacters` — so both must feed the same buffer or every CDATA-wrapped field would
    /// silently come back empty. Matches elements by (tag, immediate parent) rather than tracking
    /// an ad hoc "inside item" flag, so a channel-level `<title>`/`<link>` never collides with an
    /// item's, and neither collides with an RSS `<image>` block's own nested `<title>`/`<link>`.
    private final class Delegate: NSObject, XMLParserDelegate {
        var channel = WXRChannel(title: nil, link: nil)
        var sawChannel = false
        var entries: [WXREntry] = []
        var parseError: Error?

        private var path: [String] = []
        private var buffer = ""
        private var current: (title: String?, link: String?, postType: String?, status: String?,
                              gmt: String?, pubDate: String?, content: String, excerpt: String)?
        private var id: String?
        private var hasPassword = false
        private var menu: String?
        private var menuOrder: String?
        /// The item's `_menu_item_` values, without that start of their names.
        private var menuValues: [String: String] = [:]
        private var metaKey = ""
        private var categoryDomain: String?
        private var termID: String?
        private var categoryNicename: String?
        /// The writers' names, by the names that they sign in with.
        private var authors: [String: String] = [:]
        private var author = (login: "", email: "", name: "")
        private var creator = ""
        private var tags: [String] = []
        private var attachmentURL: String?
        private var mainPictureID: String?
        private var pictureDescription: String?
        private var commentCount = 0
        private var comment = (type: "", isShown: false)

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                   qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            path.append(elementName)
            buffer = ""
            if elementName == "channel" { sawChannel = true }
            if elementName == "item" {
                current = (nil, nil, nil, nil, nil, nil, "", "")
                id = nil
                hasPassword = false
                menu = nil
                menuOrder = nil
                menuValues = [:]
                creator = ""
                tags = []
                attachmentURL = nil
                mainPictureID = nil
                pictureDescription = nil
                commentCount = 0
            }
            if elementName == "wp:comment" { comment = ("", false) }
            if elementName == "wp:author" { author = ("", "", "") }
            if elementName == "category" {
                categoryDomain = attributeDict["domain"]
                categoryNicename = attributeDict["nicename"]
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            buffer += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            buffer += String(data: CDATABlock, encoding: .utf8) ?? ""
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                   qualifiedName qName: String?) {
            defer { path.removeLast() }
            let parent = path.dropLast().last
            switch (elementName, parent) {
            case ("title", "channel"): channel.title = decodeHTMLEntities(buffer)
            case ("link", "channel"): channel.link = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            case ("description", "channel"):
                let tagline = decodeHTMLEntities(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
                // What WordPress puts there until the owner writes another one.
                channel.tagline = ["", "Just another WordPress site", "Just another WordPress.com site"].contains(tagline) ? nil : tagline
            case ("title", "item"): current?.title = buffer
            case ("link", "item"): current?.link = buffer
            case ("wp:post_type", "item"): current?.postType = buffer
            case ("wp:status", "item"): current?.status = buffer
            case ("pubDate", "item"): current?.pubDate = buffer
            case ("wp:post_date_gmt", "item"): current?.gmt = buffer
            case ("content:encoded", "item"): current?.content = buffer
            case ("excerpt:encoded", "item"): current?.excerpt = buffer
            case ("wp:post_id", "item"): id = buffer
            case ("wp:post_password", "item"): hasPassword = !buffer.isEmpty
            case ("wp:menu_order", "item"): menuOrder = buffer
            case ("category", "item"):
                let name = decodeHTMLEntities(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
                if categoryDomain == "nav_menu" { menu = name }
                if ["category", "post_tag"].contains(categoryDomain), categoryNicename != "uncategorized",
                   !name.isEmpty, !tags.contains(where: { $0.lowercased() == name.lowercased() }) { tags.append(name) }
            case ("dc:creator", "item"): creator = buffer
            case ("wp:attachment_url", "item"): attachmentURL = buffer
            case ("wp:author_login", "wp:author"): author.login = buffer
            case ("wp:author_email", "wp:author"): author.email = buffer
            case ("wp:author_display_name", "wp:author"): author.name = buffer
            case ("wp:author", _):
                authors[author.login] = WXRParser.shownName(author.name, login: author.login, email: author.email)
            case ("wp:meta_key", "wp:postmeta"): metaKey = buffer
            case ("wp:meta_value", "wp:postmeta"):
                let start = "_menu_item_"
                if metaKey.hasPrefix(start) { menuValues[String(metaKey.dropFirst(start.count))] = buffer }
                if metaKey == "_thumbnail_id" { mainPictureID = buffer }
                if metaKey == "_wp_attachment_image_alt" { pictureDescription = buffer }
            case ("wp:comment_type", "wp:comment"): comment.type = buffer
            case ("wp:comment_approved", "wp:comment"): comment.isShown = buffer == "1"
            case ("wp:comment", "item"):
                // A pingback is a link from another site, and plugins keep notes of their own here.
                if comment.isShown, ["", "comment"].contains(comment.type) { commentCount += 1 }
            case ("wp:term_id", "wp:category"), ("wp:term_id", "wp:tag"), ("wp:term_id", "wp:term"): termID = buffer
            case ("wp:cat_name", "wp:category"), ("wp:tag_name", "wp:tag"), ("wp:term_name", "wp:term"):
                if let termID { channel.termNames[termID] = decodeHTMLEntities(buffer) }
            case ("item", _):
                if let c = current, let link = c.link, !link.isEmpty,
                   let postType = c.postType, let status = c.status {
                    let menuItem = postType != "nav_menu_item" ? nil : menu.map { menu in
                        WXREntry.MenuItem(
                            menu: menu, order: menuOrder.flatMap { Int($0) } ?? 0,
                            parent: menuValues["menu_item_parent"] ?? "0", type: menuValues["type"] ?? "",
                            object: menuValues["object"] ?? "", objectID: menuValues["object_id"] ?? "",
                            url: menuValues["url"] ?? "")
                    }
                    entries.append(WXREntry(
                        title: c.title.map(decodeHTMLEntities), link: link, postType: postType,
                        status: status,
                        published: WXRParser.published(gmtText: c.gmt, pubDateText: c.pubDate),
                        contentEncoded: c.content,
                        excerptEncoded: (c.excerpt.isEmpty ? nil : c.excerpt),
                        id: id, menuItem: menuItem, hasPassword: hasPassword,
                        author: authors[creator], tags: tags, mainPictureID: mainPictureID,
                        attachmentURL: attachmentURL, pictureDescription: pictureDescription,
                        commentCount: commentCount))
                }
                current = nil
            default: break
            }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            self.parseError = parseError
        }
    }
}
