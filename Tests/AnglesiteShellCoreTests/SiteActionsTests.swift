import AnglesiteCore
import AnglesiteSiteModel
import Foundation
import Testing
@testable import AnglesiteShellCore

/// A site on disk with its own history, and its actions.
@MainActor
private struct TestSite {
    let package: AnglesitePackage
    let undo = UndoManager()
    let actions: SiteActions
    var source: URL { package.sourceURL }

    init(_ files: [String: String]) async throws {
        package = AnglesitePackage(url: FileManager.default.temporaryDirectory.appending(path: "actions-\(UUID().uuidString).anglesite"))
        try FileManager.default.createDirectory(at: package.sourceURL, withIntermediateDirectories: true)
        try package.writeMarker(.init(siteID: UUID(), displayName: "Test", createdDate: Date(timeIntervalSince1970: 0)))
        for (path, text) in files {
            let url = package.sourceURL.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        undo.groupsByEvent = false
        actions = SiteActions(source: package.sourceURL, undoManager: undo)
        try await git("init", "--quiet")
        try await git("config", "user.name", "test")
        try await git("config", "user.email", "test@example.com")
        try await git("add", "-A")
        try await git("commit", "--quiet", "-m", "start")
    }

    @discardableResult
    func git(_ arguments: String...) async throws -> String {
        let result = try await ProcessSupervisor.shared.run(
            source: "test", executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: arguments, currentDirectoryURL: source)
        #expect(result.exitCode == 0, "\(result.stderr)")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func text(_ path: String) -> String? { try? String(contentsOf: source.appending(path: path), encoding: .utf8) }
    var contents: SiteContents { SitePages.read(package) }
    func item(_ route: String) throws -> SiteItem { try #require(contents.item(at: route)) }
    func remove() { try? FileManager.default.removeItem(at: package.url) }

    /// Undo and Redo work after they return, and the files show when they are done.
    func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<500 where !isDone() { try await Task.sleep(for: .milliseconds(10)) } // sleep-is-subject
        #expect(isDone())
    }

    static let about = """
        ---
        import BaseLayout from "../layouts/BaseLayout.astro";
        import "../scripts/menu";
        ---
        <BaseLayout title="About us">
          <a href="../contact/">Contact</a>
        </BaseLayout>

        """
    static let files = [
        "src/pages/index.astro": "<h1>Home</h1>\n", "src/pages/about.astro": about,
        "src/layouts/BaseLayout.astro": "<slot />\n", "src/scripts/menu.ts": "export {};\n",
        "src/content/blog/first.md": "---\ntitle: First\ndraft: true\n---\n\nHello.\n",
        "src/content.config.ts": """
            import { glob } from "astro/loaders";
            const blog = defineCollection({
              loader: glob({ pattern: "**/*.md", base: "./src/content/blog" }),
              schema: z.object({
                title: z.string(), pubDate: z.coerce.date(), description: z.string().optional(),
                draft: z.boolean().default(false),
              }),
            });
            export const collections = { blog };

            """,
    ]
}

@Suite("What the owner does with pages and posts") @MainActor
struct SiteActionsTests {
    @Test("Undo takes back what a change of the style wrote")
    func style() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        let page = "src/pages/index.astro"
        let after = "<h1 class=\"ang-1\">Home</h1>\n"
        try Data(after.utf8).write(to: site.source.appending(path: page))
        site.actions.register(style: [.init(relativePath: page, before: TestSite.files[page], after: after)])
        #expect(site.undo.undoActionName == "Change Style")
        site.undo.undo()
        try await site.wait { site.text(page) == TestSite.files[page] }
        site.undo.redo()
        try await site.wait { site.text(page) == after }
    }

    @Test("a new page has its address, is in the history, and goes away with Undo")
    func addPage() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        #expect(await site.actions.addPage(title: "Our Team", address: "") == .done(route: "/our-team"))
        #expect(site.contents.item(at: "/our-team")?.title == "Our Team")
        #expect(try await site.git("status", "--porcelain") == "")
        guard case .failed(let failure) = await site.actions.addPage(title: "Team", address: "our-team") else {
            Issue.record("two pages have one address")
            return
        }
        #expect(failure.summary.contains("already exists"))

        site.undo.undo()
        try await site.wait { site.text("src/pages/our-team.astro") == nil }
        #expect(site.undo.canRedo)
    }

    @Test("a new post is hidden, and the owner shows it to visitors")
    func addPost() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        #expect(SiteActions.canAddPosts(to: site.source))
        let added = await site.actions.addPost(title: "Second")
        #expect(added == .done(route: "/blog/second/"))
        let post = try site.item("/blog/second/")
        #expect(post.isDraft && post.collection == "blog")
        let settings = PageSettings(post, actions: site.actions)
        #expect(await settings.setDraft(false) == .done(route: nil))
        #expect(try !site.item("/blog/second/").isDraft)
    }

    @Test("a page that moves keeps its layout, and its old address leads to the new one")
    func movePage() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        let settings = PageSettings(try site.item("/about"), actions: site.actions)
        #expect(settings.address == "about" && settings.addressStart == "/" && settings.canChangeAddress)

        #expect(await settings.setAddress("Club/About Us") == .done(route: "/club/about-us/"))
        #expect(site.text("src/pages/about.astro") == nil)
        let moved = try #require(site.text("src/pages/club/about-us.astro"))
        #expect(moved.contains(#"from "../../layouts/BaseLayout.astro""#))
        #expect(moved.contains(#"import "../../scripts/menu""#))
        #expect(moved.contains(#"href="../contact/""#))
        #expect(try RedirectsStore(sourceDirectory: site.source).load() == [.init(source: "/about", destination: "/club/about-us/")])
        #expect(try await site.git("status", "--porcelain") == "")

        // Back again: nothing leads in a circle.
        let back = PageSettings(try site.item("/club/about-us"), actions: site.actions)
        #expect(await back.setAddress("about") == .done(route: "/about/"))
        #expect(site.text("src/pages/about.astro") == TestSite.about)
        #expect(try RedirectsStore(sourceDirectory: site.source).load() == [.init(source: "/club/about-us", destination: "/about/")])

        site.undo.undo()
        try await site.wait { site.text("src/pages/about.astro") == nil && site.text("src/pages/club/about-us.astro") != nil }
    }

    @Test("an address that can't be used changes nothing")
    func refusedAddresses() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        let about = PageSettings(try site.item("/about"), actions: site.actions)
        #expect(await about.setAddress("!?") == .failed(ShellFailureCopy.move(.noAddress)))
        #expect(await about.setAddress("About") == .done(route: nil))
        try Data("x".utf8).write(to: site.source.appending(path: "src/pages/contact.md"))
        #expect(await about.setAddress("contact") == .failed(ShellFailureCopy.move(.taken("/contact"))))
        let home = PageSettings(try site.item("/"), actions: site.actions)
        #expect(!home.canChangeAddress)
        #expect(await home.setAddress("start") == .failed(ShellFailureCopy.move(.cannotMove)))
        #expect(site.text("redirects.json") == nil)
    }

    @Test("a post moves in its collection, and its title and text change")
    func changePost() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        let settings = PageSettings(try site.item("/blog/first/"), actions: site.actions)
        #expect(settings.address == "first" && settings.addressStart == "/blog/" && settings.text == "Hello.")
        #expect(await settings.setTitle("The first one") == .done(route: nil))
        #expect(await settings.setText("Hello.\r\rA second line.") == .done(route: nil))
        #expect(await settings.setDescription("What it is about") == .done(route: nil))
        let text = try #require(site.text("src/content/blog/first.md"))
        #expect(text.contains(#"title: "The first one""#) && text.hasSuffix("---\n\nHello.\n\nA second line.\n"))
        #expect(text.contains("What it is about"))
        #expect(await settings.setTitle(" ") == .failed(ShellFailureCopy.emptyTitle))

        #expect(await settings.setAddress("The One") == .done(route: "/blog/the-one/"))
        #expect(site.text("src/content/blog/the-one.md") != nil)
        // The list of pages gets the new file later, and the owner goes on at once.
        #expect(settings.hasLeft("src/content/blog/first.md") && settings.address == "the-one")
        #expect(settings.isPage(at: "/blog/the-one") && settings.isPage(at: "/blog/first/") && !settings.isPage(at: "/about"))
        #expect(await settings.setDescription("What it is") == .done(route: nil))
        #expect(await settings.setDescription("What it is about") == .done(route: nil))
        settings.update(try site.item("/blog/the-one/"))
        #expect(settings.item.title == "The first one" && settings.description == "What it is about")
    }

    @Test("two fast changes both hold, before the list of pages has the first one")
    func fastChanges() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        let old = try site.item("/blog/first/")
        let settings = PageSettings(old, actions: site.actions)
        #expect(await settings.setDraft(false) == .done(route: nil))
        #expect(await settings.setTitle("Second") == .done(route: nil))
        settings.update(old)
        #expect(!settings.item.isDraft && settings.item.title == "Second", "the list is late")
        #expect(await settings.setDraft(true) == .done(route: nil))
        #expect(await settings.setTitle("First") == .done(route: nil))
        #expect(try site.item("/blog/first/").isDraft)
        #expect(try site.item("/blog/first/").title == "First")

        #expect(await settings.setTitle("Third") == .done(route: nil))
        #expect(await settings.setAddress("third") == .done(route: "/blog/third/"))
        settings.update(old)
        #expect(settings.item.title == "Third" && settings.item.file == "src/content/blog/third.md", "the list has the old file")
    }

    @Test("a post whose own text has its address doesn't move, and a link to a folder stays as it is")
    func ownAddress() async throws {
        var files = TestSite.files
        files["src/content/blog/second.md"] = "---\ntitle: Second\nslug: second\n---\n\nHello.\n"
        files["src/pages/club/index.astro"] = "<a href=\"../blog/\">Blog</a>\n<img src=\"../blog/map.svg\">\n"
        files["src/pages/blog/map.svg"] = "<svg/>"
        let site = try await TestSite(files)
        defer { site.remove() }
        let post = PageSettings(try site.item("/blog/second/"), actions: site.actions)
        #expect(await post.setAddress("other") == .failed(ShellFailureCopy.move(.cannotMove)))
        #expect(site.text("src/content/blog/second.md") != nil)
        let club = PageSettings(try site.item("/club"), actions: site.actions)
        #expect(await club.setAddress("team") == .done(route: "/team/"))
        #expect(site.text("src/pages/team.astro") == "<a href=\"../blog/\">Blog</a>\n<img src=\"./blog/map.svg\">\n")
    }

    @Test("a page goes, and Undo brings it back as it was")
    func delete() async throws {
        let site = try await TestSite(TestSite.files)
        defer { site.remove() }
        let item = try site.item("/about")
        let change = Task { await site.actions.delete(item) }
        try await site.wait { site.text("src/pages/about.astro") == nil }
        // The file goes before its change is in the site's history, and Undo waits for that.
        await site.actions.running.finish()
        #expect(site.undo.canUndo)
        #expect(await change.value == .done(route: nil))
        #expect(site.contents.item(at: "/about") == nil)
        site.undo.undo()
        try await site.wait { site.text("src/pages/about.astro") == TestSite.about }
        // A step writes the whole file, so a teammate's change in the same file ends the steps.
        try await site.wait { site.undo.canRedo }
        site.actions.forgetSteps(changing: ["src/pages/index.astro"])
        #expect(site.undo.canRedo)
        site.actions.forgetSteps(changing: ["src/pages/about.astro"])
        #expect(!site.undo.canRedo && !site.undo.canUndo)
        #expect(await site.actions.duplicate(try site.item("/about")) == .done(route: "/about-us-copy"))
    }
}
