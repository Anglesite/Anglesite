import Testing
import Foundation
@testable import AnglesiteCore

struct HomepageWriterTests {
    private let astro = """
    ---
    import BaseLayout from "../layouts/BaseLayout.astro";
    ---

    <BaseLayout
      title="Welcome — Your New Anglesite Business Website"
      description="Your business website is ready to set up in Anglesite."
    >
      <h1>Welcome</h1>
      <p>This site is ready to customize in Anglesite. Open the app to edit your pages, add content, and publish when you're ready.</p>
    </BaseLayout>
    """

    @Test("fills the headline and blurb")
    func fillsHeadlineAndBlurb() {
        let out = HomepageWriter.fill(astro, headline: "Blue Bottle", blurb: "Neighborhood coffee in Oakland.", tagline: "Coffee, slow-roasted.")
        #expect(out.contains(#"title="Blue Bottle""#))
        #expect(out.contains(#"description="Neighborhood coffee in Oakland.""#))
        #expect(out.contains("<h1>Blue Bottle</h1>"))
        #expect(out.contains("<p>Neighborhood coffee in Oakland.</p>"))
        #expect(!out.contains("/start"))
    }

    @Test("an empty blurb leaves the intro default and uses tagline for the description")
    func emptyBlurbLeavesIntroDefaultAndUsesTaglineForDescription() {
        let out = HomepageWriter.fill(astro, headline: "Acme", blurb: "", tagline: "We do things.")
        #expect(out.contains(#"description="We do things.""#))
        #expect(out.contains("<h1>Acme</h1>"))
        // When no blurb is provided, the intro paragraph keeps the template default.
        #expect(out.contains("ready to customize in Anglesite"))
    }

    @Test("escapes attribute and markup characters")
    func escapesAttributeAndMarkup() {
        let out = HomepageWriter.fill(astro, headline: "Tom & \"Jerry\"", blurb: "1 < 2 & 3", tagline: "")
        // Astro gives a component these characters as they are, and escapes them itself.
        #expect(out.contains(#"title='Tom & "Jerry"'"#))
        #expect(out.contains(#"description="1 < 2 & 3""#))
        #expect(out.contains("<h1>Tom &amp; &quot;Jerry&quot;</h1>"))
        #expect(out.contains("<p>1 &lt; 2 &amp; 3</p>"))
    }

    // DRIFT GUARD: each home page that the app can scaffold must still contain the exact strings
    // HomepageWriter replaces. If the template changes them, fill() would silently no-op
    // and ship template copy instead of the owner's content.
    @Test("the home page of the template, of an EmDash site and of each theme pack has all its placeholders",
          arguments: ["", "emdash/first-pages/", "packs/astropaper/", "packs/astroplate/", "packs/astrowind/", "packs/cactus/", "packs/starfolio/"])
    func realIndexAstroContainsAllPlaceholders(folder: String) throws {
        let src = try String(contentsOf: Self.templateURL().appendingPathComponent(folder.hasSuffix("first-pages/") ? "\(folder)pages/index.astro" : "\(folder)src/pages/index.astro"), encoding: .utf8)
        let placeholders = folder.hasPrefix("packs/") ? HomepageWriter.pack : HomepageWriter.template
        #expect(src.contains(placeholders.title))
        #expect(src.contains(placeholders.heading))
        #expect(src.contains(placeholders.description))
        #expect(src.contains(placeholders.intro))
    }

    @Test("the owner's words replace the text of the template's home page")
    func fillsTheTemplatesOwnHomePage() throws {
        let src = try String(contentsOf: Self.templateURL().appendingPathComponent("src/pages/index.astro"), encoding: .utf8)
        let out = HomepageWriter.fill(src, headline: "Blue Bottle", blurb: "Coffee in Oakland.", tagline: "")
        #expect(out.contains(#"title="Blue Bottle""#))
        #expect(out.contains(#"description="Coffee in Oakland.""#))
        #expect(out.contains("<h1>Blue Bottle</h1>"))
        #expect(out.contains("<p>Coffee in Oakland.</p>"))
        #expect(!out.contains("brand new") && !out.contains("Hello, internet"))
    }

    // Injection coverage: markup-breaking chars in the headline must be escaped in the <h1>.
    @Test("a headline with angle brackets is escaped")
    func headlineWithAngleBracketsIsEscaped() {
        let astro = "<h1>Welcome</h1>"
        let out = HomepageWriter.fill(astro, headline: "</h1><script>", blurb: "", tagline: "")
        #expect(out.contains("<h1>&lt;/h1&gt;&lt;script&gt;</h1>"))
        #expect(!out.contains("<script>"))
    }

    /// The in-repo template (Resources/Template/).
    static func templateURL() -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return repoRoot.appendingPathComponent("Resources/Template")
    }
}
