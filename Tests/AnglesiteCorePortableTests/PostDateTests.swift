import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

@Suite("PostDate (#2811)")
struct PostDateTests {
    private static let site = URL(string: "https://mysite.test")!
    private static let today = time("2026-06-30T00:00:00Z")

    private static func time(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    /// Reads `value` as it stands in a file.
    private static func read(_ value: String) -> PostDate {
        PostDate(in: Frontmatter.parse("---\npubDate: \(value)\n---\n"), keys: ["pubDate"])
    }

    /// Each date is the one that Astro 7.5.2 gives a `z.coerce.date()` field, in a build in UTC.
    @Test("reads a date as the site's build does", arguments: [
        ("2022-07-08", "2022-07-08T00:00:00Z"),
        ("\"2022-07-08\"", "2022-07-08T00:00:00Z"),
        ("\"2022-07-08\" # moved", "2022-07-08T00:00:00Z"),
        ("2022-7-8", "2022-07-08T00:00:00Z"),
        ("2022/07/08", "2022-07-08T00:00:00Z"),
        ("Jul 08 2022", "2022-07-08T00:00:00Z"),
        ("'July 8, 2022'", "2022-07-08T00:00:00Z"),
        ("Fri Jul 08 2022", "2022-07-08T00:00:00Z"),
        ("8 Jul 2022", "2022-07-08T00:00:00Z"),
        ("Sept 8 2022", "2022-09-08T00:00:00Z"),
        ("07/08/2022", "2022-07-08T00:00:00Z"),
        ("2022-02-30", "2022-03-02T00:00:00Z"),
        ("2022-07-08 10:00", "2022-07-08T10:00:00Z"),
        ("2022-07-08 9:05:30", "2022-07-08T09:05:30Z"),
        ("2022-07-08T10:00:00", "2022-07-08T10:00:00Z"),
        ("2022-07-08T10:00:00.000Z", "2022-07-08T10:00:00Z"),
        ("2022-07-08T10:00:00+02:00", "2022-07-08T08:00:00Z"),
        ("2022-07-08 10:00:00 -0730", "2022-07-08T17:30:00Z"),
        ("2022-07-08T24:00:00Z", "2022-07-09T00:00:00Z"),
        ("July 8, 2022 12:04 AM", "2022-07-08T00:04:00Z"),
        ("July 8, 2022 3:04 PM EST", "2022-07-08T20:04:00Z"),
        ("Fri, 08 Jul 2022 10:00:00 GMT", "2022-07-08T10:00:00Z"),
        ("Fri Jul 08 2022 10:00:00 GMT-0700 (Pacific Daylight Time)", "2022-07-08T17:00:00Z"),
    ])
    func readsDate(value: String, expected: String) {
        #expect(Self.read(value) == .known(Self.time(expected)))
    }

    @Test("keeps the milliseconds")
    func milliseconds() throws {
        let date = try #require(Self.read("2022-07-08T10:00:00.250Z").date)
        #expect(abs(date.timeIntervalSince(Self.time("2022-07-08T10:00:00Z")) - 0.25) < 0.0001)
    }

    @Test("doesn't guess at another form", arguments: [
        "soon", "13/07/2022", "2022-13-01", "2022-07-32", "20220708", "2022", "Smarch 8 2022", "8 juillet 2022",
        "2022-07-08 25:00", "2022-07-08 10:60", "2022-07-08 13:00 PM", "2022-07-08 10:00 CEST", "[2022-07-08]", "true",
    ])
    func unreadable(value: String) {
        #expect(Self.read(value) == .unreadable)
    }

    @Test("the first field with a value is the date")
    func fieldOrder() {
        let keys = ["publishDate", "date"]
        #expect(PostDate(in: ["publishDate": .string(""), "date": .string("Jul 08 2022")], keys: keys)
            == .known(Self.time("2022-07-08T00:00:00Z")))
        #expect(PostDate(in: ["publishDate": .string("soon"), "date": .string("2022-07-08")], keys: keys) == .unreadable)
        #expect(PostDate(in: ["publishDate": .string("null"), "title": .string("Hi")], keys: keys) == .missing)
    }

    /// Each line is one that Astro 7.5.2 reads as January 30, 2027.
    @Test("reads the date line in each form that YAML allows", arguments: [
        "\"pubDate\": 2027-01-30", "'pubDate': 2027-01-30", "pubDate : 2027-01-30", "\"pubDate\" : \"2027-01-30\" # soon",
        "pubDate:\n  2027-01-30", "pubDate:\n  2027-01-30 # soon", "pubDate: # soon\n  2027-01-30",
        "pubDate:\n  # soon\n  '2027-01-30'", "pubDate:\n  2027-01-30T00:00:00.000Z",
    ])
    func readsDateLine(line: String) {
        let post = Frontmatter.parse("---\ntitle: Later\n\(line)\ntags: [a]\n---\n")
        #expect(PostDate(in: post, keys: ["pubDate"]) == .known(Self.time("2027-01-30T00:00:00Z")))
        #expect(post["title"] == .string("Later"))
        #expect(post["tags"] == .array(["a"]))
    }

    @Test("a # is a comment only where YAML has one", arguments: [
        ("C# and F#", "C# and F#"), ("https://a.example/#top", "https://a.example/#top"), ("It's # new", "It's"),
        ("\"No # here\" # new", "No # here"), ("\"A \\\" # b\"", "A \" # b"), ("'It''s # here'", "It's # here"),
        ("\n  https://a.example/ # new", "https://a.example/"), ("\n  name: Sam # new", ""),
    ])
    func comments(value: String, expected: String) {
        #expect(Frontmatter.parse("---\ntitle: \(value)\n---\n")["title"] == .string(expected))
    }

    @Test("a comment isn't part of a list's items")
    func listComments() {
        let post = Frontmatter.parse(
            "---\nposse: # where\n  - mastodon # main\n  - 'a # b'\ntags: [what's new, \"c # d\"] # note\n---\n")
        #expect(post["posse"] == .array(["mastodon", "a # b"]))
        #expect(post["tags"] == .array(["what's new", "c # d"]))
    }

    @Test("an edit changes the value of a line, and leaves its comment")
    func editorKeepsComments() {
        let source = """
        ---
        "title": Old # working title
        draft : true # wip
        tags: [a] # topics
        posse:
          - mastodon # main
        pubDate:
          2027-01-30 # soon
        ---
        Hi.

        """
        var document = FrontmatterDocument.parse(source)
        #expect(document.serialized() == source)
        #expect(document.value(for: "draft") == .bool(true))
        #expect(document.value(for: "posse") == .array(["mastodon"]))
        #expect(document.value(for: "pubDate") == .string("2027-01-30"))
        // An edit writes these whole, without the comments in them, so a form shows them locked.
        #expect(!document.isReadInFull("posse"))
        #expect(!document.isReadInFull("pubDate"))

        document.set(.string("New"), for: "title")
        document.set(.bool(false), for: "draft")
        document.set(.array(["a", "b"]), for: "tags")
        #expect(document.serialized() == """
        ---
        title: "New" # working title
        draft: false # wip
        tags: # topics
          - "a"
          - "b"
        posse:
          - mastodon # main
        pubDate:
          2027-01-30 # soon
        ---
        Hi.

        """)
    }

    @Test("adding a syndication address leaves the comment on the key's line", arguments: [
        ("syndication: # later", "syndication: # later\n  - https://b.example/"),
        ("syndication: [https://a.example/] # mine", "syndication: # mine\n  - https://a.example/\n  - https://b.example/"),
        ("syndication:\n  - https://b.example/ # there", "syndication:\n  - https://b.example/ # there"),
    ])
    func syndicationComments(line: String, expected: String) {
        #expect(SyndicationFrontmatter.adding(urls: ["https://b.example/"], to: "---\n\(line)\n---\nHi.\n")
            == "---\n\(expected)\n---\nHi.\n")
    }

    // MARK: - The start of the file

    @Test("a line above the first --- that isn't blank, or a space before it, means no fields, as in Astro", arguments: [
        "Hi.\n---\n", " ---\n", "\n ---\n", "\u{FEFF} ---\n", "\n\u{FEFF}---\n", "\n----\n",
    ])
    func noFields(start: String) {
        let file = start + "title: One\n---\nHi.\n"
        #expect(Frontmatter.parse(file).isEmpty)
        #expect(Frontmatter.closingFenceIndex(of: file.components(separatedBy: "\n")) == nil)
    }

    @Test("an empty block has no fields, and the text below it stays text", arguments: ["\n", "\r\n"])
    func emptyBlock(newline: String) {
        for text in ["Hi.\n", "Hello\ndraft: true\n\n---\nmore\n"] {
            let file = ("---\n---\n" + text).replacingOccurrences(of: "\n", with: newline)
            #expect(Frontmatter.parse(file).isEmpty)
            #expect(Frontmatter.body(file) == text.replacingOccurrences(of: "\n", with: newline))
            #expect(FrontmatterDocument.parse(file).keys.isEmpty)
            #expect(FrontmatterDocument.parse(file).serialized() == file)
        }
    }

    @Test("an edit keeps the blank lines above the first ---, and doesn't add a second block", arguments: starts)
    func editorsKeepTheStart(start: String) throws {
        let newline = start.contains("\r\n") ? "\r\n" : "\n"
        func file(_ fields: String, end: String = "---") -> String {
            start + (fields + "\(end)\nHi.\n").replacingOccurrences(of: "\n", with: newline)
        }
        let source = file("title: One\n", end: "--- ")
        #expect(Frontmatter.parse(source) == ["title": .string("One")])
        #expect(Frontmatter.body(file("title: One\n")) == "Hi.\(newline)")

        var document = FrontmatterDocument.parse(source)
        #expect(document.serialized() == source)
        document.set(.string("Two"), for: "title")
        #expect(document.serialized() == file("title: \"Two\"\n", end: "--- "))

        #expect(PageTitleEditor.rewrite(contents: source, fileExtension: "md", newTitle: "Two")
            == .success(file("title: \"Two\"\n", end: "--- ")))
        #expect(PageTitleEditor.rewrite(contents: file("a: b\n"), fileExtension: "md", newTitle: "Two")
            == .success(file("title: \"Two\"\na: b\n")))
        #expect(SyndicationFrontmatter.adding(urls: ["https://b.example/"], to: source)
            == file("title: One\nsyndication:\n  - https://b.example/\n", end: "--- "))
        #expect(BlogrollFeedFrontmatter.setting(feedURL: "https://b.example/feed", in: source)
            == file("title: One\nfeedURL: \"https://b.example/feed\"\n", end: "--- "))
    }

    // MARK: - What goes out

    private static func note(_ date: String?, target: String) -> String {
        "---\n\(date.map { "publishDate: \($0)\n" } ?? "")posse: mastodon\n---\nSee https://\(target).example/ too.\n"
    }

    @Test("a future date in any form keeps a post back", arguments: [
        "Jul 08 2026", "2026-07-08 10:00", "2026-07-08T10:00:00.000Z", "July 8, 2026", "2026-07-08 # soon",
    ])
    func futureDateIsKeptBack(date: String) throws {
        let root = try writeSiteTree(prefix: "post-date", ["src/content/notes/later.md": Self.note(date, target: "one")])
        defer { try? FileManager.default.removeItem(at: root) }

        let social = try SocialPublishPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today)
        #expect(social == .init(entries: []))
        #expect(StandardSiteDocumentPlan.build(projectRoot: root, referenceDate: Self.today) == .init(entries: []))
        #expect(OutboxBackfillPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today) == .init(entries: []))
    }

    @Test("a draft is never sent, however its line is written", arguments: [
        "\"draft\": true", "draft : true", "draft: true # not yet", "draft:\n  true",
        "draft:\n  true # not yet", "draft: True",
    ])
    func draftIsKeptBack(line: String) throws {
        try Self.expectKeptBack(
            Self.note("2026-01-01", target: "one").replacingOccurrences(of: "posse:", with: "\(line)\nposse:"))
    }

    @Test("a draft is never sent, whatever blank space Astro accepts around its first ---", arguments: starts)
    func draftUnderBlankLines(start: String) throws {
        try Self.expectKeptBack(start + "draft: true\n" + Self.note("2026-01-01", target: "one").dropFirst("---\n".count))
    }

    /// Astro reads the fields after each of these.
    static let starts = [
        "\n---\n", "\n\n---\n", "  \n\t\n---\n", "\r\n---\r\n", "\u{FEFF}---\n", "\u{FEFF}\n---\n", "\u{A0}\n---\n", "--- \n",
    ]

    private static func expectKeptBack(_ note: String) throws {
        let root = try writeSiteTree(prefix: "post-date", ["src/content/notes/draft.md": note])
        defer { try? FileManager.default.removeItem(at: root) }

        let social = try SocialPublishPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today)
        #expect(social.isEmpty)
        #expect(StandardSiteDocumentPlan.build(projectRoot: root, referenceDate: Self.today).entries.isEmpty)
        #expect(OutboxBackfillPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today).entries.isEmpty)
        #expect(ContentScanner.scan(projectRoot: root, siteID: "site").posts.map(\.draft) == [true])
        // Micropub takes the status of a post from this value.
        let descriptor = try #require(ContentTypeRegistry().descriptor(id: "note"))
        #expect(TypedContentEditor.read(note, descriptor: descriptor)["draft"] == .flag(true))
    }

    @Test("a past date in any form is the date everywhere")
    func pastDateIsUsed() throws {
        let root = try writeSiteTree(
            prefix: "post-date", ["src/content/notes/old.md": Self.note("Jul 08 2022", target: "one")])
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Self.time("2022-07-08T00:00:00Z")

        let social = try SocialPublishPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today)
        #expect(social.entries.count == 1)
        let documents = StandardSiteDocumentPlan.build(projectRoot: root, referenceDate: Self.today)
        #expect(documents.entries.map(\.publishedAt) == [date])
        let outbox = OutboxBackfillPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today)
        #expect(outbox.entries.map(\.publishedAt) == [date])
        #expect(ContentScanner.scan(projectRoot: root, siteID: "site").posts.map(\.publishDate) == [date])
    }

    @Test("a post with an unreadable date waits, and one without a date doesn't")
    func unreadableDateWaits() throws {
        let file = "src/content/notes/unclear.md"
        let root = try writeSiteTree(prefix: "post-date", [
            file: Self.note("next Friday", target: "one"),
            "src/content/notes/undated.md": Self.note(nil, target: "two"),
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        let social = try SocialPublishPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today)
        #expect(social.entries.map(\.sourceFile) == ["src/content/notes/undated.md"])
        #expect(social.heldEntries.map(\.sourceFile) == [file])
        let documents = StandardSiteDocumentPlan.build(projectRoot: root, referenceDate: .distantFuture)
        #expect(documents.entries.map(\.path) == ["/notes/undated/"])
        #expect(documents.heldPaths == [file: "/notes/unclear/"])
        let outbox = OutboxBackfillPlan.build(projectRoot: root, siteBase: Self.site, referenceDate: Self.today)
        #expect(outbox.entries.isEmpty)
        #expect(outbox.filesWithUnreadableDate == [file])
    }

    @Test("a webmention that waits is named in the log, until it has been sent")
    func webmentionWaits() async throws {
        let root = try writeSiteTree(prefix: "post-date", [
            "Source/src/content/notes/unclear.md": Self.note("next Friday", target: "one"),
            "Config/.keep": "",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("Config")
        let logCenter = LogCenter()
        let command = WebmentionSendCommand(
            transport: { _ in
                Issue.record("a post with an unreadable date was sent")
                throw URLError(.cancelled)
            },
            logCenter: logCenter)

        await command.send(
            siteID: "s", siteDirectory: root.appendingPathComponent("Source"), configDirectory: config, siteBase: Self.site)
        #expect(await logCenter.snapshot().map(\.text) == [
            "webmention: src/content/notes/unclear.md waits, because its date can't be read. Write the date like 2026-07-08",
        ])

        let sent = WebmentionTargetPair(
            source: Self.site.appendingPathComponent("notes/unclear/"), target: URL(string: "https://one.example/")!)
        try WebmentionSentLog().recording([sent]).save(to: config)
        await command.send(
            siteID: "s", siteDirectory: root.appendingPathComponent("Source"), configDirectory: config, siteBase: Self.site)
        #expect(await logCenter.snapshot().count == 1)
    }

    @Test("a cross-post that waits is named in the log")
    func crossPostWaits() async throws {
        let root = try writeSiteTree(prefix: "post-date", [
            "Source/src/content/notes/unclear.md": Self.note("next Friday", target: "one"),
            "Config/.keep": "",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let logCenter = LogCenter()
        let command = POSSESyndicationCommand(
            credentials: { _, _ in
                .init(mastodon: .init(baseURL: URL(string: "https://mastodon.example")!, accessToken: "t"))
            },
            transport: { request in
                if request.url?.path == "/api/v1/statuses" { Issue.record("a post with an unreadable date was sent") }
                throw URLError(.cancelled)
            },
            logCenter: logCenter)

        await command.syndicate(
            siteID: "s", siteDirectory: root.appendingPathComponent("Source"),
            configDirectory: root.appendingPathComponent("Config"), siteBase: Self.site)
        let lines = await logCenter.snapshot().map(\.text)
        #expect(lines.count == 1)
        #expect(lines.first?.contains("src/content/notes/unclear.md waits") == true)

        // The same page was cross-posted from a file with another name: nothing waits.
        var ledger = POSSESyndicationLog()
        ledger.record(.init(
            sourceFile: "src/content/notes/unclear.mdx", canonicalURL: URL(string: "https://mysite.test/notes/unclear/")!,
            platform: "mastodon", syndicationURL: URL(string: "https://mastodon.example/@me/1")!, postedAt: Self.today))
        try ledger.save(to: root.appendingPathComponent("Config"))
        await command.syndicate(
            siteID: "s", siteDirectory: root.appendingPathComponent("Source"),
            configDirectory: root.appendingPathComponent("Config"), siteBase: Self.site)
        #expect(await logCenter.snapshot().filter { $0.text.contains(" waits") }.count == 1)
    }

    @Test("the entry editor shows the date, and leaves its text as it is")
    func editorKeepsText() throws {
        let note = try #require(ContentTypeRegistry().descriptor(id: "note"))
        let file = "---\npublishDate: Jul 08 2022\n---\n\nHi.\n"
        var values = TypedContentEditor.read(file, descriptor: note)
        #expect(values["publishDate"] == .date(Self.time("2022-07-08T00:00:00Z")))
        values["body"] = .text("\nHello.\n")
        #expect(TypedContentEditor.write(values, into: file, descriptor: note)
            == "---\npublishDate: Jul 08 2022\n---\n\nHello.\n")
    }
}
