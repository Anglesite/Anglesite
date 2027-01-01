import Foundation
import Testing
@testable import AnglesiteCore

/// An item that had a password on a WordPress site has the status "publish" there. It must never
/// come into the new site as something that a visitor can open.
@Suite("Import of items that had a password") struct ImportPasswordTests {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private static let password = "open-sesame"

    private struct TextConverter: ImportHTMLConverter {
        func convert(html: String) async -> (markdown: String, images: [String]) {
            (html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression),
             html.contains("<img") ? ["https://old.example/party.png"] : [])
        }
    }

    private static func item(
        _ id: Int, _ title: String, _ path: String, type: String, text: String, password: String = ""
    ) -> String {
        """
        <item>
          <title>\(title)</title>
          <link>https://old.example\(path)</link>
          <content:encoded><![CDATA[\(text)]]></content:encoded>
          <excerpt:encoded><![CDATA[]]></excerpt:encoded>
          <wp:post_id>\(id)</wp:post_id>
          <wp:post_date_gmt>2024-05-01 10:00:00</wp:post_date_gmt>
          <wp:status><![CDATA[publish]]></wp:status>
          <wp:post_type><![CDATA[\(type)]]></wp:post_type>
          <wp:post_password><![CDATA[\(password)]]></wp:post_password>
        </item>
        """
    }

    private static let navigation = [(1, "Hello"), (2, "Party"), (3, "About"), (4, "Board")].map {
        #"<!-- wp:navigation-link {"label":"\#($0.1)","id":\#($0.0),"kind":"post-type"} /-->"#
    }.joined()

    private static let export = Data("""
        <?xml version="1.0" encoding="UTF-8" ?>
        <rss version="2.0"
          xmlns:excerpt="http://wordpress.org/export/1.2/excerpt/"
          xmlns:content="http://purl.org/rss/1.0/modules/content/"
          xmlns:wp="http://wordpress.org/export/1.2/">
        <channel>
          <title>Old site</title>
          <link>https://old.example</link>
          \(item(2, "Private party", "/2024/05/party/", type: "post", text: "<p>Bring cake.<img></p>", password: password))
          \(item(1, "Hello", "/2024/05/hello/", type: "post", text: "<p>Hi.</p>"))
          \(item(4, "Board papers", "/board/", type: "page", text: "<p>Hidden minutes.</p>", password: password))
          \(item(3, "About", "/about/", type: "page", text: "<p>About us.</p>"))
          \(item(5, "Menu", "/menu/", type: "wp_navigation", text: navigation))
        </channel>
        </rss>
        """.utf8)

    /// An empty site to import into. Calls `body` with its `Source/` and `Config/`.
    private static func withSite(_ body: (_ source: URL, _ config: URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportPasswordTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source", isDirectory: true)
        let config = root.appendingPathComponent("Config", isDirectory: true)
        for folder in [source, config] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try body(source, config)
    }

    /// The text of every file in a folder, by its path in there.
    private static func files(in folder: URL) throws -> [String: String] {
        var files: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appendingPathComponent(path)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            files[path.replacingOccurrences(of: "\\", with: "/")] = try String(contentsOf: file, encoding: .utf8)
        }
        return files
    }

    @Test("the export's reader notes that an item has a password, and doesn't keep it")
    func parser() throws {
        let entries = try WXRParser.parse(Self.export).entries
        #expect(entries.map(\.hasPassword) == [true, false, true, false, false])
        #expect(!String(reflecting: entries).contains(Self.password))
    }

    @Test("a post comes in as a draft without its pictures, and a page doesn't come in")
    func exportFile() async throws {
        let (channel, entries) = try WXRParser.parse(Self.export)
        let (items, problems) = await WXRRung.items(from: entries, convert: TextConverter())
        #expect(problems.isEmpty)
        #expect(items.flatMap(\.images).isEmpty)
        let content = ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: [])

        try Self.withSite { source, config in
            let report = try ImportTransform.run(
                resolved: content, assets: [], assetsDirectory: source, sourceDirectory: source, configDirectory: config,
                now: Self.now, onStep: { _ in })
            let written = try Self.files(in: source)
            // `src/pages/_imported-draft.build.test.ts` in the template builds a site with this file.
            #expect(written["src/content/blog/party.md"] == """
                ---
                title: "Private party"
                pubDate: 2024-05-01
                draft: true
                ---

                Bring cake.
                """)
            #expect(written["src/content/blog/hello.md"]?.contains("draft: false") == true)
            #expect(written.keys.filter { $0.hasPrefix("src/pages/") } == ["src/pages/about.md"])
            #expect(report.redirects.map(\.destination) == ["/blog/hello/"])
            for (path, text) in written {
                #expect(!text.contains("Hidden minutes") && !text.contains("/board/"), "the page is in \(path)")
            }

            #expect(report.passwordDrafts == ["Private party"])
            #expect(report.passwordItemsLeftOut == ["Board papers"])
            #expect(report.plan.counts == ["blog": 2, "pages": 1])
            #expect(try ImportReport.load(from: config) == report)
            for text in try Array(written.values) + Array(Self.files(in: config).values) {
                #expect(!text.contains(Self.password))
            }
        }

        let menu = try #require(ImportedMenu(channel: channel, entries: entries))
            // The template has a page of its own at the address of one that stays out.
            .resolved(for: ContentClassifier.classify(content, now: Self.now), routes: ["/board/"])
        #expect(menu.menu.items.map(\.path) == ["/blog/hello/", "/about/"])
        #expect(menu.leftOut == ["Party", "Board"])
    }

    @Test("a post whose text is lost stays out and is a problem, and an empty one only stays out")
    func lostText() async {
        struct Broken: ImportHTMLConverter {
            func convert(html: String) async -> (markdown: String, images: [String]) { ("", []) }
        }
        let entries = ["<p>Bring cake.</p>", ""].enumerated().map { index, text in
            WXREntry(
                title: "Party", link: "https://old.example/party-\(index)/", postType: "post", status: "publish",
                published: Self.now, contentEncoded: text, excerptEncoded: nil, hasPassword: true)
        }
        let (items, problems) = await WXRRung.items(from: entries, convert: Broken())
        #expect(problems.map(\.sourceURL) == ["https://old.example/party-0/"])
        let content = ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: problems)
        #expect(ContentClassifier.classify(content, now: Self.now).map(\.isLeftOut) == [true, true])
    }

    @Test("WordPress's web data: the form that asks for the password never becomes a page")
    func webData() throws {
        func entry(_ path: String, _ title: String, text: String = "", protected: Bool) -> String {
            """
            {"link":"https://old.example\(path)","date_gmt":"2024-05-01T10:00:00","title":{"rendered":"\(title)"},
             "content":{"rendered":"\(text)","protected":\(protected)},"excerpt":{"rendered":"","protected":\(protected)}}
            """
        }
        func form(_ path: String) -> CapturedPage {
            CapturedPage(
                url: "https://old.example\(path)",
                extraction: ExtractionRecord(markdown: "Enter your password", images: ["https://old.example/party.png"]))
        }
        let snapshot = ImportSnapshot(
            siteURL: "https://old.example",
            probes: SiteProbes(
                wpPostsJSON: "[\(entry("/party/", "Private party", protected: true)), \(entry("/plan/", "Plan", text: "Step one", protected: true))]",
                wpPagesJSON: "[\(entry("/board/", "Board papers", protected: true)), \(entry("/about/", "About", text: "About us", protected: false))]"),
            pages: [form("/party/"), form("/plan/"), form("/board/")], assets: [],
            conversions: [ImportSnapshot.htmlKey("Step one"): "Step one", ImportSnapshot.htmlKey("About us"): "About us"])

        try Self.withSite { source, config in
            let report = try ImportTransform.run(
                snapshot: snapshot, snapshotDirectory: source, sourceDirectory: source, configDirectory: config,
                now: Self.now, onStep: { _ in })
            #expect(Set(report.writtenPaths) == ["src/content/blog/plan.md", "src/pages/about.md"])
            #expect(try Self.files(in: source)["src/content/blog/plan.md"]?.contains("draft: true") == true)
            #expect(report.passwordDrafts == ["Plan"])
            #expect(Set(report.passwordItemsLeftOut ?? []) == ["Private party", "Board papers"])
            #expect(report.writeProblems.isEmpty)
        }
    }
}
