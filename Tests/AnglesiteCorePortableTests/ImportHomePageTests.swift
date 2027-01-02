import Foundation
import Testing
@testable import AnglesiteCore

/// The home page of an import whose old site had no page for it (#1615).
@Suite("The home page after an import")
struct ImportHomePageTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Template")

    private func homePage(_ page: String, _ items: [ImportItem], name: String = "Pots & {co}", tagline: String = "") throws -> String {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: site) }
        try FileManager.default.createDirectory(at: site.appendingPathComponent("src/pages"), withIntermediateDirectories: true)
        let url = site.appendingPathComponent("src/pages/index.astro")
        try FileManager.default.copyItem(at: Self.template.appendingPathComponent(page), to: url)
        try ImportHomePage.addIfMissing(
            for: ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: []), now: Date(timeIntervalSince1970: 0), siteName: name,
            tagline: tagline, sourceDirectory: site)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func item(_ path: String, title: String = "Title <1>", hint: ImportItem.Hint = .wpPost, hadPassword: Bool = false, isHomePage: Bool = false) -> ImportItem {
        ImportItem(
            sourceURL: "https://old.example" + path, title: title, markdown: "Words.", rung: .wxr, hint: hint, hadPassword: hadPassword, isHomePage: isHomePage)
    }

    @Test("A blog shows its newest posts, and no words for an owner who starts with nothing")
    func blog() throws {
        let page = try homePage("src/pages/index.astro", [item("/a")])
        // `_imported-draft.build.test.ts` builds a site with this page.
        #expect(page == """
        ---
        import BaseLayout from "../layouts/BaseLayout.astro";
        import IndexEntry from "../components/IndexEntry.astro";
        import { getRecentIndexItems } from "../lib/collection-index-astro.ts";
        // anglesite:imports — integration component imports are injected here on setup

        const posts = await getRecentIndexItems("blog", 10);
        ---

        <BaseLayout
          title="Pots & {co}"
          description="The latest from Pots & {co}."
        >
          <section class="hero">
            <h1>Pots &amp; &#123;co&#125;</h1>
            <!-- anglesite:hero-cta -->
          </section>
          {posts.length > 0 && (
            <section>
              <h2>Latest posts</h2>
              <ul>{posts.map((item) => <IndexEntry item={item} />)}</ul>
              <p><a href="/blog/">All posts</a></p>
            </section>
          )}
        </BaseLayout>

        """)
    }

    @Test("A site without posts links to its pages")
    func pages() throws {
        let page = try homePage("src/pages/index.astro", [item("/about", hint: .wpPage)], tagline: "Pots for every day")
        #expect(page.contains("<li><a href=\"/about/\">Title &lt;1&gt;</a></li>"))
        #expect(page.contains("<p>Pots for every day</p>") && page.contains("description=\"Pots for every day\""))
        #expect(!page.contains("getRecentIndexItems") && !page.contains("posts"))
    }

    @Test("The name of a post with a password isn't on the home page")
    func passwords() throws {
        let secret = item("/secret", title: "Secret", hadPassword: true)
        let page = try homePage("src/pages/index.astro", [item("/about", hint: .wpPage), secret])
        #expect(page.contains("href=\"/about/\"") && !page.contains("Secret"))
        // Nothing to link to, so the newest posts show as soon as one is published.
        #expect(try homePage("src/pages/index.astro", [secret]).contains("posts.length > 0"))
    }

    @Test("A ready-made design keeps its page, with the name of the site")
    func design() throws {
        let page = try homePage("packs/astropaper/src/pages/index.astro", [item("/a")], name: "Pots")
        #expect(page.contains("<h1>Pots</h1>") && page.contains("PostListItem") && !page.contains("ready to customize"))
    }

    @Test("A home page from the old site stays")
    func own() throws {
        #expect(try homePage("src/pages/index.astro", [item("/", hint: .wpPage, isHomePage: true)]).contains("Hello, internet"))
    }
}
