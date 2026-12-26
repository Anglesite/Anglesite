import Foundation
import Testing
@testable import AnglesiteCore

/// The question before a publish from Siri or Shortcuts names what goes live (#2757).
@Suite("PublishChanges (#2757)")
struct PublishChangesTests {
    typealias Repo = PublishCheckoutTests.Fixture

    // MARK: Words

    private func question(_ changes: [PublishChanges.Change]?) -> String {
        PublishChanges.confirmation(siteName: "Harbor Bakery", changes: changes.map(PublishChanges.init(changes:)))
    }

    @Test("the question names the changes, says that nothing is new, or says that it can't tell")
    func words() {
        #expect(question([.newPage("Holiday hours"), .edited("Menu")])
            == "Publish Harbor Bakery? Visitors will see 2 changes: the new page “Holiday hours” and an edit to “Menu”.")
        #expect(question([.editedHomePage])
            == "Publish Harbor Bakery? Visitors will see 1 change: an edit to the home page.")
        #expect(question([.newPost("Rye"), .removed("Specials"), .design])
            == "Publish Harbor Bakery? Visitors will see 3 changes: the new post “Rye”, the removal of “Specials”, and a change to the design.")
        #expect(question([.workings])
            == "Publish Harbor Bakery? There is a change to how the site works. Visitors may not see a difference.")
        #expect(question([]) == "Harbor Bakery is up to date. Publish it again?")
        #expect(question(nil) == "Publish Harbor Bakery? Visitors will see the site as it is now in Anglesite.")
    }

    @Test("more than three changes: the number, and the first three names")
    func manyChanges() {
        #expect(question([.newPage("A"), .edited("B"), .edited("C"), .edited("D"), .design])
            == "Publish Harbor Bakery? Visitors will see 5 changes, including the new page “A”, an edit to “B”, and an edit to “C”.")
    }

    // MARK: Sorting files into changes

    private func changes(_ files: [SourceDiff.File]) -> [PublishChanges.Change] {
        PublishChanges(files: files, isEntry: { $0.hasPrefix("src/content/") && $0.hasSuffix(".md") }).changes
    }

    private func post(_ title: String, draft: Bool = false) -> String {
        "---\ntitle: \(title)\ndraft: \(draft)\n---\nText\n"
    }

    @Test("a page has its title, or a name from its address")
    func pageNames() {
        #expect(changes([
            .init(path: "src/pages/menu.astro", before: #"<Layout title="Menu">a"#, after: #"<Layout title="Our menu">b"#),
            .init(path: "src/pages/opening-hours.astro", before: nil, after: "<p>Nine to five</p>"),
            .init(path: "src/pages/index.astro", before: "a", after: #"<Layout title="Welcome">"#),
            .init(path: "src/pages/old/index.md", before: "# Old", after: nil),
        ]) == [.newPage("Opening hours"), .edited("Our menu"), .editedHomePage, .removed("Old")])
    }

    @Test("visitors don't see a draft, so it is a change only when it stops or starts being one")
    func drafts() {
        #expect(changes([
            .init(path: "src/content/notes/a.md", before: nil, after: post("A", draft: true)),
            .init(path: "src/content/notes/b.md", before: post("B", draft: true), after: post("B2", draft: true)),
            .init(path: "src/content/notes/c.md", before: post("C", draft: true), after: post("C")),
            .init(path: "src/content/notes/d.md", before: post("D"), after: post("D", draft: true)),
            .init(path: "src/content/notes/e.md", before: post("E", draft: true), after: nil),
        ]) == [.newPost("C"), .removed("D")])
    }

    @Test("a file that only moved is one change")
    func moved() {
        #expect(changes([
            .init(path: "src/pages/food.md", before: nil, after: "---\ntitle: Menu\n---\n"),
            .init(path: "src/pages/menu.md", before: "---\ntitle: Menu\n---\n", after: nil),
        ]) == [.moved("Menu")])
    }

    @Test("what is on many pages is one change, however many files it has")
    func sharedParts() {
        #expect(changes([
            .init(path: "data/community-members/a.json", before: nil, after: ""),
            .init(path: "data/interactions/wm-1.json", before: nil, after: ""),
            .init(path: "data/interactions/wm-2.json", before: "", after: nil),
            .init(path: "package.json", before: "", after: ""),
            .init(path: "public/images/bread.jpg", before: "", after: ""),
            .init(path: "redirects.json", before: "", after: ""),
            .init(path: "src/components/Card.astro", before: "", after: ""),
            .init(path: "src/data/profile.json", before: "", after: ""),
            .init(path: "src/layouts/BaseLayout.astro", before: "", after: ""),
            .init(path: "src/pages/blog/[slug].astro", before: "", after: ""),
            .init(path: "src/styles/global.css", before: "", after: ""),
        ]) == [.profile, .design, .replies, .community, .media, .workings])
    }

    @Test("a file that visitors can't see isn't a change", arguments: [
        ".gitignore", ".env.schema", "README.md", "DESIGN.md", "docs/social-calendar.md", "tsconfig.json",
        "src/lib/schema.test.ts", "integrations/docs/effects.md", "src/content/inbox/refund-1a2b3c4d.markdown",
    ])
    func unseenFiles(path: String) {
        #expect(changes([.init(path: path, before: "", after: "")]) == [])
    }

    @Test("a new picture or component is not a change of its own: the page that shows it is")
    func newParts() {
        #expect(changes([
            .init(path: "public/images/rye.jpg", before: nil, after: ""),
            .init(path: "src/components/Sparkles.astro", before: nil, after: ""),
            .init(path: "src/pages/menu.astro", before: "a", after: "b"),
        ]) == [.edited("Menu")])
    }

    @Test("a title is on one line and has a limit")
    func longTitles() {
        let long = String(repeating: "a", count: 80)
        #expect(changes([
            .init(path: "src/pages/a.md", before: nil, after: "---\ntitle: \"Two\\nlines\"\n---\n"),
            .init(path: "src/pages/b.md", before: nil, after: "---\ntitle: \(long)\n---\n"),
        ]) == [.newPage("Two lines"), .newPage(String(long.prefix(60)) + "…")])
    }

    // MARK: Comparing with the last publish

    /// A `Config/` whose newest publish was built from `commit`.
    private func config(publishedFrom commit: String?, beside repo: Repo) async throws -> URL {
        let config = repo.host.deletingLastPathComponent().appendingPathComponent("Config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try await PublishHistoryStore(configDirectory: config).append(PublishHistoryEntry(
            versionID: "v1", deploymentID: "d1", publishedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sourceCommit: commit, origin: .edit))
        return config
    }

    @Test("the committed files are compared with the commit of the last publish")
    func comparesWithLastPublish() async throws {
        let repo = try Repo()
        defer { try? FileManager.default.removeItem(at: repo.host.deletingLastPathComponent()) }
        try Repo.write("---\ntitle: Menu\n---\nBread\n", repo.host, "src/pages/menu.md")
        try Repo.write(post("Old news"), repo.host, "src/content/notes/old-news.md")
        let published = try repo.commit("published")
        let config = try await config(publishedFrom: published, beside: repo)
        func read() async -> PublishChanges? {
            await PublishChanges.read(sourceDirectory: repo.host, configDirectory: config)
        }
        #expect(await read() == PublishChanges(changes: []))

        try Repo.write("---\ntitle: Menu\n---\nBread and cake\n", repo.host, "src/pages/menu.md")
        #expect(await read() == PublishChanges(changes: []), "a publish leaves out what isn't committed")

        try Repo.write("# Hours\n", repo.host, "src/pages/visit/holiday hours é.md")
        try Repo.write(post("Rye is back"), repo.host, "src/content/notes/rye.md")
        try Repo.write(post("Secret", draft: true), repo.host, "src/content/notes/secret.md")
        try FileManager.default.removeItem(at: repo.host.appendingPathComponent("src/content/notes/old-news.md"))
        try Repo.write("---\nsubject: Refund\n---\n", repo.host, "src/content/inbox/refund-1a2b3c4d.md")
        try Repo.write("body {}\n", repo.host, "src/layouts/Base.astro")
        _ = try repo.commit("two pages")
        #expect(await read() == PublishChanges(changes: [
            .newPost("Rye is back"), .newPage("Holiday hours é"), .edited("Menu"), .removed("Old news"),
        ]))
    }

    @Test("without a commit to compare with, the app can't tell")
    func cannotCompare() async throws {
        let repo = try Repo()
        defer { try? FileManager.default.removeItem(at: repo.host.deletingLastPathComponent()) }
        let source = repo.host
        let head = try Repo.git(["rev-parse", "HEAD"], in: source)
        let unrecorded = try await config(publishedFrom: nil, beside: repo)
        let unknown = try await config(publishedFrom: String(repeating: "0", count: 39) + "1", beside: repo)
        #expect(await PublishChanges.read(sourceDirectory: source, configDirectory: source) == nil, "never published")
        #expect(await PublishChanges.read(sourceDirectory: source, configDirectory: unrecorded) == nil)
        #expect(await PublishChanges.read(sourceDirectory: source, configDirectory: unknown) == nil)

        // Only publishes to Cloudflare are in the history, so on another host its last entry is old.
        let recorded = try await config(publishedFrom: head, beside: repo)
        #expect(await PublishChanges.read(sourceDirectory: source, configDirectory: recorded) != nil)
        try Repo.write(#"{"version": 1, "deployTarget": "\#(GitHubPagesDeployTarget.id)"}"#, source, "anglesite.json")
        #expect(await PublishChanges.read(sourceDirectory: source, configDirectory: recorded) == nil)
    }
}
