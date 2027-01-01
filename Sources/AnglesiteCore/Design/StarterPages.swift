import Foundation

/// The first pages of a new site, for its kind: what a bakery's visitors ask for is not what a
/// plumber's ask for.
///
/// A starter is data (`integrations/site-kinds/pages/<starter>.json` in the template), and this type
/// writes plain `.astro` pages from it. So the owner gets normal pages, to change or delete like any
/// other, and the site keeps no copy of the starter.
///
/// A page never states a fact that nobody entered. Its own text is true for every site of its kind.
/// Prices, dishes and dates are entries (`items`, `events`) that start as drafts, which only the
/// owner sees. Hours, address and phone come from ``BusinessDetails``. Each list has a short line for
/// visitors while it is empty.
public struct StarterPages: Sendable, Equatable {
    /// The `.site-config` key with the kind's id. Help and writing help read it.
    public static let kindKey = "SITE_KIND"

    /// One page of a site.
    struct Page: Sendable, Equatable, Decodable {
        /// Names the page in the starter's file, for a kind that replaces it: `menu`.
        let id: String
        /// The address, with a slash at both ends: `/menu/`. The home page has `/`.
        let path: String
        /// The page's name in the site's menu. The home page has none: the site's name leads there.
        var label: String?
        /// The `<title>`, which a browser tab and a search result show.
        let title: String
        /// The text under the title in a search result.
        let description: String
        /// Empty for a page that every new site has, such as the blog: the site's menu then has a
        /// link to it, with this page's label, and the page stays as it is.
        let sections: [Section]
        /// What the owner reads at the end of the page, in the preview only.
        var note: Note?
    }

    /// A part of a page. The names are the ones that each theme places (`section`, `hero`, …).
    enum Section: Sendable, Equatable {
        /// The first screen of the home page.
        case hero(heading: String, text: [String], actions: [Action])
        /// The first part of any other page, with its `<h1>`.
        case intro(heading: String, text: [String])
        /// Plain text under a heading.
        case text(heading: String, text: [String], actions: [Action])
        /// Cards that each lead to a page: what most people come for.
        case cards(heading: String, cards: [Card])
        /// The site's items: all of them under their own headings, or the first few under this one.
        case items(heading: String?, limit: Int?, empty: String)
        /// The site's events: all of them, or the next few.
        case events(heading: String?, limit: Int?, empty: String)
        /// The hours, the address and the phone number.
        case visit(heading: String)
        /// A form. The site's own Worker receives the messages. With no fields it is the contact form,
        /// and with fields it is one that the owner can change in Website ▸ Forms… (#2946).
        case form(heading: String, text: [String], button: String, fields: [SiteForm.Field])
    }

    /// A link in a row of links.
    struct Action: Sendable, Equatable, Decodable {
        let label: String
        /// The ``Page/id`` that it leads to.
        let page: String
    }

    /// A card that leads to a page.
    struct Card: Sendable, Equatable, Decodable {
        let title: String
        var text: String?
        /// The ``Page/id`` that it leads to.
        let page: String
    }

    /// The owner's note at the end of a page.
    struct Note: Sendable, Equatable, Decodable {
        struct Item: Sendable, Equatable, Decodable {
            let name: String
            let text: String
        }

        let title: String
        let items: [Item]
    }

    /// The photo on the home page, with the credit that its license asks for.
    struct Picture: Sendable, Equatable, Decodable {
        /// What the photo shows, for people who can't see it.
        let alt: String
        /// The real place that people can recognize on the photo, such as a city hall. The owner's
        /// note then asks for one of their own.
        var shows: String?
        let title: String
        let author: String
        let license: String
        /// `nil` for a photo in the public domain.
        var licenseURL: String?
        /// The page that the photo is from.
        let source: String

        /// Every photo has this size, in pixels.
        static let size = (width: 1000, height: 667)
    }

    /// A sample item, such as a dish. It starts as a draft.
    struct SampleItem: Sendable, Equatable, Decodable {
        let name: String
        var price: String?
        var section: String?
        var text: String?
    }

    /// A sample event. It starts as a draft, some days after the site is made.
    struct SampleEvent: Sendable, Equatable, Decodable {
        let name: String
        var location: String?
        var text: String?
        /// Days from the day that the site is made.
        let inDays: Int
        /// The start, as an hour of the owner's day.
        let hour: Int
        /// How long it takes.
        let hours: Int
    }

    /// The kind's id: `food-truck`.
    public let kind: String
    let pages: [Page]
    let items: [SampleItem]
    let events: [SampleEvent]
    /// `nil` for a kind with no photo yet.
    let picture: Picture?

    // MARK: - Reading a starter

    /// Why a starter's file can't be used. The app's tests read every file, so an owner never gets one.
    public enum DataError: Error, Equatable {
        /// A page has a word in braces that the kind doesn't have.
        case missingWord(String, page: String)
        /// A kind names an extra page that the file doesn't have.
        case unknownExtra(String, kind: String)
        /// A link leads to a page that the kind doesn't have.
        case unknownPage(String, page: String)
    }

    private struct File: Decodable {
        struct Kind: Decodable {
            /// Text for the words in braces in the starter's pages.
            var words: [String: String]?
            /// The names of the ``File/extras`` that this kind has.
            var with: [String]?
            /// This kind's own pages. Like an extra, each replaces the starter's page with the same
            /// id, or comes after the others.
            var pages: [Page]?
            /// The ids of the starter's pages that this kind doesn't have.
            var without: [String]?
            /// What this kind asks in the form, in place of the starter's fields.
            var formFields: [SiteForm.Field]?
            var items: [SampleItem]?
            var events: [SampleEvent]?
        }

        /// The name of a file whose words, pages and extras this one starts from. Its own words win.
        /// The seven service starters share one.
        var from: String?
        var words: [String: String]?
        var pages: [Page]?
        /// Pages that several kinds have, by name: `order-ahead`.
        var extras: [String: Page]?
        var kinds: [String: Kind]?

        /// Reads a file, with what it takes from another one. `nil` when there is no such file.
        static func read(_ name: String, templateDirectory: URL) throws -> File? {
            let url = templateDirectory.appendingPathComponent("integrations/site-kinds/pages/\(name).json")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            var file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
            if let base = try file.from.flatMap({ try read($0, templateDirectory: templateDirectory) }) {
                file.words = (base.words ?? [:]).merging(file.words ?? [:]) { $1 }
                file.pages = file.pages ?? base.pages
                file.extras = (base.extras ?? [:]).merging(file.extras ?? [:]) { $1 }
            }
            return file
        }
    }

    /// The ids of the kinds that the app has pages for.
    public static func kinds(of catalog: SiteKindCatalog, templateDirectory: URL) throws -> Set<String> {
        try Set(catalog.starters.flatMap { starter in
            try File.read(starter.id, templateDirectory: templateDirectory)?.kinds?.keys.map { $0 } ?? []
        })
    }

    /// Reads the pages for `kind`.
    ///
    /// - Parameters:
    ///   - kind: A kind's id, as in ``SiteKind/id``.
    ///   - starter: Its starter's id, as in ``SiteKind/starter``.
    ///   - templateDirectory: The app's template.
    ///   - region: The owner's country, as an ISO code. A page that says what to do in an emergency
    ///     names that country's number (`emergencyNumber(region:)`).
    /// - Returns: `nil` when the app has no pages for this kind yet.
    /// - Throws: A read error, or ``DataError``.
    public static func load(
        kind: String, starter: String, templateDirectory: URL, region: String? = Locale.current.region?.identifier
    ) throws -> StarterPages? {
        guard let file = try File.read(starter, templateDirectory: templateDirectory), let own = file.kinds?[kind]
        else { return nil }
        var pages = (file.pages ?? []).filter { !(own.without ?? []).contains($0.id) }
        let extras = try (own.with ?? []).map { name in
            guard let page = file.extras?[name] else { throw DataError.unknownExtra(name, kind: kind) }
            return page
        }
        for page in extras + (own.pages ?? []) {
            if let index = pages.firstIndex(where: { $0.id == page.id }) {
                pages[index] = page
            } else {
                pages.append(page)
            }
        }
        let number = emergencyNumber(region: region) ?? "the emergency number"
        let emergency = [
            "emergency": number,
            // The same line in both countries, by phone and by text.
            "crisis": ["US", "CA"].contains(region?.uppercased()) ? "call or text 988" : "call \(number) or a crisis line",
        ]
        let words = try (file.words ?? [:]).merging(own.words ?? [:]) { $1 }
            .mapValues { word in
                try emergency.keys.contains { word.contains("{\($0)}") } ? Page.filled(word, emergency, page: kind) : word
            }
            .merging(emergency) { $1 }
        pages = try pages.map { try $0.filled(words).asking(own.formFields) }
        let ids = Set(pages.map(\.id))
        for page in pages {
            for action in page.sections.flatMap(\.actions) where !ids.contains(action.page) {
                throw DataError.unknownPage(action.page, page: page.id)
            }
        }
        return StarterPages(
            kind: kind, pages: pages, items: own.items ?? [], events: own.events ?? [],
            picture: try pictures(templateDirectory: templateDirectory)[kind])
    }

    /// The folder with a photo for each kind, relative to the template: `<kind>.avif`, and
    /// `credits.json`. A new site gets only its own.
    private static let picturesPath = "integrations/site-kinds/pictures"

    /// The photo of each kind that has one, by the kind's id.
    static func pictures(templateDirectory: URL) throws -> [String: Picture] {
        let file = templateDirectory.appendingPathComponent("\(picturesPath)/credits.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: Picture].self, from: Data(contentsOf: file))
    }

    /// The photo of a kind, relative to the template. A kind with no photo yet has no such file.
    public static func picturePath(kind: String) -> String { "\(picturesPath)/\(kind).avif" }

    /// The one number for police, fire and ambulance in a country, or `nil` for a country that has
    /// several or that isn't here. The page then says "the emergency number".
    static func emergencyNumber(region: String?) -> String? {
        guard let region = region?.uppercased() else { return nil }
        if let number = ["US": "911", "CA": "911", "MX": "911", "GB": "999", "AU": "000", "NZ": "111", "IN": "112", "TR": "112"][region] {
            return number
        }
        // Every country of the European Union.
        let european = "AT BE BG HR CY CZ DK EE FI FR DE GR HU IE IT LV LT LU MT NL PL PT RO SK SI ES SE"
        return european.split(separator: " ").contains { $0 == region } ? "112" : nil
    }

    // MARK: - Writing a site

    /// The page sets (``SitePageSets``) whose list is on one of these pages, such as the dishes on
    /// the menu. The site doesn't get the template's own list of them too.
    public var pageSets: [String] {
        let sections = pages.flatMap(\.sections)
        var sets: [String] = []
        if sections.contains(where: { if case .items(nil, _, _) = $0 { true } else { false } }) { sets.append("items") }
        if sections.contains(where: { if case .events(_, nil, _) = $0 { true } else { false } }) { sets.append("events") }
        return sets
    }

    /// The site's `.site-config` lines for this kind.
    var configValues: [(String, String)] {
        [(Self.kindKey, kind)] + (hasContactForm ? [("CONTACT_PROVIDER", "cloudflare")] : [])
    }

    private var hasContactForm: Bool {
        pages.contains { $0.sections.contains { if case .form(_, _, _, []) = $0 { true } else { false } } }
    }

    /// The forms with the starter's own fields, as `forms.json` has them. The id of the page is also
    /// the id of its form.
    var forms: [SiteForm] {
        pages.compactMap { page in
            page.sections.lazy.compactMap { section -> SiteForm? in
                guard case .form(_, _, let button, let fields) = section, !fields.isEmpty else { return nil }
                return SiteForm(id: page.id, name: page.label ?? page.title, button: button, fields: fields)
            }.first
        }
    }

    /// Whether a page has the contact form. The site then needs Inbox Capture, so that its Worker
    /// takes the messages.
    public var hasForm: Bool {
        pages.contains { $0.sections.contains { if case .form = $0 { true } else { false } } }
    }

    /// Writes the pages, the menu, the notes and the samples into a new site.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The new site's `Source/`, with the template's files in it.
    ///   - templateDirectory: The app's template, for the contact form.
    ///   - headline: The owner's own headline for the home page. Empty: the starter's.
    ///   - blurb: The owner's own words under it. Empty: the starter's.
    ///   - withPicture: Whether the home page gets the kind's photo. The owner can have one of their own.
    ///   - date: When the site is made, for the dates of the sample events.
    ///   - calendar: The owner's calendar, for the hours of the sample events.
    /// - Returns: The files that were written, relative to `sourceDirectory`.
    @discardableResult
    public func write(
        into sourceDirectory: URL, templateDirectory: URL, headline: String = "", blurb: String = "",
        withPicture: Bool = true, date: Date = Date(), calendar: Calendar = .current
    ) throws -> [String] {
        var files: [String: String] = [:]
        let picture = withPicture ? picture : nil
        for page in pages.map({ $0.path == "/" ? $0.with(headline: headline, blurb: blurb) : $0 }) where !page.sections.isEmpty {
            files["src/pages/\(Self.fileName(of: page)).astro"] = render(page, picture: picture)
            if let note = page.note {
                let place = page.path == "/" ? picture?.shows : nil
                files["src/owner-notes/\(Self.fileName(of: page)).md"] = Self.render(note, place: place)
            }
        }
        for (index, item) in items.enumerated() {
            files["src/content/items/\(Self.slug(item.name)).md"] = Self.render(item, order: index + 1)
        }
        for event in events {
            files["src/content/events/\(Self.slug(event.name)).md"] = Self.render(event, date: date, calendar: calendar)
        }
        if let blog = pages.first(where: { $0.path == "/blog/" }), let label = blog.label {
            let path = "src/pages/blog/index.astro"
            files[path] = try? String(contentsOf: templateDirectory.appendingPathComponent(path), encoding: .utf8)
                .replacingOccurrences(of: #"title="Blog""#, with: ContentScaffold.componentProp("title", label))
                .replacingOccurrences(of: "<h1>Blog</h1>", with: "<h1>\(Self.markup(label))</h1>")
                // Not "nothing new": on a page of outages or alerts that would be a claim.
                .replacingOccurrences(of: "The first post is on its way.", with: label == "Blog" ? "The first post is on its way." : "Nothing is written here yet.")
        }
        if !forms.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            files[SiteFormsStore.path] = try String(decoding: encoder.encode(forms), as: UTF8.self) + "\n"
        }
        if let picture { files["src/data/picture-credits.json"] = pictureCredits(picture) }
        files["src/data/first-links.json"] = Self.menu(for: pages)
        var copies: [String: String] = [:]
        if hasContactForm { copies["src/components/ContactForm.astro"] = "integrations/components/ContactForm.astro" }
        if picture != nil {
            copies["public\(pictureAddress)"] = Self.picturePath(kind: kind)
            copies["src/components/PictureCredits.astro"] = "integrations/components/PictureCredits.astro"
        }
        func isInSite(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent(path).path)
        }
        copies = copies.filter { !isInSite($0.key) }
        // When a write fails, the new files go again and the site stays the blank one. So those come
        // first, then the blank site's files that get other text, its home page at the end.
        let added = files.keys.filter { !isInSite($0) } + copies.keys
        let replaced = files.keys.filter { !added.contains($0) }.sorted { $1 == "src/pages/index.astro" && $0 != $1 }
        do {
            for path in added + replaced {
                let file = sourceDirectory.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let original = copies[path] {
                    try FileManager.default.copyItem(at: templateDirectory.appendingPathComponent(original), to: file)
                } else {
                    try files[path]?.write(to: file, atomically: true, encoding: .utf8)
                }
            }
        } catch {
            for path in added { try? FileManager.default.removeItem(at: sourceDirectory.appendingPathComponent(path)) }
            throw error
        }
        for path in blankSitePages where files[path] == nil {
            try? FileManager.default.removeItem(at: sourceDirectory.appendingPathComponent(path))
        }
        return (added + replaced).sorted()
    }

    /// The files of the blank site that a starter has no use for: its page about IndieWeb steps, its
    /// post on how to begin, and each page at an address that is in the starter or that no link has.
    private var blankSitePages: [String] {
        let names = Set(pages.filter { !$0.sections.isEmpty }.map(Self.fileName) + ["about", "indiemark"])
        return names.sorted().flatMap { ["src/pages/\($0).astro", "src/pages/\($0).md", "src/owner-notes/\($0).md"] }
            + ["src/owner-notes/home.md", "src/owner-notes/indieweb.md", "src/content/blog/make-this-site-yours.md"]
    }

    /// The page's file in `src/pages/`, without `.astro`.
    private static func fileName(of page: Page) -> String {
        page.path == "/" ? "index" : page.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// The links in the header: the starter's pages, then the way to what the owner writes. The header
    /// shows the blog when it has a post, and the timeline when the site has that page
    /// (``SitePageSets``), so a new site has neither.
    private static func menu(for pages: [Page]) -> String {
        var links = pages.compactMap { page in
            page.label.map { "  { \"path\": \(json(page.path)), \"label\": \(json($0)) }" }
        }
        if !pages.contains(where: { $0.path == "/blog/" }) {
            links.append(#"  { "path": "/blog/", "label": "Blog", "needs": "blog" }"#)
        }
        links.append(#"  { "path": "/timeline/", "label": "Timeline" }"#)
        return "[\n" + links.joined(separator: ",\n") + "\n]\n"
    }

    // MARK: - Text of the files

    /// The photo's address on the site.
    private var pictureAddress: String { "/images/\(kind).avif" }

    private func pictureCredits(_ picture: Picture) -> String {
        var fields = [("src", pictureAddress), ("title", picture.title), ("author", picture.author), ("license", picture.license)]
        if let url = picture.licenseURL { fields.append(("licenseURL", url)) }
        fields.append(("source", picture.source))
        return "[\n  {\n" + fields.map { "    \(Self.json($0.0)): \(Self.json($0.1))" }.joined(separator: ",\n") + "\n  }\n]\n"
    }

    func render(_ page: Page, picture: Picture? = nil) -> String {
        let picture = page.path == "/" ? picture : nil
        var components: Set<String> = ["BaseLayout"]
        var body: [String] = []
        for section in page.sections {
            let (text, component) = render(section, on: page, picture: picture)
            body.append(text)
            if let component { components.insert(component) }
        }
        if picture != nil {
            components.insert("PictureCredits")
            body.append("<PictureCredits />")
        }
        if page.note != nil {
            components.insert("OwnerNote")
            body.append(#"<OwnerNote note="\#(Self.fileName(of: page))" />"#)
        }
        let imports = components.sorted().map { name in
            "import \(name) from \"../\(name == "BaseLayout" ? "layouts" : "components")/\(name).astro\";"
        }
        // The form goes where the owner's Contact Form settings say, as on that integration's page.
        let config = components.contains("ContactForm")
            ? ["import { readConfig, asContactProvider } from \"../../scripts/config\";"] : []
        let marker = page.path == "/" ? ["// anglesite:imports — integration component imports are injected here on setup"] : []
        return """
            ---
            \((imports + config + marker).joined(separator: "\n"))
            ---

            <BaseLayout \(ContentScaffold.componentProp("title", page.title)) \(ContentScaffold.componentProp("description", page.description))>
            \(body.map { Self.indented($0, by: 2) }.joined(separator: "\n"))
            </BaseLayout>

            """
    }

    private func render(_ section: Section, on page: Page, picture: Picture?) -> (text: String, component: String?) {
        func paragraphs(_ text: [String]) -> [String] { text.map { "<p>\(Self.markup($0))</p>" } }
        func block(_ attributes: String, _ lines: [String]) -> String {
            "<section \(attributes)>\n" + lines.map { Self.indented($0, by: 2) }.joined(separator: "\n") + "\n</section>"
        }
        func list(_ name: String, _ heading: String?, _ limit: (String, Int?), _ empty: String) -> (String, String) {
            let heading = heading.map { " " + ContentScaffold.componentProp("heading", $0) } ?? ""
            let limit = limit.1.map { " \(limit.0)={\($0)}" } ?? ""
            return ("<\(name)\(heading)\(limit) \(ContentScaffold.componentProp("empty", empty)) />", name)
        }
        switch section {
        case .hero(let heading, let text, let actions):
            let lines = ["<h1>\(Self.markup(heading))</h1>"] + paragraphs(text)
                + links(actions, asButtons: true) + ["<!-- anglesite:hero-cta -->"]
            let inner = "<div class=\"hero-text\">\n" + lines.map { Self.indented($0, by: 2) }.joined(separator: "\n") + "\n</div>"
            let figure = picture.map { picture in
                """
                <figure class="hero-image">
                  <img src="\(pictureAddress)" alt="\(Self.attribute(picture.alt))" width="\(Picture.size.width)" height="\(Picture.size.height)" />
                </figure>
                """
            }
            return (block(#"class="hero""#, [inner] + (figure.map { [$0] } ?? [])), nil)
        case .intro(let heading, let text):
            return (block(#"class="text""#, ["<h1>\(Self.markup(heading))</h1>"] + paragraphs(text)), nil)
        case .text(let heading, let text, let actions):
            return (block(#"class="section""#, ["<h2>\(Self.markup(heading))</h2>"] + paragraphs(text) + links(actions, asButtons: false)), nil)
        case .cards(let heading, let cards):
            let cards = cards.map { card in
                let text = card.text.map { "\n  <p class=\"card-body\">\(Self.markup($0))</p>" } ?? ""
                return "<li class=\"card\">\n  <p class=\"card-title\"><a href=\"\(path(of: card.page))\">\(Self.markup(card.title))</a></p>\(text)\n</li>"
            }
            let list = "<ul class=\"card-grid\">\n" + cards.map { Self.indented($0, by: 2) }.joined(separator: "\n") + "\n</ul>"
            return (block(#"class="section""#, ["<h2>\(Self.markup(heading))</h2>", list]), nil)
        case .items(let heading, let limit, let empty):
            return list("ItemList", heading, ("limit", limit), empty)
        case .events(let heading, let limit, let empty):
            return list("EventList", heading, ("next", limit), empty)
        case .visit(let heading):
            return (block(#"class="section" data-section="hours""#, ["<h2>\(Self.markup(heading))</h2>", "<VisitDetails />"]), "VisitDetails")
        case .form(let heading, let text, _, let fields) where !fields.isEmpty:
            return (block(#"class="section" data-section="form""#, ["<h2>\(Self.markup(heading))</h2>"] + paragraphs(text)
                + ["<SiteForm \(ContentScaffold.componentProp("form", page.id)) />"]), "SiteForm")
        case .form(let heading, let text, let button, _):
            return (block(#"class="section" data-section="form""#, ["<h2>\(Self.markup(heading))</h2>"] + paragraphs(text)
                + ["""
                    <ContactForm
                      provider={asContactProvider(readConfig("CONTACT_PROVIDER"))}
                      formEndpoint={readConfig("CONTACT_FORM_ENDPOINT")}
                      email={readConfig("CONTACT_EMAIL")}
                      \(ContentScaffold.componentProp("buttonText", button))
                    />
                    """]), "ContactForm")
        }
    }

    private func path(of id: String) -> String {
        pages.first { $0.id == id }?.path ?? "/"
    }

    private func links(_ actions: [Action], asButtons: Bool) -> [String] {
        guard !actions.isEmpty else { return [] }
        let links = actions.enumerated().map { index, action in
            return #"<a\#(asButtons && index == 0 ? #" class="button""# : "") href="\#(path(of: action.page))">\#(Self.markup(action.label))</a>"#
        }
        return ["<p class=\"actions\">\(links.joined(separator: " "))</p>"]
    }

    private static func render(_ note: Note, place: String?) -> String {
        let photo = place.map { ["- **Change the photo** It shows \($0). Put one of your own place there before you publish."] } ?? []
        let items = photo + note.items.map { "- **\($0.name)** \($0.text)" }
        return "---\ntitle: \(json(note.title))\n---\n\n" + items.joined(separator: "\n") + "\n"
    }

    private static func render(_ item: SampleItem, order: Int) -> String {
        var lines = ["name: \(json(item.name))"]
        if let price = item.price { lines.append("price: \(json(price))") }
        if let section = item.section { lines.append("section: \(json(section))") }
        lines += ["order: \(order)", "draft: true"]
        return "---\n" + lines.joined(separator: "\n") + "\n---\n" + (item.text.map { "\n\($0)\n" } ?? "")
    }

    private static func render(_ event: SampleEvent, date: Date, calendar: Calendar) -> String {
        let day = calendar.date(byAdding: .day, value: event.inDays, to: date) ?? date
        let start = calendar.date(bySettingHour: event.hour, minute: 0, second: 0, of: day) ?? day
        let end = start.addingTimeInterval(TimeInterval(event.hours * 3600))
        var lines = ["name: \(json(event.name))", "start: \(start.ISO8601Format())", "end: \(end.ISO8601Format())"]
        if let location = event.location { lines.append("location: \(json(location))") }
        lines.append("draft: true")
        return "---\n" + lines.joined(separator: "\n") + "\n---\n" + (event.text.map { "\n\($0)\n" } ?? "")
    }

    /// A file name for a sample: `crisp-fish` for "Crisp fish".
    private static func slug(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).joined(separator: "-")
    }

    private static func indented(_ text: String, by spaces: Int) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : String(repeating: " ", count: spaces) + $0 }.joined(separator: "\n")
    }

    /// A JSON string, which is also a YAML one.
    private static func json(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    /// The value of an attribute of an HTML element. A component's is ``ContentScaffold/componentProp(_:_:)``.
    private static func attribute(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func markup(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "{", with: "&#123;").replacingOccurrences(of: "}", with: "&#125;")
    }
}

extension StarterPages.Page {
    /// The home page with the owner's own words in its first screen.
    fileprivate func with(headline: String, blurb: String) -> Self {
        let headline = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        let blurb = blurb.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(
            id: id, path: path, label: label, title: headline.isEmpty ? title : headline,
            description: blurb.isEmpty ? description : blurb,
            sections: sections.map { section in
                guard case .hero(let heading, let text, let actions) = section else { return section }
                return .hero(
                    heading: headline.isEmpty ? heading : headline, text: blurb.isEmpty ? text : [blurb], actions: actions)
            },
            note: note)
    }

    /// The page with each `{word}` replaced.
    fileprivate static func filled(_ text: String, _ words: [String: String], page: String) throws -> String {
        var out = ""
        var rest = text[...]
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let name = String(rest[rest.index(after: open)..<close])
            guard let word = words[name] else { throw StarterPages.DataError.missingWord(name, page: page) }
            out += rest[..<open] + word
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    /// The page with a kind's own questions in its form.
    fileprivate func asking(_ fields: [SiteForm.Field]?) -> Self {
        guard let fields else { return self }
        return Self(
            id: id, path: path, label: label, title: title, description: description,
            sections: sections.map { section in
                guard case .form(let heading, let text, let button, _) = section else { return section }
                return .form(heading: heading, text: text, button: button, fields: fields)
            },
            note: note)
    }

    fileprivate func filled(_ words: [String: String]) throws -> Self {
        func fill(_ text: String) throws -> String { try Self.filled(text, words, page: id) }
        func fill(_ actions: [StarterPages.Action]) throws -> [StarterPages.Action] {
            try actions.map { .init(label: try fill($0.label), page: $0.page) }
        }
        return Self(
            id: id, path: path, label: try label.map(fill), title: try fill(title), description: try fill(description),
            sections: try sections.compactMap { section in
                switch section {
                case .hero(let heading, let text, let actions):
                    .hero(heading: try fill(heading), text: try text.map(fill), actions: try fill(actions))
                case .intro(let heading, let text):
                    .intro(heading: try fill(heading), text: try text.map(fill))
                case .text(let heading, let text, let actions):
                    // Not every kind has a text for this place, for example what to do in an emergency.
                    try text.map(fill).allSatisfy(\.isEmpty)
                        ? nil : .text(heading: try fill(heading), text: try text.map(fill), actions: try fill(actions))
                case .cards(let heading, let cards):
                    .cards(heading: try fill(heading), cards: try cards.map {
                        .init(title: try fill($0.title), text: try $0.text.map(fill), page: $0.page)
                    })
                case .items(let heading, let limit, let empty):
                    .items(heading: try heading.map(fill), limit: limit, empty: try fill(empty))
                case .events(let heading, let limit, let empty):
                    .events(heading: try heading.map(fill), limit: limit, empty: try fill(empty))
                case .visit(let heading):
                    .visit(heading: try fill(heading))
                case .form(let heading, let text, let button, let fields):
                    .form(heading: try fill(heading), text: try text.map(fill), button: try fill(button), fields: fields)
                }
            },
            note: try note.map { note in
                .init(title: try fill(note.title), items: try note.items.map { .init(name: try fill($0.name), text: try fill($0.text)) })
            })
    }
}

extension StarterPages.Section {
    var actions: [StarterPages.Action] {
        switch self {
        case .hero(_, _, let actions), .text(_, _, let actions): actions
        case .cards(_, let cards): cards.map { .init(label: $0.title, page: $0.page) }
        default: []
        }
    }
}

/// In the file, a section is an object whose `type` is the case's name.
extension StarterPages.Section: Decodable {
    private enum Key: String, CodingKey { case type, heading, text, actions, cards, limit, empty, button, fields }
    private enum Kind: String, Decodable { case hero, intro, text, cards, items, events, visit, form }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        let heading = try fields.decodeIfPresent(String.self, forKey: .heading)
        let text = try fields.decodeIfPresent([String].self, forKey: .text) ?? []
        let actions = try fields.decodeIfPresent([StarterPages.Action].self, forKey: .actions) ?? []
        let limit = try fields.decodeIfPresent(Int.self, forKey: .limit)
        func required(_ key: Key) throws -> String { try fields.decode(String.self, forKey: key) }
        switch try fields.decode(Kind.self, forKey: .type) {
        case .hero: self = .hero(heading: try required(.heading), text: text, actions: actions)
        case .intro: self = .intro(heading: try required(.heading), text: text)
        case .text: self = .text(heading: try required(.heading), text: text, actions: actions)
        case .cards:
            self = .cards(heading: try required(.heading), cards: try fields.decode([StarterPages.Card].self, forKey: .cards))
        case .items: self = .items(heading: heading, limit: limit, empty: try required(.empty))
        case .events: self = .events(heading: heading, limit: limit, empty: try required(.empty))
        case .visit: self = .visit(heading: try required(.heading))
        case .form: self = .form(heading: try required(.heading), text: text, button: try required(.button),
            fields: try fields.decodeIfPresent([SiteForm.Field].self, forKey: .fields) ?? [])
        }
    }
}
