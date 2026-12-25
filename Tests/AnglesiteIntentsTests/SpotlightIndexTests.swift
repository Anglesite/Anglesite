import Foundation
import Testing
@testable import AnglesiteCore
@testable import AnglesiteIntents

extension AppIntentsTests {
    /// The order of the jobs on the app's named index, and the move out of the default one (#2758).
    /// The live `CSSearchableIndex` isn't used: Apple forbids a custom index in an unsigned process.
    @Suite("SpotlightIndex")
    struct SpotlightIndexTests {
        private actor Journal {
            private(set) var lines: [String] = []
            func add(_ line: String) { lines.append(line) }
        }

        private struct Refused: Error {}

        /// Whether the old entries are gone, as the app's settings remember it between launches.
        private final class Memory: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var isSet: Bool { lock.withLock { value } }
            func set() { lock.withLock { value = true } }
        }

        private func makeIndex(_ journal: Journal, _ memory: Memory, failing: Bool = false) -> SpotlightIndex {
            SpotlightIndex(
                oldEntriesAreRemoved: { memory.isSet },
                recordRemoval: { memory.set() },
                removeOldEntries: {
                    await journal.add("remove old")
                    if failing { throw Refused() }
                })
        }

        @Test("the old entries go once, before the first new entry")
        func removesOldEntriesOnce() async throws {
            let journal = Journal()
            let memory = Memory()
            let index = makeIndex(journal, memory)
            try await index.run { await journal.add("first") }
            try await index.run { await journal.add("second") }
            #expect(await journal.lines == ["remove old", "first", "second"])

            let nextLaunch = makeIndex(journal, memory)
            try await nextLaunch.run { await journal.add("third") }
            #expect(await journal.lines == ["remove old", "first", "second", "third"])
        }

        @Test("when the old entries can't go, the new ones are written and the next launch tries again")
        func failedRemovalIsTriedAgain() async throws {
            let journal = Journal()
            let memory = Memory()
            let index = makeIndex(journal, memory, failing: true)
            try await index.run { await journal.add("first") }
            try await index.run { await journal.add("second") }
            #expect(await journal.lines == ["remove old", "first", "second"])
            #expect(!memory.isSet)

            try await makeIndex(journal, memory).run { await journal.add("third") }
            #expect(await journal.lines.suffix(2) == ["remove old", "third"])
            #expect(memory.isSet)
        }

        @Test("one job runs at a time, and a failed job doesn't stop the next one")
        func jobsDoNotOverlap() async throws {
            let journal = Journal()
            let memory = Memory()
            memory.set()
            let index = makeIndex(journal, memory)
            await withTaskGroup(of: Void.self) { group in
                for number in 0..<5 {
                    group.addTask {
                        try? await index.run {
                            await journal.add("start")
                            await Task.yield()
                            await journal.add("end")
                            if number.isMultiple(of: 2) { throw Refused() }
                        }
                    }
                }
            }
            #expect(await journal.lines == Array(repeating: ["start", "end"], count: 5).flatMap { $0 })
            await #expect(throws: Refused.self) { try await index.run { throw Refused() } }
        }

        @Test("Spotlight's request writes what still exists and removes what doesn't")
        func reindexReplaces() async throws {
            let page = PageEntity(AppIntentsTests.gPage())
            let journal = Journal()
            try await SpotlightReindex.replace(
                ["gone", page.id], with: [page],
                index: { await journal.add("index \($0.map(\.id))") },
                delete: { await journal.add("delete \($0)") })
            #expect(await journal.lines == ["delete [\"gone\"]", "index [\"\(page.id)\"]"])
        }
    }

    /// A page that Spotlight shows can belong to a site that isn't open (#2758).
    @Suite("ContentGraphLoader")
    struct ContentGraphLoaderTests {
        /// A store with one site on disk that has an About page and one draft.
        private func makeStore() async throws -> (store: SiteStore, siteID: String, folder: URL) {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("content-graph-loader-\(UUID().uuidString)")
            let siteID = UUID().uuidString
            let site = TestStore.site(id: siteID, name: "Harbor", path: folder.appendingPathComponent("Harbor").path)
            for (path, text) in [
                ("src/pages/about.astro", "---\ntitle: About\n---\n<h1>About</h1>\n"),
                ("src/content/notes/tide.md", "---\ntitle: Tide\ndraft: true\n---\nHigh at noon.\n"),
            ] {
                let file = site.sourceDirectory.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
            return (try await TestStore.with([site]), siteID, folder)
        }

        @Test("a query finds a page and a draft of a closed site by id")
        func findsContentOfAClosedSite() async throws {
            let (store, siteID, folder) = try await makeStore()
            defer { try? FileManager.default.removeItem(at: folder) }
            let graph = SiteContentGraph()
            try await ContentGraphOverride.$scoped.withValue(graph) {
                try await ContentGraphOverride.$loader.withValue(ContentGraphLoader(store: store)) {
                    let pages = try await PageEntityQuery().entities(
                        for: ["\(siteID):page:/about", "\(siteID):page:/gone"])
                    #expect(pages.map(\.route) == ["/about"])
                    let posts = try await PostEntityQuery().entities(for: ["\(siteID):post:tide"])
                    #expect(posts.map(\.isDraft) == [true])
                }
            }
            #expect(await graph.isPopulated(siteID: siteID))
        }

        @Test("a listed site that can't be read keeps its entries; the others can be judged")
        func unreadSiteIsNotSettled() async throws {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("content-graph-loader-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            // Its package is there, but it has no `Source/` to list.
            let unread = TestStore.site(id: "unread", name: "Harbor", path: folder.appendingPathComponent("Harbor").path)
            let loader = ContentGraphLoader(store: try await TestStore.with([unread]))
            let graph = SiteContentGraph()
            await graph.load(siteID: "read", pages: [], posts: [], images: [])
            await loader.load(siteIDs: ["unread", "read", "removed"], into: graph)
            let settled = await loader.settledIDs(
                ["unread:page:/a", "read:page:/b", "removed:page:/c"], in: graph)
            #expect(settled == ["read:page:/b", "removed:page:/c"])
        }

        @Test("every site on the list is read when Spotlight asks for everything")
        func loadsEverySite() async throws {
            let (store, siteID, folder) = try await makeStore()
            defer { try? FileManager.default.removeItem(at: folder) }
            let graph = SiteContentGraph()
            await ContentGraphLoader(store: store).loadAllSites(into: graph)
            #expect(await graph.pages(for: siteID).map(\.route) == ["/about"])
        }

        @Test("a site that isn't on the owner's list stays unread")
        func ignoresAnUnknownSite() async throws {
            let (store, _, folder) = try await makeStore()
            defer { try? FileManager.default.removeItem(at: folder) }
            let graph = SiteContentGraph()
            await ContentGraphLoader(store: store).load(siteIDs: ["someone-else"], into: graph)
            #expect(await graph.knownSiteIDs().isEmpty)
            #expect(ContentGraphLoader.siteIDs(ofContentIDs: ["a:page:/x", "a:post:y", "b:image:z", "odd"]) == ["a", "b"])
        }
    }
}
