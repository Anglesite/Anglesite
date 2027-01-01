import Foundation
import Testing
@testable import AnglesiteCore

/// Old addresses that continue to work in the new site (#1615).
@Suite("Import of old links")
struct ImportOldLinksTests {
    private static func post(_ path: String, _ text: String = "Text", password: Bool = false) -> ImportItem {
        var item = ImportItem(sourceURL: "https://www.old.example" + path, title: "T", markdown: text, rung: .wxr, hint: .wpPost)
        item.hadPassword = password
        return item
    }

    private static func classify(_ items: [ImportItem]) -> [ClassifiedItem] {
        ContentClassifier.classify(ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: []), now: Date(timeIntervalSince1970: 0))
    }

    /// What Cloudflare does with an address, and the template's `redirects.ts` before it: a single redirect
    /// first, with both forms of the last slash only when a pattern fits it, then the first pattern that fits.
    private static func open(_ path: String, _ redirects: [RedirectEntry]) -> String {
        let patterns = redirects.filter { $0.source.contains(":") }
        let segments = path.split(separator: "/")
        let isInPattern = patterns.contains { pattern in
            let parts = pattern.source.split(separator: "/")
            return parts.count == segments.count && zip(parts, segments).allSatisfy { $0.hasPrefix(":") || $0 == $1 }
        }
        let form = isInPattern && !path.hasSuffix("/") ? path + "/" : path
        if let single = redirects.first(where: { $0.source == form }) { return single.destination }
        for redirect in patterns {
            let parts = redirect.source.split(separator: "/")
            guard parts.count == segments.count, zip(parts, segments).allSatisfy({ $0.hasPrefix(":") || $0 == $1 }) else { continue }
            return redirect.destination.replacingOccurrences(of: ":slug", with: segments.last!)
        }
        return path
    }

    @Test("A blog of 2,500 posts gets few redirects, and each old address opens its own post")
    func largeBlog() {
        var items = (0..<2_500).map { Self.post("/blog/\(2010 + $0 % 15)/\($0 % 12 + 1)/\($0 % 28 + 1)/post-\($0)") }
        // Two posts with the same last part, and one whose address the new site writes in another way.
        items += [Self.post("/blog/2012/1/1/post-7"), Self.post("/blog/2012/3/4/Glaze_Notes")]
        let classified = Self.classify(items)
        let redirects = RedirectsEmitter.entries(for: classified)
        #expect(redirects.count < 50)
        #expect(redirects.contains(RedirectEntry(source: "/blog/2012/:n2/:n3/:slug/", destination: "/blog/:slug/", code: 301)))
        for item in classified {
            let old = URLComponents(string: item.item.sourceURL)!.path
            #expect(Self.open(old + "/", redirects) == RedirectsEmitter.servedPath(for: item.destination))
            // Without the last slash, an address that no pattern fits has the page that Astro writes.
            #expect([old, RedirectsEmitter.servedPath(for: item.destination)].contains(Self.open(old, redirects)))
        }
        #expect(Self.open("/blog/2012/1/1/post-7", redirects) == "/blog/post-7-2/")
    }

    @Test("Two kinds of posts at addresses of the same form open their own page")
    func twoKinds() {
        let classified = (0..<2_500).map { number in
            ClassifiedItem(item: Self.post("/2012/5/post-\(number)"),
                           destination: .collection(name: number % 10 == 0 ? "notes" : "blog", slug: "post-\(number)"))
        }
        let redirects = RedirectsEmitter.entries(for: classified)
        #expect(redirects.count == 251)
        for item in classified {
            #expect(Self.open(URLComponents(string: item.item.sourceURL)!.path, redirects) == RedirectsEmitter.servedPath(for: item.destination))
        }
    }

    @Test("No pattern when too many posts need a redirect of their own")
    func tooManyExceptions() {
        let classified = (0..<2_500).map { number in
            ClassifiedItem(item: Self.post("/2012/5/post-\(number)"),
                           destination: .collection(name: number % 5 < 2 ? "notes" : "blog", slug: "post-\(number)"))
        }
        #expect(RedirectsEmitter.entries(for: classified).count == 2_500)
    }

    @Test("Posts without a year keep a redirect each, because a pattern would take all pages beside them", arguments: ["", "/news"])
    func noPatternWithoutAYear(folder: String) {
        let redirects = RedirectsEmitter.entries(for: Self.classify((0..<2_500).map { Self.post("\(folder)/post-\($0)/") }))
        #expect(redirects.count == 2_500)
        #expect(!redirects.contains { $0.source.contains(":") })
    }

    @Test("No pattern goes over a page or a file of the new site")
    func patternsKeepPages() {
        var items = (0..<2_000).map { Self.post("/2024/post-\($0)") }
        items.append(ImportItem(sourceURL: "https://www.old.example/2024/archive", title: "Archive", markdown: "x", rung: .wxr, hint: .wpPage))
        #expect(RedirectsEmitter.entries(for: Self.classify(items)).count == 2_000)
        let posts = Self.classify(Array(items.dropLast()))
        #expect(RedirectsEmitter.entries(for: posts) == [RedirectEntry(source: "/2024/:slug/", destination: "/blog/:slug/", code: 301)])
        #expect(RedirectsEmitter.entries(for: posts, keeping: ["/2024/prices.pdf"]).count == 2_000)
    }

    @Test("A post that is at its new address already stays there, and no redirect hides it")
    func samePathStays() {
        let classified = Self.classify([Self.post("/blog/2023/5/1/hello"), Self.post("/blog/hello")])
        #expect(classified.map(\.destination) == [.collection(name: "blog", slug: "hello-2"), .collection(name: "blog", slug: "hello")])
        #expect(RedirectsEmitter.entries(for: classified) == [
            RedirectEntry(source: "/blog/2023/5/1/hello/", destination: "/blog/hello-2/", code: 301),
        ])
    }

    @Test("An old address with a space or a sign of a pattern can be in a redirect")
    func signsInAddresses() throws {
        let redirects = RedirectsEmitter.entries(for: Self.classify([Self.post("/2024/my%20pot"), Self.post("/2024/caf%C3%A9:menu"), Self.post("/2024/at-12:30")]))
        #expect(redirects.map(\.source) == ["/2024/my%20pot/", "/2024/café%3Amenu/", "/2024/at-12:30/"])
        let json = try RedirectsEmitter.merge(existingJSON: "[]", adding: redirects)
        try RedirectsStore.validate(JSONDecoder().decode([RedirectsStore.RedirectEntry].self, from: Data(json.utf8)))
    }

    @Test("A link to another post opens it in the new site, and other links stay")
    func links() {
        let links = ImportedLinks(Self.classify([
            Self.post("/blog/2024/5/1/glaze"), Self.post("/?p=12"), Self.post("/blog/2024/6/1/secret", password: true),
        ]))
        let text = links.rewriting("""
        [Glaze](https://old.example/blog/2024/5/1/glaze/?utm_source=x#top "Read") [same](http://www.old.example/blog/2024/5/1/glaze)
        [Secret](https://old.example/blog/2024/6/1/secret) [Home](https://old.example/) [Other](https://else.example/blog/2024/5/1/glaze)
        """)
        #expect(text == """
        [Glaze](/blog/glaze/#top "Read") [same](/blog/glaze/)
        [Secret](https://old.example/blog/2024/6/1/secret) [Home](https://old.example/) [Other](https://else.example/blog/2024/5/1/glaze)
        """)
        #expect(links.rewriting("[a](https://old.example/?p=12)").hasPrefix("[a](/blog/"))
        #expect(ImportedLinks([], siteURL: "https://old.example").rewriting("[Home](https://www.old.example/)") == "[Home](/)")
    }

    @Test("The list of redirects from Squarespace")
    func list() {
        let list = RedirectList("""
        /old-menu -> /menu 301
        /shop->https://shop.example/pots 302

        # A note
        /news/[name] -> /blog/[name] 301
        /café -> / 
        menu -> /menu 301
        /a -> /b 200
        /a b -> /c
        """)
        #expect(list.entries == [
            .init(source: "/old-menu", destination: "/menu"),
            .init(source: "/shop", destination: "https://shop.example/pots", code: .temporary),
            .init(source: "/news/:name", destination: "/blog/:name"),
            .init(source: "/café", destination: "/"),
        ])
        #expect(list.unreadLines == ["menu -> /menu 301", "/a -> /b 200", "/a b -> /c"])
    }

    @Test("The list goes after the site's own redirects, and hides no page")
    func adding() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for path in [
            "src/pages/about.astro", "src/pages/index.astro", "src/pages/rss.xml.ts", "src/pages/old/index.html", "src/pages/blog/[...slug].astro",
            "src/pages/[collection]/[...slug].astro", "src/content/blog/glaze.md", "src/content/news/2023/kiln.mdx", "public/s/menu.pdf",
        ] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let existing = [RedirectsStore.RedirectEntry(source: "/blog/2024/5/1/glaze/", destination: "/blog/glaze/")]
        let good = """
        /tips -> /blog/2024/5/1/glaze 301
        /blog/[year]/[month]/[slug] -> /blog/[slug] 301
        /journal/[slug] -> /blog/[slug] 301
        /shop/* -> https://shop.example/:splat 301
        """
        let bad = """
        /blog/2024/5/1/glaze -> /elsewhere 301
        /blog/glaze -> /tips 301
        /about -> /team 301
        /blog/[name] -> /news/[name] 301
        /same -> /same/ 301
        /tips/ -> /other 301
        /s/menu.pdf -> /menu 301
        /s/[file] -> /files/[file] 301
        /rss.xml -> /feed 301
        /old -> /new 301
        /news/2023/kiln -> /kiln 301
        /news/[year]/[slug] -> /blog/[slug] 301
        /[page] -> /pages/[page] 301
        /blog* -> /journal 301
        / -> /home 301
        """
        let result = RedirectList(good + "\n" + bad).adding(to: existing, sourceDirectory: folder)
        #expect(result.entries == existing + [
            .init(source: "/tips", destination: "/blog/glaze/"), .init(source: "/blog/:year/:month/:slug", destination: "/blog/:slug"),
            .init(source: "/journal/:slug", destination: "/blog/:slug"), .init(source: "/shop/*", destination: "https://shop.example/:splat"),
        ])
        #expect(result.leftOut == bad.split(separator: "\n").map(String.init))
        try RedirectsStore.validate(result.entries)
    }
}
