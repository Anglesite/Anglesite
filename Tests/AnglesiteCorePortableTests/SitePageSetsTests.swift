// In the portable target on purpose: pure Foundation, and the only AnglesiteCore test target that
// the Linux CI leg runs.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("Pages that a site gets when it needs them")
struct SitePageSetsTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    /// What `scaffold.sh` makes, as far as these pages go: the template's components, layouts and
    /// library, its first pages, and the list of the page sets.
    private func makeSite(ledger: String? = "blog") throws -> URL {
        let site = FileManager.default.temporaryDirectory
            .appendingPathComponent("SitePageSetsTests-\(UUID().uuidString)", isDirectory: true)
        for folder in ["src/components", "src/layouts", "src/lib", "scripts", "src/pages/blog"] {
            let destination = site.appendingPathComponent(folder)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.template.appendingPathComponent(folder), to: destination)
        }
        let lines = ["SITE_NAME=Test"] + (ledger.map { ["PAGE_SETS=\($0)"] } ?? [])
        try (lines.joined(separator: "\n") + "\n")
            .write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return site
    }

    private func write(_ text: String, to path: String, in site: URL) throws {
        let url = site.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func addNeeded(_ site: URL, template: URL = template, requested: Set<String> = []) throws -> [String] {
        try SitePageSets.addNeeded(sourceDirectory: site, templateDirectory: template, requested: requested)
    }

    private func ledger(_ site: URL) throws -> String? {
        SiteConfigFile.value(
            forKey: "PAGE_SETS", in: try String(contentsOf: site.appendingPathComponent(".site-config"), encoding: .utf8))
    }

    private func exists(_ path: String, in site: URL) -> Bool {
        FileManager.default.fileExists(atPath: site.appendingPathComponent(path).path)
    }

    private static let note = "---\npublishDate: 2026-12-27\n---\nHello\n"

    @Test("scaffold.sh leaves out exactly the pages that the app can add")
    func scaffoldLeavesOutTheSameList() throws {
        let script = try String(
            contentsOf: Self.template.appendingPathComponent("scripts/scaffold.sh"), encoding: .utf8)
        let excluded = script.split(separator: "\n").compactMap { line -> String? in
            guard let start = line.range(of: "--exclude='/src/pages/")?.upperBound,
                  let end = line[start...].firstIndex(of: "'") else { return nil }
            return "src/pages/" + line[start..<end].split(separator: "/").joined(separator: "/")
        }
        #expect(Set(excluded) == Set(SitePageSets.all.flatMap(\.paths)))
        #expect(excluded.count == Set(excluded).count)
        for path in excluded {
            #expect(exists(path, in: Self.template), "\(path)")
        }
        #expect(script.contains("PAGE_SETS=blog"))
    }

    @Test("each page of the template is a first page or in a set, so a new one can't come to new sites by accident")
    func templatePagesAreKnown() throws {
        let kept: Set<String> = [
            "404", "[collection]", "about", "atom.xml", "blog", "feed.json", "index",
            // `items` has the page of one item. Its list is in a set.
            "indiemark", "[index].json", "items", "rss.xml", "sitemap.xml",
        ]
        func name(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
        let sets = Set(SitePageSets.all.flatMap(\.paths).map(name))
        let pages = try FileManager.default
            .contentsOfDirectory(atPath: Self.template.appendingPathComponent("src/pages").path)
            .filter { !$0.hasPrefix("_") && !$0.hasPrefix(".") }
        #expect(Set(pages.map(name)) == kept.union(sets))
    }

    @Test("a site with no content of another type gets nothing")
    func nothingNeeded() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write("---\ntitle: Hi\npubDate: 2026-12-27\n---\n", to: "src/content/blog/hi.md", in: site)
        try write("", to: "src/content/notes/.gitkeep", in: site)
        #expect(try addNeeded(site).isEmpty)
        #expect(try ledger(site) == "blog")
    }

    @Test("the first note brings the list and the feeds of notes, and the timeline that the home page links to")
    func firstNote() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        #expect(try addNeeded(site) == [
            "src/pages/notes/atom.xml.ts", "src/pages/notes/feed.json.ts", "src/pages/notes/rss.xml.ts",
            "src/pages/notes/index.astro", "src/pages/timeline/index.astro", ".site-config",
        ], "the page itself is written after its feeds")
        #expect(try ledger(site) == "blog,notes,timeline")
        #expect(try addNeeded(site).isEmpty, "a second look adds nothing")
    }

    @Test("a second type brings its list, and a tag brings the tag pages")
    func secondTypeAndTags() throws {
        let site = try makeSite(ledger: "blog,notes,timeline")
        defer { try? FileManager.default.removeItem(at: site) }
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        try write("---\ntags: [garden]\nimage: /a.jpg\npublishDate: 2026-12-27\n---\n", to: "src/content/photos/a.md", in: site)
        let added = try addNeeded(site)
        #expect(added.contains("src/pages/photos/index.astro"))
        #expect(added.contains("src/pages/tags/index.astro"))
        #expect(added.contains("src/pages/tags/[tag]/index.astro"))
        #expect(try ledger(site) == "blog,notes,timeline,photos,tags")
    }

    @Test("a draft brings no page, and the same entry does when it is published")
    func drafts() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        func note(_ number: Int, draft: Bool) throws {
            try write("---\ntags: [garden]\npublishDate: 2026-12-27\ndraft: \(draft)\n---\nHello\n",
                      to: "src/content/notes/\(number).md", in: site)
        }
        for number in 0..<SitePageSets.entriesForSearch { try note(number, draft: true) }
        #expect(try addNeeded(site).isEmpty)

        try note(0, draft: false)
        _ = try addNeeded(site)
        #expect(try ledger(site) == "blog,notes,tags,timeline")
    }

    @Test("pages that can't be saved in the site's history are taken out again, and the next pass adds them")
    func failedCommit() async throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        let config = try String(contentsOf: site.appendingPathComponent(".site-config"), encoding: .utf8)

        await SitePageSets.addNeededAndCommit(
            sourceDirectory: site, templateDirectory: Self.template, gitCommitBatch: { _, _, _ in nil })
        #expect(!exists("src/pages/notes", in: site))
        #expect(!exists("src/pages/timeline", in: site))
        #expect(try String(contentsOf: site.appendingPathComponent(".site-config"), encoding: .utf8) == config)

        await SitePageSets.addNeededAndCommit(
            sourceDirectory: site, templateDirectory: Self.template, gitCommitBatch: { _, _, _ in "abc" })
        #expect(exists("src/pages/notes/index.astro", in: site))
        #expect(try ledger(site) == "blog,notes,timeline")
    }

    @Test("pages that the app added and didn't commit before it quit are committed by the next pass")
    func quitBeforeTheCommit() async throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        func git(_ arguments: String...) async throws -> String {
            let result = try await ProcessSupervisor.shared.run(
                source: "test", executable: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["git", "-c", "user.name=T", "-c", "user.email=t@example.com"] + arguments, currentDirectoryURL: site)
            #expect(result.exitCode == 0, "\(arguments): \(result.stderr)")
            return result.stdout
        }
        _ = try await git("init", "-q")
        _ = try await git("add", "-A")
        _ = try await git("commit", "-q", "-m", "first")
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        #expect(try !addNeeded(site).isEmpty, "the app quits after this")
        try write("My own work\n", to: "src/pages/timeline/index.astro", in: site)
        try write("My own work\n", to: "src/pages/notes/mine.md", in: site)

        let commits = Commits()
        func pass() async {
            await SitePageSets.addNeededAndCommit(
                sourceDirectory: site, templateDirectory: Self.template,
                gitCommitBatch: { _, paths, _ in await commits.add(paths) })
        }
        await pass()
        #expect(await commits.all == [[
            ".site-config", "src/pages/notes/atom.xml.ts", "src/pages/notes/feed.json.ts",
            "src/pages/notes/index.astro", "src/pages/notes/rss.xml.ts",
        ]], "only the app's own files")

        _ = try await git("add", "-A")
        _ = try await git("commit", "-q", "-m", "second")
        await pass()
        #expect(await commits.all.count == 1, "nothing is left to commit")
    }

    /// The paths of each commit that a pass asked for.
    private actor Commits {
        private(set) var all: [[String]] = []
        func add(_ paths: [String]) -> String? {
            all.append(paths)
            return "abc"
        }
    }

    @Test("two passes at once don't leave a set without its files")
    func passesTakeTurns() async throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        await withTaskGroup(of: Void.self) { group in
            for pass in 0..<6 {
                group.addTask {
                    await SitePageSets.addNeededAndCommit(
                        sourceDirectory: site, templateDirectory: Self.template,
                        gitCommitBatch: { _, _, _ in
                            await Task.yield()
                            return pass.isMultiple(of: 2) ? nil : "abc"
                        })
                }
            }
        }
        #expect(try ledger(site) == "blog,notes,timeline")
        #expect(exists("src/pages/notes/index.astro", in: site))
        #expect(exists("src/pages/timeline/index.astro", in: site))
    }

    @Test("search comes with the tenth entry")
    func search() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        for number in 1..<SitePageSets.entriesForSearch {
            try write("---\ntitle: Hi\npubDate: 2026-12-27\n---\n", to: "src/content/blog/\(number).md", in: site)
        }
        try write("---\nname: A\n---\n", to: "src/content/blogroll/a.md", in: site)
        #expect(try addNeeded(site).filter { $0.contains("search") }.isEmpty)
        try write("---\ntitle: Hi\npubDate: 2026-12-27\n---\n", to: "src/content/blog/last.md", in: site)
        #expect(try addNeeded(site) == ["src/pages/search.astro", ".site-config"])
    }

    @Test("the resume, the blogroll and the community pages come with their data, or on request")
    func otherSets() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write("{}", to: "src/data/resume.json", in: site)
        try write("---\nname: A\n---\n", to: "src/content/blogroll/a.md", in: site)
        let added = try addNeeded(site)
        #expect(added.contains("src/pages/resume.astro"))
        #expect(added.contains("src/pages/blogroll/index.astro"))
        #expect(added.contains("src/pages/blogroll.opml.ts"))
        #expect(!added.contains { $0.contains("community") })
        #expect(try addNeeded(site, requested: ["community"]).contains("src/pages/community/members.astro"))
    }

    @Test("the first event brings the list of events, and the time zone where the site has none")
    func firstEvent() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let event = "---\nname: Market\nstart: 2027-01-10T02:00:00.000Z\n---\n"
        try write(event.replacingOccurrences(of: "\n---\n", with: "\ndraft: true\n---\n"),
                  to: "src/content/events/market.md", in: site)
        #expect(try addNeeded(site) == [])
        try write(event, to: "src/content/events/market.md", in: site)
        #expect(try addNeeded(site) == ["src/pages/events/index.astro", ".site-config"])
        #expect(try ledger(site) == "blog,events")
        #expect(try timeZone(site) == TimeZone.current.identifier)

        let own = try makeSite()
        defer { try? FileManager.default.removeItem(at: own) }
        try SiteConfigFile.update(in: own) { $0 += "TIME_ZONE=Pacific/Honolulu\n" }
        try write(event, to: "src/content/events/market.md", in: own)
        #expect(try addNeeded(own).contains("src/pages/events/index.astro"))
        #expect(try timeZone(own) == "Pacific/Honolulu")
    }

    private func timeZone(_ site: URL) throws -> String? {
        SiteConfigFile.value(
            forKey: "TIME_ZONE", in: try String(contentsOf: site.appendingPathComponent(".site-config"), encoding: .utf8))
    }

    @Test("the first item that visitors can see brings the list of items, and no timeline or tags")
    func firstItem() throws {
        let site = try makeSite(ledger: "blog,notes,timeline")
        defer { try? FileManager.default.removeItem(at: site) }
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        try write("---\nname: Soup\nprice: \"$6\"\ndraft: true\n---\n", to: "src/content/items/soup.md", in: site)
        #expect(try addNeeded(site).isEmpty)
        try write("---\nname: Soup\nprice: \"$6\"\n---\n", to: "src/content/items/soup.md", in: site)
        #expect(try addNeeded(site) == ["src/pages/items/index.astro", ".site-config"])
        #expect(try ledger(site) == "blog,notes,timeline,items")
    }

    @Test("a site's own collection with the name items gets no list of Anglesite's items")
    func ownItems() throws {
        let site = try makeSite(ledger: "blog,notes,timeline")
        defer { try? FileManager.default.removeItem(at: site) }
        try write("---\ntitle: Vase\nyear: 1962\n---\n", to: "src/content/items/vase.md", in: site)
        func config(_ fields: String) -> String {
            """
            import { defineCollection, z } from "astro:content";
            import { glob } from "astro/loaders";

            const items = defineCollection({
              loader: glob({ pattern: "**/*.md", base: "./src/content/items" }),
              schema: z.object({
                \(fields)
              }),
            });

            export const collections = { items };

            """
        }
        try write(config("title: z.string(), year: z.number(),"), to: "src/content.config.ts", in: site)
        #expect(try addNeeded(site).isEmpty)
        #expect(!exists("src/pages/items/index.astro", in: site))
        // Anglesite's own collection is still one after its owner added a field.
        try write(
            config("name: z.string(), price: z.string().optional(), section: z.string().optional(), year: z.number(),"),
            to: "src/content.config.ts", in: site)
        #expect(try addNeeded(site).contains("src/pages/items/index.astro"))
    }

    @Test("events with no start get no list, because it puts them in order by their start")
    func ownEvents() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write("---\ntitle: Market\n---\n", to: "src/content/events/market.md", in: site)
        try write("""
            import { defineCollection, z } from "astro:content";
            import { glob } from "astro/loaders";

            const events = defineCollection({
              loader: glob({ pattern: "**/*.md", base: "./src/content/events" }),
              schema: z.object({
                title: z.string(),
              }),
            });

            export const collections = { events };

            """, to: "src/content.config.ts", in: site)
        #expect(try addNeeded(site).isEmpty)
    }

    @Test("a page that the owner deleted stays deleted")
    func deletedPageStaysDeleted() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        _ = try addNeeded(site)
        try FileManager.default.removeItem(at: site.appendingPathComponent("src/pages/notes"))
        try write(Self.note, to: "src/content/notes/again.md", in: site)
        #expect(try addNeeded(site).isEmpty)
        #expect(!exists("src/pages/notes/index.astro", in: site))
    }

    @Test("a page that the site already has at the address is kept, and nothing is copied over it")
    func ownPageIsKept() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        try write("My notes\n", to: "src/pages/notes.md", in: site)
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        #expect(try addNeeded(site) == ["src/pages/timeline/index.astro", ".site-config"])
        #expect(try ledger(site) == "blog,notes,timeline")
        #expect(!exists("src/pages/notes/index.astro", in: site))
        #expect(try String(contentsOf: site.appendingPathComponent("src/pages/notes.md"), encoding: .utf8) == "My notes\n")
    }

    @Test("a site from before page sets is never touched")
    func olderSite() throws {
        let site = try makeSite(ledger: nil)
        defer { try? FileManager.default.removeItem(at: site) }
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        #expect(try addNeeded(site, requested: ["community"]).isEmpty)
        #expect(try ledger(site) == nil)
    }

    @Test("a component that a later template's page imports comes too, and a page that can't build doesn't")
    func newComponents() throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let template = site.appendingPathComponent("later-template", isDirectory: true)
        try write("---\nimport List from \"../../components/NewList.astro\";\n---\n", to: "src/pages/notes/index.astro", in: template)
        try write("---\nimport { hasPage } from \"../lib/site-pages.ts\";\n---\n", to: "src/components/NewList.astro", in: template)
        try write(Self.note, to: "src/content/notes/hi.md", in: site)
        #expect(try addNeeded(site, template: template) == [
            "src/components/NewList.astro", "src/pages/notes/index.astro", ".site-config",
        ], "this template has no timeline")

        try write("---\nimport Gone from \"../../components/Gone.astro\";\n---\n", to: "src/pages/likes/index.astro", in: template)
        try write(Self.note, to: "src/content/likes/hi.md", in: site)
        #expect(try addNeeded(site, template: template).isEmpty)
        #expect(try ledger(site) == "blog,notes", "a set that couldn't be added is tried again later")
    }

    @Test("a new note through the app brings the list of notes when it is published, before the Navigator is told")
    func workflowAddsPages() async throws {
        let site = try makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let graph = SiteContentGraph()
        let native = NativeContentOperations(siteDirectory: { _ in site }, gitCommit: { _, _, _ in "abc" })
        let workflow = ContentCreationWorkflow(
            operations: native, contentGraph: graph, siteDirectory: { _ in site },
            postPublisher: { siteID, relativePath, collection in
                await native.publish(siteID: siteID, relativePath: relativePath, collection: collection)
            },
            pageSetAdder: { root in
                await SitePageSets.addNeededAndCommit(
                    sourceDirectory: root, templateDirectory: Self.template, gitCommitBatch: { _, _, _ in "abc" })
            })
        let result = await workflow.createTyped(siteID: "s", typeID: "note", title: "Hello")
        guard case .created(let path, _) = result else {
            Issue.record("expected a note, got \(result)")
            return
        }
        #expect(await !graph.pages(for: "s").contains { $0.route == "/notes" }, "a new note is a draft")

        let published = await workflow.publish(siteID: "s", relativePath: path, collection: "notes")
        guard case .created = published else {
            Issue.record("expected the note to be published, got \(published)")
            return
        }
        #expect(await graph.pages(for: "s").contains { $0.route == "/notes" })
    }
}
