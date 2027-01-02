import Testing
import Foundation
import AnglesiteSiteModel
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("SiteActions importWXR")
@MainActor
struct SiteActionsImportWXRTests {
    private final class StubConverter: ImportHTMLConverter, @unchecked Sendable {
        var responses: [String: (markdown: String, images: [String])] = [:]
        func convert(html: String) async -> (markdown: String, images: [String]) {
            responses[html] ?? ("", [])
        }
    }

    private static let sampleWXR = """
    <?xml version="1.0" encoding="UTF-8" ?>
    <rss version="2.0"
      xmlns:content="http://purl.org/rss/1.0/modules/content/"
      xmlns:excerpt="http://wordpress.org/export/1.1/excerpt/"
      xmlns:wp="http://wordpress.org/export/1.2/">
    <channel>
      <title>My Old Blog</title>
      <link>https://old-blog.example</link>
      <item>
        <title>Hello</title>
        <link>https://old-blog.example/hello/</link>
        <content:encoded><![CDATA[<p>Hi there.</p>]]></content:encoded>
        <excerpt:encoded><![CDATA[]]></excerpt:encoded>
        <wp:post_date_gmt>2024-05-01 10:00:00</wp:post_date_gmt>
        <pubDate>Wed, 01 May 2024 10:00:00 +0000</pubDate>
        <wp:status>publish</wp:status>
        <wp:post_type>post</wp:post_type>
      </item>
      <item>
        <title><![CDATA[First post]]></title>
        <link>https://old-blog.example/12/</link>
        <wp:post_id>12</wp:post_id>
        <wp:status>publish</wp:status>
        <wp:menu_order>1</wp:menu_order>
        <wp:post_type>nav_menu_item</wp:post_type>
        <category domain="nav_menu" nicename="main"><![CDATA[Main]]></category>
        <wp:postmeta>
          <wp:meta_key><![CDATA[_menu_item_type]]></wp:meta_key>
          <wp:meta_value><![CDATA[custom]]></wp:meta_value>
        </wp:postmeta>
        <wp:postmeta>
          <wp:meta_key><![CDATA[_menu_item_url]]></wp:meta_key>
          <wp:meta_value><![CDATA[https://old-blog.example/hello/]]></wp:meta_value>
        </wp:postmeta>
      </item>
    </channel>
    </rss>
    """

    private func tempSitesRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxr-import-sites-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The real in-repo template (`Resources/Template/`), resolved repo-root-relative from this
    /// file's own path — mirrors `SiteScaffolderTests.realScaffoldScriptURL()`.
    ///
    /// Deviates from the brief's literal `TemplateRuntime.resolve().url`: that call defaults to
    /// `AppSettings.shared`/`Bundle.main`, and under `swift test` `Bundle.main` is the SwiftPM
    /// test host, not the app bundle — it always resolves to `.missing` here (confirmed live: the
    /// brief's test as written failed with `TemplateRuntime.resolve() → Resolution(source: .missing)`
    /// even after `importWXR` was implemented). Every other test in this suite that needs a real
    /// resolvable template (`SiteActionsScaffoldingContextTests`, `SiteWindowModelTests`,
    /// `TemplateRuntimeTests`) already avoids this by injecting an isolated `AppSettings` with
    /// `templatePathOverride` set — but this test's `SiteScaffolder` uses the real
    /// `ProcessSupervisor`-backed `CommandRunner` (per the brief) to run the actual
    /// `scripts/scaffold.sh`, so it needs a real, complete template directory rather than a
    /// minimal themes-only fixture. `SiteScaffolderTests.realScaffoldScriptURL()` resolves the
    /// same real template the same way for the same reason.
    private static func realTemplateURL() -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return repoRoot.appendingPathComponent("Resources/Template", isDirectory: true)
    }

    /// A minimal, real `SiteScaffolder` against a temp sites root — exercises the actual
    /// scaffolding pipeline (this repo has no lighter test double for it; every other
    /// `SiteActions`/`NewSiteWizardModel` test does the same).
    ///
    /// `register` records into `store` — an isolated `SiteStore`, not `SiteStore.shared` — via the
    /// same `record(_:)` production uses (``SiteActions/resolveScaffoldingContext(settings:bundle:onFailure:)``
    /// registers through `SiteStore.shared` the identical way). `importWXR`'s post-scaffold
    /// look-up needs a real, queryable store to find the newly scaffolded site by ID; routing that
    /// through `SiteStore.shared` here would write a real (if temporary) entry into this machine's
    /// actual `~/Library/Application Support/Anglesite/recents.json` — no test in this repo does
    /// that (see `SiteStoreTests`/`SiteActionsRegisterHealTests`/etc., which all construct their
    /// own `SiteStore(persistenceURL:)` instead) — so this does the same, and `importWXR`'s
    /// `siteStore:` injection seam (mirroring `registerPackage(_:siteStore:)`'s existing one) lets
    /// the test point at it instead of the default `.shared`.
    private func makeScaffolder(sitesRoot: URL, store: SiteStore, registered: @escaping @Sendable (AnglesitePackage) -> Void)
        throws -> SiteScaffolder {
        let templateURL = Self.realTemplateURL()
        try #require(FileManager.default.fileExists(atPath: templateURL.appendingPathComponent("scripts/scaffold.sh").path),
                    "Real template not found at \(templateURL.path) — expected Resources/Template/ in this checkout")
        let catalog = try ThemeCatalog.load(templateURL: templateURL)
        return SiteScaffolder(
            sitesRoot: sitesRoot, templateURL: templateURL, catalog: catalog,
            run: { exe, args, cwd in try await ProcessSupervisor.shared.run(source: "test", executable: exe, arguments: args, currentDirectoryURL: cwd) },
            gitInit: { sourceDir in try GitInitRunner.run(in: sourceDir) },
            gitCommit: { _ in },
            register: { package in
                registered(package)
                return try await store.record(package)
            })
    }

    @Test func importsAWXRFileIntoAFreshlyScaffoldedSite() async throws {
        let root = try tempSitesRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteStore(persistenceURL: root.appendingPathComponent("recents.json"))
        let registeredPackage = LockedValue<AnglesitePackage?>(nil)
        let scaffolder = try makeScaffolder(sitesRoot: root, store: store) { registeredPackage.value = $0 }
        let catalog = try ThemeCatalog.load(templateURL: Self.realTemplateURL())
        let context = SiteActions.ScaffoldingContext(
            catalog: catalog, scaffolder: scaffolder, templateURL: Self.realTemplateURL(),
            isNameTaken: { _ in false }, sitesRootAccess: nil)

        let converter = StubConverter()
        converter.responses["<p>Hi there.</p>"] = ("Hi there.", [])

        let committed = LockedValue<URL?>(nil)
        let (site, report) = try await SiteActions.importWXR(
            files: [.init(name: "export.xml", data: Data(Self.sampleWXR.utf8))], context: context, converter: converter,
            commitGit: { sourceDirectory in committed.value = sourceDirectory },
            now: Date(timeIntervalSince1970: 1_700_000_000), siteStore: store)

        #expect(site.name == "My Old Blog")
        #expect(registeredPackage.value != nil)
        #expect(committed.value == site.sourceDirectory)
        let written = try String(
            contentsOf: site.sourceDirectory.appendingPathComponent("src/content/blog/hello.md"), encoding: .utf8)
        #expect(written.contains("Hi there."))
        let menu = try SiteMenuStore(sourceDirectory: site.sourceDirectory, templateDirectory: nil).load()
        #expect(menu.items.map(\.label) == ["First post"])
        #expect(menu.items.map(\.path) == ["/blog/hello/"])

        // The returned ImportReport is what a caller (the panel-driving importWXR() wrapper)
        // builds the owner-facing import summary from — assert it's actually populated rather
        // than a discarded/empty value, so that summary path can't silently regress (#1636 final
        // review, Important #2).
        #expect(report.plan.counts["blog"] == 1)
        let summary = ImportSummaryModel(plan: report.plan)
        #expect(summary.countLines == ["1 blog post"])
    }

    @Test func numbersTheChannelTitleWhenAlreadyTaken() async throws {
        let root = try tempSitesRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteStore(persistenceURL: root.appendingPathComponent("recents.json"))
        let scaffolder = try makeScaffolder(sitesRoot: root, store: store) { _ in }
        let catalog = try ThemeCatalog.load(templateURL: Self.realTemplateURL())
        let context = SiteActions.ScaffoldingContext(
            catalog: catalog, scaffolder: scaffolder, templateURL: Self.realTemplateURL(),
            isNameTaken: { $0 == "My Old Blog" }, sitesRootAccess: nil)

        let converter = StubConverter()
        converter.responses["<p>Hi there.</p>"] = ("Hi there.", [])

        let (site, _) = try await SiteActions.importWXR(
            files: [.init(name: "old-blog-export.xml", data: Data(Self.sampleWXR.utf8))], context: context, converter: converter,
            commitGit: { _ in }, now: Date(timeIntervalSince1970: 1_700_000_000), siteStore: store)
        #expect(site.name == "My Old Blog 2")
    }

    @Test("The owner sees what comes before the site is made, chooses its theme, or stops")
    func asksBeforeItMakesTheSite() async throws {
        let root = try tempSitesRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteStore(persistenceURL: root.appendingPathComponent("recents.json"))
        let catalog = try ThemeCatalog.load(templateURL: Self.realTemplateURL())
        let context = SiteActions.ScaffoldingContext(
            catalog: catalog, scaffolder: try makeScaffolder(sitesRoot: root, store: store) { _ in }, templateURL: Self.realTemplateURL(),
            isNameTaken: { _ in false }, sitesRootAccess: nil)
        let converter = StubConverter()
        converter.responses["<p>Hi there.</p>"] = ("Hi there.", [])
        let files = [SiteActions.WXRFile(name: "export.xml", data: Data(Self.sampleWXR.utf8))]

        await #expect(throws: CancellationError.self) {
            _ = try await SiteActions.importWXR(
                files: files, context: context, review: { _ in throw CancellationError() }, converter: converter, commitGit: { _ in },
                siteStore: store)
        }
        #expect(await store.sites.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasSuffix(".anglesite") })

        let (site, _) = try await SiteActions.importWXR(
            files: files, context: context,
            review: { review in
                #expect(review.siteName == "My Old Blog" && review.outline.plan.counts["blog"] == 1)
                #expect(review.themeID == catalog.defaultThemeID(for: .blog) && review.themes.contains { $0.id == review.themeID })
                // Another ready-made design would bring its own pages.
                #expect(review.themes.filter { $0.category != nil }.count == 1)
                return ThemeChoice(id: "neon")
            }, converter: converter, commitGit: { _ in }, siteStore: store)
        let config = try String(contentsOf: site.sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("THEME=neon"))
        // The template's own home page would tell visitors that the site is brand new.
        let home = try String(contentsOf: site.sourceDirectory.appendingPathComponent("src/pages/index.astro"), encoding: .utf8)
        #expect(home.contains("<h1>My Old Blog</h1>") && home.contains("Latest posts") && !home.contains("Hello, internet"))
    }

    /// A website that exists only in memory.
    private struct OldSite: PageReading {
        static let home = URL(string: "https://old-blog.example/")!

        func read(_ page: URL) async throws -> PageCapture {
            let isPost = page.path == "/2024/05/hello"
            return PageCapture(
                extraction: ExtractionRecord(
                    title: isPost ? "Hello" : "Home", publishedISO: isPost ? "2024-05-01" : nil, markdown: isPost ? "Hi there." : "Welcome to the shop.",
                    excerpt: isPost ? nil : "Cups from Reno"),
                address: page.absoluteString, documentTitle: isPost ? "Hello | My Old Blog" : "Home | My Old Blog",
                links: ["/2024/05/hello"], kind: isPost ? .post : .page)
        }
    }

    @Test("A website that is copied from its address becomes a site that can't be published before the proof")
    func importsACopy() async throws {
        let root = try tempSitesRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteStore(persistenceURL: root.appendingPathComponent("recents.json"))
        let context = SiteActions.ScaffoldingContext(
            catalog: try ThemeCatalog.load(templateURL: Self.realTemplateURL()),
            scaffolder: try makeScaffolder(sitesRoot: root, store: store) { _ in }, templateURL: Self.realTemplateURL(),
            isNameTaken: { _ in false }, sitesRootAccess: nil)
        let copier = try PageCopier(
            website: OldWebsite(url: OldSite.home, host: .other), directory: root.appendingPathComponent("copy"),
            transport: { request, _ in (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) },
            sleep: { _ in })
        #expect(try await copier.run(reader: OldSite()) == .finished)

        let (site, report) = try await SiteActions.importCopy(
            await copier.copiedSite(), list: await copier.list, context: context, commitGit: { _ in },
            now: Date(timeIntervalSince1970: 1_800_000_000), siteStore: store)
        #expect(site.name == "My Old Blog" && report.plan.counts["blog"] == 1)
        let post = try String(contentsOf: site.sourceDirectory.appendingPathComponent("src/content/blog/hello.md"), encoding: .utf8)
        #expect(post.contains("Hi there."))
        let config = try String(contentsOf: site.sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("Cups from Reno") && config.contains("COPIED_FROM=https://old-blog.example/"))
        #expect(WebsiteProof.missing(configDirectory: site.configDirectory)?.address == OldSite.home)
    }

    @Test("Two files of one website go into one site, and files of two websites into none")
    func importsMoreThanOneFile() async throws {
        let root = try tempSitesRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteStore(persistenceURL: root.appendingPathComponent("recents.json"))
        let context = SiteActions.ScaffoldingContext(
            catalog: try ThemeCatalog.load(templateURL: Self.realTemplateURL()),
            scaffolder: try makeScaffolder(sitesRoot: root, store: store) { _ in }, templateURL: Self.realTemplateURL(),
            isNameTaken: { _ in false }, sitesRootAccess: nil)
        let converter = StubConverter()
        converter.responses["<p>Hi there.</p>"] = ("Hi there.", [])
        func file(_ name: String, _ changes: [(String, String)]) -> SiteActions.WXRFile {
            let text = changes.reduce(Self.sampleWXR) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
            return .init(name: name, data: Data(text.utf8))
        }
        let first = file("blog.xml", [])
        let second = file("news.xml", [("https://old-blog.example</link>", "https://www.old-blog.example</link>"), ("/hello/", "/news/")])

        let (site, report) = try await SiteActions.importWXR(
            files: [first, second], context: context, converter: converter, commitGit: { _ in },
            now: Date(timeIntervalSince1970: 1_700_000_000), siteStore: store)
        #expect(report.writtenPaths.sorted() == ["src/content/blog/hello.md", "src/content/blog/news.md"])
        #expect(site.name == "My Old Blog")

        let other = file("other.xml", [("old-blog.example", "other.example")])
        let error = await #expect(throws: SiteActions.WXRImportError.self) {
            _ = try await SiteActions.importWXR(
                files: [first, other], context: context, converter: converter, commitGit: { _ in }, siteStore: store)
        }
        #expect(error?.failure.summary.contains("different websites") == true)
        #expect(await store.sites.count == 1)
    }

    /// Captures the package URL `commitGit` observed before throwing — a small actor, mirroring
    /// `SiteActionsImportTests.ImportRecorder`, so the `@Sendable` `commitGit` closure below can
    /// record it without a mutable-var-capture warning.
    private actor PackageURLRecorder {
        private(set) var packageURL: URL?
        func record(_ url: URL) { packageURL = url }
    }

    @Test func cleansUpTheScaffoldedPackageWhenCommitGitFails() async throws {
        struct Boom: Error {}

        let root = try tempSitesRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteStore(persistenceURL: root.appendingPathComponent("recents.json"))
        let scaffolder = try makeScaffolder(sitesRoot: root, store: store) { _ in }
        let catalog = try ThemeCatalog.load(templateURL: Self.realTemplateURL())
        let context = SiteActions.ScaffoldingContext(
            catalog: catalog, scaffolder: scaffolder, templateURL: Self.realTemplateURL(),
            isNameTaken: { _ in false }, sitesRootAccess: nil)

        let converter = StubConverter()
        converter.responses["<p>Hi there.</p>"] = ("Hi there.", [])

        let recorder = PackageURLRecorder()
        await #expect(throws: SiteActions.WXRImportError.self) {
            _ = try await SiteActions.importWXR(
                files: [.init(name: "export.xml", data: Data(Self.sampleWXR.utf8))], context: context, converter: converter,
                commitGit: { sourceDirectory in
                    // The package directory is two levels up from Source/ — record it before
                    // throwing, so the assertion below can confirm cleanup actually removed it.
                    await recorder.record(sourceDirectory.deletingLastPathComponent())
                    throw Boom()
                },
                now: Date(timeIntervalSince1970: 1_700_000_000), siteStore: store)
        }

        let cleanedUp = try #require(await recorder.packageURL)
        #expect(!FileManager.default.fileExists(atPath: cleanedUp.path))
        #expect(await store.sites.isEmpty)
    }
}
