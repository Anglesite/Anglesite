import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

/// The addresses of a site's entries, wherever the app shows or sends them (#2772). An imported site
/// can serve a collection that Anglesite knows, like `posts`, in another folder than the template.
@Suite("Entry addresses")
struct EntryAddressesTests {
    private let siteID = "site-1"

    /// The page of pulletsforever.com, which serves `posts` at the root.
    private static func entryPage(_ collection: String) -> String {
        """
        ---
        import { getCollection, render } from "astro:content";
        export async function getStaticPaths() {
          const all = await getCollection("\(collection)", ({ data }) => !data.draft);
          return all.map((post) => ({ params: { slug: post.id }, props: { post } }));
        }
        const { Content } = await render(Astro.props.post);
        ---
        <Content />
        """
    }

    private static let entry = """
    ---
    title: Hello
    pubDate: 2026-01-01
    publishDate: 2026-01-01
    posse: [mastodon]
    ---
    See https://other.example/about for the pullets.

    """

    private func site(_ files: [String: String]) throws -> URL {
        try writeSiteTree(prefix: "entry-addresses", files)
    }

    /// The entry's address in each part of the app that shows it or sends it.
    private func addresses(ofOnlyEntryIn root: URL) async throws -> [String: String?] {
        let base = try #require(URL(string: "https://owner.example"))
        let posts = ContentScanner.scan(projectRoot: root, siteID: siteID).posts
        let file = try #require(posts.first).filePath
        let (index, graph) = (SiteKnowledgeIndex(), SiteContentGraph())
        await index.rebuild(siteID: siteID, projectRoot: root)
        await graph.rescan(siteID: siteID, projectRoot: root)
        let hits = await SiteSearchIndex.search(index, siteID: siteID, query: "pullets", graph: graph)
        var found: [String: String?] = [
            "preview": posts.first.map(postRoute(for:)),
            "webmentions": try SocialPublishPlan.build(projectRoot: root, siteBase: base).entries.first?.canonicalURL.path(),
            "site document": StandardSiteDocumentPlan.build(projectRoot: root).entries.first?.path,
            "search": hits.first { $0.path == file }?.route,
        ]
        // The outbox takes only some collections (`posts` isn't one).
        if let sent = OutboxBackfillPlan.build(projectRoot: root, siteBase: base).entries.first {
            found["outbox"] = sent.canonicalURL.path()
        }
        return found
    }

    @Test("a known collection has the address its page gives it, everywhere", arguments: [
        ("blog", "src/pages/[slug].astro", "/hello/"),
        ("notes", "src/pages/journal/[...id].astro", "/journal/hello/"),
        ("articles", "src/pages/writing/[slug]/index.astro", "/writing/hello/"),
    ])
    func knownCollection(collection: String, page: String, address: String) async throws {
        let root = try site([page: Self.entryPage(collection), "src/content/\(collection)/hello.md": Self.entry])
        let found = try await addresses(ofOnlyEntryIn: root)
        #expect(found.count == 5)
        for (place, path) in found { #expect(path == address, "\(place)") }
    }

    /// pulletsforever.com: the raw Markdown route, the tag page and the archive load `posts` too.
    @Test("`posts` at the root of an imported blog")
    func postsAtRoot() async throws {
        let list = "---\nimport { getCollection } from \"astro:content\";\nconst all = await getCollection(\"posts\");\n---\n<ul />"
        let root = try site([
            "src/content.config.ts": """
            const posts = defineCollection({ loader: glob({ pattern: "**/*.md", base: "./src/content/posts" }) });
            export const collections = { posts };
            """,
            "src/pages/[slug].astro": Self.entryPage("posts"),
            "src/pages/[slug]/index.md.ts": "const all = await getCollection(\"posts\"); render(",
            "src/pages/tags/[tag].astro": list,
            "src/pages/blog/index.astro": list,
            "src/content/posts/hello.md": Self.entry,
        ])
        let found = try await addresses(ofOnlyEntryIn: root)
        #expect(Set(found.keys) == ["preview", "webmentions", "site document", "search"])
        for (place, path) in found { #expect(path == "/hello/", "\(place)") }
        #expect(PostSource.load(slug: "hello", sourceDirectory: root)?.url(domain: "owner.example")
            == "https://owner.example/hello/")
    }

    /// The loader's base is the folder above the entries, so `work/` is part of their ids.
    @Test("a loader's base counts for a collection of the site and for a known one", arguments: ["projects", "work", "blog"])
    func loaderBase(collection: String) async throws {
        let folder = collection == "projects" ? "work" : collection
        let root = try site([
            "src/content.config.ts": """
            export const collections = { \(collection): defineCollection({ loader: glob({ pattern: '\(folder)/*.md', base: './src/content' }) }) };
            """,
            "src/pages/[...slug].astro": Self.entryPage(collection),
            "src/content/\(folder)/hello.md": Self.entry,
        ])
        for (place, path) in try await addresses(ofOnlyEntryIn: root) { #expect(path == "/\(folder)/hello/", "\(place)") }
    }

    @Test("an address that the site works out in code isn't sent or shown as a guess", arguments: ["projects", "posts"])
    func unknownAddress(collection: String) async throws {
        let root = try site([
            "src/content.config.ts": """
            export const collections = { \(collection): defineCollection({ loader: glob({
              pattern: '*.md', base: 'src/content/\(collection)', generateId: ({ entry }) => entry.slice(3) }) }) };
            """,
            "src/pages/[slug].astro": Self.entryPage(collection),
            "src/content/\(collection)/01-hello.md": Self.entry,
        ])
        let found = try await addresses(ofOnlyEntryIn: root)
        // Selecting the entry shows the folder that lists it.
        #expect(found == ["preview": "/", "webmentions": nil, "site document": nil, "search": nil])
        let post = try #require(PostSource.load(slug: "01-hello", sourceDirectory: root))
        #expect(post.url(domain: "owner.example") == nil)
    }

    /// The template loads `blog` through a function, for a site that gets it from EmDash.
    @Test("a known collection with a loader that isn't read keeps the address of its file's name")
    func unreadLoader() async throws {
        let root = try site([
            "src/content.config.ts": "export const collections = { blog: defineCollection({ loader: collectionLoader('blog') }) };",
            "src/pages/[slug].astro": Self.entryPage("blog"),
            "src/content/blog/hello.md": Self.entry,
        ])
        for (place, path) in try await addresses(ofOnlyEntryIn: root) { #expect(path == "/hello/", "\(place)") }
    }

    /// The last publish recorded the addresses that Anglesite had guessed.
    @Test("a corrected address doesn't count as a page that is gone")
    func correctedAddressIsNotGone() throws {
        let root = try site([
            "src/pages/[slug].astro": Self.entryPage("posts"),
            "src/content/posts/hello.md": Self.entry,
            "src/content/notes/2026/one.md": Self.entry,
        ])
        let current = ContentScanner.scan(projectRoot: root, siteID: siteID).posts.compactMap(postAddress(for:))
        #expect(Set(current) == ["/hello/", "/notes/2026/one/"])
        let warnings = RouteCoverageScanner.scan(
            currentRoutes: current, previousRoutes: ["/posts/hello/", "/notes/one/", "/posts/deleted/", "/about"],
            redirectSources: [], formerAddresses: ContentScanner.formerAddresses(projectRoot: root))
        #expect(warnings.map { $0.message.split(separator: " ").first } == ["/about", "/posts/deleted/"])
    }

    @Test("an entry in a folder has Astro's id in its address", arguments: [
        ("2026/hello.md", "", "/blog/2026/hello/"), ("hello/index.md", "", "/blog/hello/"),
        ("Hello World.md", "", "/blog/hello-world/"), ("2026/hello.md", "slug: hi\n", "/blog/hi/"),
        // Not a letter with an accent: macOS can write that file name as two characters.
        ("日記.md", "", "/blog/%E6%97%A5%E8%A8%98/"),
    ])
    func entryIDs(file: String, slug: String, address: String) async throws {
        let root = try site(["src/content/blog/\(file)": Self.entry.replacingOccurrences(of: "title:", with: "\(slug)title:")])
        for (place, path) in try await addresses(ofOnlyEntryIn: root) {
            // A site document's path is plain text, not a URL.
            #expect(path == (place == "site document" ? address.removingPercentEncoding : address), "\(place)")
        }
    }

    @Test("the template's pages serve each collection in the folder of its name")
    func template() {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template")
        let addresses = EntryAddresses(projectRoot: template)
        #expect(addresses.ownCollections.isEmpty)
        #expect(addresses.folder(ofCollection: "blog") == "/blog/")
        for collection in ContentScanner.knownCollections {
            #expect(addresses.path(ofFile: "src/content/\(collection)/hello.md", frontmatter: [:]) == "/\(collection)/hello/")
        }
        #expect(addresses.path(ofFile: "src/content/hello.md", frontmatter: [:]) == nil)
        #expect(addresses.path(ofFile: "src/pages/about.md", frontmatter: [:]) == nil)
    }

    @Test("a search hit for a post opens its row in the Site Navigator")
    func searchOpensNavigatorRow() async throws {
        let root = try site(["src/pages/[slug].astro": Self.entryPage("blog"), "src/content/blog/hello.md": Self.entry])
        let (index, graph) = (SiteKnowledgeIndex(), SiteContentGraph())
        await index.rebuild(siteID: siteID, projectRoot: root)
        await graph.rescan(siteID: siteID, projectRoot: root)
        let hit = try #require(await SiteSearchIndex.search(
            index, siteID: siteID, query: "pullets", kinds: [.post], graph: graph).first)
        let post = try #require(await graph.posts(for: siteID).first)
        #expect(SiteSearchDestination.resolve(hit: hit, navigatorRouteIDs: [postRoute(for: post): post.id])
            == .navigator(id: post.id))
    }
}
