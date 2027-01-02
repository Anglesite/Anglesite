import Foundation

/// The home page of a new site when the old one had no page for it: many blogs show their newest posts there,
/// and an export file says nothing about that (#1615).
public enum ImportHomePage {
    /// The template's home page tells visitors that the site is brand new, so this one goes in its place. It
    /// has the same texts to fill in (``HomepageWriter``).
    private static let source = """
    ---
    import BaseLayout from "../layouts/BaseLayout.astro";
    import IndexEntry from "../components/IndexEntry.astro";
    import { getRecentIndexItems } from "../lib/collection-index-astro.ts";
    // anglesite:imports — integration component imports are injected here on setup

    const posts = await getRecentIndexItems("blog", 10);
    ---

    <BaseLayout
      \(HomepageWriter.template.title)
      \(HomepageWriter.template.description)
    >
      <section class="hero">
        \(HomepageWriter.template.heading)
        \(HomepageWriter.template.intro)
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

    """

    /// Writes the home page, if the import brought none. The one of a ready-made design stays, and gets the
    /// name of the site.
    ///
    /// - Parameters:
    ///   - content: What the import wrote.
    ///   - now: The time that the import used.
    ///   - siteName: The name of the new site.
    ///   - tagline: The old site's own line about itself, or an empty text.
    ///   - sourceDirectory: The new site's `Source/`.
    public static func addIfMissing(
        for content: ResolvedContent, now: Date, siteName: String, tagline: String, sourceDirectory: URL
    ) throws {
        guard !content.items.contains(where: \.isHomePage) else { return }
        let url = sourceDirectory.appendingPathComponent("src/pages/index.astro")
        var page = try String(contentsOf: url, encoding: .utf8)
        if page.contains(HomepageWriter.template.heading) {
            page = source
            if !content.items.contains(where: { $0.hint != .wpPage && !$0.hadPassword }) { page = withPages(of: content, now: now, in: page) }
        }
        page = HomepageWriter.fill(
            page, headline: siteName, blurb: tagline, tagline: tagline.isEmpty ? "The latest from \(siteName)." : tagline)
        // Without a line from the old site, these are for an owner who starts with nothing.
        for intro in [HomepageWriter.template.intro, HomepageWriter.pack.intro] {
            page = page.replacingOccurrences(of: "    \(intro)\n", with: "")
        }
        try page.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A site without posts gets links to its pages. What had a password is a draft, so nobody sees its name.
    private static func withPages(of content: ResolvedContent, now: Date, in page: String) -> String {
        let links = ContentClassifier.classify(content, now: now).filter { !$0.isLeftOut && !$0.item.hadPassword }.map { page in
            "      <li><a href=\"\(RedirectsEmitter.servedPath(for: page.destination))\">\(HomepageWriter.markup(ImportTransform.name(of: page)))</a></li>"
        }
        guard !links.isEmpty, let start = page.range(of: "  {posts.length"), let end = page.range(of: "  )}\n") else { return page }
        var page = page
        page.replaceSubrange(start.lowerBound..<end.upperBound, with: "  <section>\n    <ul>\n\(links.joined(separator: "\n"))\n    </ul>\n  </section>\n")
        for line in [
            "import IndexEntry from \"../components/IndexEntry.astro\";\n",
            "import { getRecentIndexItems } from \"../lib/collection-index-astro.ts\";\n", "\nconst posts = await getRecentIndexItems(\"blog\", 10);\n",
        ] { page = page.replacingOccurrences(of: line, with: "") }
        return page
    }
}
