import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("Import Website window (#1615)")
@MainActor
struct ImportWebsiteModelTests {
    private static let squarespace = OldWebsite(url: URL(string: "https://old.example/")!, host: .squarespace)
    private static let files = [URL(fileURLWithPath: "/tmp/export.xml")]

    private static func exports(
        _ text: String = #"<img src="https://images.squarespace-cdn.com/a.jpg">"#
    ) -> [(channel: WXRChannel, entries: [WXREntry])] {
        func entry(_ path: String, _ title: String) -> WXREntry {
            WXREntry(title: title, link: path, postType: "page", status: "publish", published: nil, contentEncoded: text, excerptEncoded: nil)
        }
        return [(WXRChannel(title: "Pots", link: "https://old.example"), [entry("/about", "About"), entry("/old-prices", "Old prices")])]
    }

    /// What the import got from the question about the pages.
    private final class Answer {
        var choice: SiteActions.PageChoice?
    }

    private func makeModel(
        site: OldWebsite? = Self.squarespace, other: OldWebsite? = nil, publicPaths: Set<String>? = ["/about"],
        exports: [(channel: WXRChannel, entries: [WXREntry])] = Self.exports(), answer: Answer = Answer()
    ) -> ImportWebsiteModel {
        ImportWebsiteModel(
            find: { text in
                guard text != "bad" else { throw OldWebsite.Problem.notAnAddress }
                guard let site = text == "other.example" ? other : site else { throw OldWebsite.Problem.noAnswer("offline") }
                return site
            },
            // The other website has no page that is switched off.
            publicPaths: { $0 == other ? ["/about", "/old-prices"] : publicPaths },
            importFiles: { _, question, _ in
                answer.choice = try await question(exports)
                return nil
            })
    }

    /// Lets the import go on until the window asks.
    private func waitForPages(_ model: ImportWebsiteModel) async throws -> [SwitchedOffPage] {
        var pages: [SwitchedOffPage] = []
        try await waitUntil("the question about the pages") {
            if case .pages(let asked) = model.step { pages = asked }
            return !pages.isEmpty
        }
        return pages
    }

    @Test("an address goes to the steps of its host, and a wrong one stays with a reason")
    func address() async {
        let model = makeModel()
        model.address = "bad"
        await model.lookUp()
        #expect(model.step == .address)
        #expect(model.failure?.summary == "That isn't the address of a website. Type an address such as example.com.")
        model.address = "old.example"
        await model.lookUp()
        #expect(model.step == .file && model.website == Self.squarespace && model.failure == nil)
    }

    @Test("a switched-off page stays on the old site, unless the owner chooses it")
    func pages() async throws {
        for wanted in [false, true] {
            let answer = Answer()
            let model = makeModel(answer: answer)
            model.address = "old.example"
            await model.lookUp()
            let task = Task { try await model.importSite(from: Self.files) }
            let page = SwitchedOffPage(id: "old.example/old-prices", title: "Old prices")
            #expect(try await waitForPages(model) == [page])
            if wanted { model.wantedPages = [page.id] }
            model.answer(goOn: true)
            _ = try await task.value
            #expect(answer.choice?.leavingOut == (wanted ? [] : [page]))
            #expect(answer.choice?.isUnknown == false)
        }
    }

    @Test("Cancel at the question stops the import without an error")
    func cancel() async throws {
        let answer = Answer()
        let model = makeModel(answer: answer)
        model.haveFile()
        let task = Task { try await model.importSite(from: Self.files) }
        #expect(try await waitForPages(model).count == 1)
        model.answer(goOn: false)
        #expect(try await task.value == nil)
        #expect(model.step == .file && answer.choice == nil)
    }

    @Test("without a site map the summary has to say so, and another host gets no question")
    func noQuestion() async throws {
        for site in [Self.squarespace, nil] {
            let unknown = Answer()
            let first = makeModel(site: site, publicPaths: nil, answer: unknown)
            first.haveFile()
            _ = try await first.importSite(from: Self.files)
            #expect(unknown.choice?.isUnknown == true)
        }

        let wordPress = Answer()
        let second = makeModel(site: OldWebsite(url: Self.squarespace.url, host: .wordPress), exports: Self.exports("x"), answer: wordPress)
        second.haveFile()
        _ = try await second.importSite(from: Self.files)
        #expect(wordPress.choice?.isUnknown == false && wordPress.choice?.leavingOut.isEmpty == true)
    }

    @Test("the site map is the one of the file's own website, also after the address of another one", arguments: [WebsiteHost.wordPress, .squarespace])
    func anotherAddress(host: WebsiteHost) async throws {
        let other = OldWebsite(url: URL(string: "https://other.example/")!, host: host)
        let model = makeModel(other: other)
        model.address = "other.example"
        await model.lookUp()
        #expect(model.website == other)
        let task = Task { try await model.importSite(from: Self.files) }
        #expect(try await waitForPages(model).count == 1)
        model.answer(goOn: false)
        _ = try await task.value

        // Its own one doesn't answer, or has a new website by now.
        for site in [nil, OldWebsite(url: Self.squarespace.url, host: .wordPress)] {
            let unknown = Answer()
            let second = makeModel(site: site, other: other, answer: unknown)
            second.address = "other.example"
            await second.lookUp()
            _ = try await second.importSite(from: Self.files)
            #expect(unknown.choice?.isUnknown == true)
        }
    }

    @Test("a website that answers late doesn't change an import that runs")
    func lateAnswer() async throws {
        let (answers, late) = AsyncStream<OldWebsite>.makeStream()
        let website = Self.squarespace
        let exports = Self.exports()
        let model = ImportWebsiteModel(
            find: { text in
                guard text == "slow.example" else { return website }
                // The task is cancelled by now, so the wait needs one that isn't.
                return await Task.detached { for await site in answers { return site }; return website }.value
            },
            publicPaths: { _ in ["/about"] },
            importFiles: { _, question, _ in
                _ = try await question(exports)
                return nil
            })
        model.address = "slow.example"
        let search = Task { await model.lookUp() }
        try await waitUntil("the search") { model.isLooking }
        model.haveFile()
        #expect(!model.isLooking)
        let task = Task { try await model.importSite(from: Self.files) }
        let pages = try await waitForPages(model)
        late.yield(website)
        await search.value
        #expect(pages.count == 1 && model.step == .pages(pages) && model.website == nil)
        model.close()
        #expect(try await task.value == nil)
    }

    private static let review = SiteActions.ImportReview(
        siteName: "Pots",
        outline: ImportOutline(exports: [], content: ResolvedContent(items: [], homepage: nil, skippedURLs: [], problems: []), menu: nil, now: Date()),
        catalog: ThemeCatalog(themes: []), themes: [], themeID: "astropaper", templateURL: URL(fileURLWithPath: "/tmp"))

    @Test("the summary and the themes come before the import, and the chosen theme goes into it")
    func review() async throws {
        for goesOn in [true, false] {
            var chosen: ThemeChoice?
            let model = ImportWebsiteModel(
                importFiles: { _, _, review in
                    chosen = try await review(Self.review)
                    return nil
                }, makeThemeSearch: { _ in ThemeSearch() })
            model.haveFile()
            let task = Task { try await model.importSite(from: Self.files) }
            try await waitUntil("the summary") { model.step == .summary }
            #expect(model.review?.siteName == "Pots" && model.canClose)
            #expect(model.themeChoice == ThemeChoice(id: "astropaper"))
            model.showLooks()
            #expect(model.step == .look)
            model.themeChoice = ThemeChoice(id: "neon")
            model.showSummary()
            #expect(model.step == .summary)
            model.showLooks()
            model.answer(goOn: goesOn)
            _ = try await task.value
            #expect(chosen == (goesOn ? ThemeChoice(id: "neon") : nil))
            #expect(model.step == .file && model.review == nil)
        }
    }

    @Test("a window that closes while the file is read asks nothing, and makes no site")
    func closeWhileReading() async throws {
        let (goesOn, go) = AsyncStream<Void>.makeStream()
        var madeSite = false
        let model = ImportWebsiteModel(
            importFiles: { _, _, review in
                for await _ in goesOn { break }
                _ = try await review(Self.review)
                madeSite = true
                return nil
            }, makeThemeSearch: { _ in ThemeSearch() })
        model.haveFile()
        let task = Task { try await model.importSite(from: Self.files) }
        try await waitUntil("the reading") { model.step == .reading }
        #expect(model.canClose)
        model.close()
        #expect(model.step == .file)
        go.yield()
        #expect(try await task.value == nil)
        #expect(!madeSite && model.step == .file)
    }

    @Test("an import that was stopped has no effect on the next one, and its errors stay quiet")
    func stoppedImport() async throws {
        struct Unreadable: Error {}
        let (goesOn, go) = AsyncStream<Void>.makeStream()
        var runs = 0
        var wasCancelled = false
        let model = ImportWebsiteModel(
            importFiles: { _, _, review in
                runs += 1
                guard runs == 1 else {
                    _ = try await review(Self.review)
                    return nil
                }
                // The task is cancelled by now, so the wait needs one that isn't.
                await Task.detached { for await _ in goesOn { break } }.value
                wasCancelled = Task.isCancelled
                throw Unreadable()
            }, makeThemeSearch: { _ in ThemeSearch() })
        model.haveFile()
        let first = Task { try await model.importSite(from: Self.files) }
        try await waitUntil("the reading") { runs == 1 }
        model.close()
        let second = Task { try await model.importSite(from: Self.files) }
        try await waitUntil("the summary") { model.step == .summary }
        go.yield()
        #expect(try await first.value == nil)
        #expect(wasCancelled && model.step == .summary && model.review != nil)
        model.close()
        #expect(try await second.value == nil)
        #expect(model.step == .file && model.review == nil)
    }

    // MARK: - The copy from the address

    nonisolated private static let pots = OldWebsite(url: URL(string: "https://old.example/")!, host: .other)

    /// A website in memory that a test holds at a page.
    private actor Website: PageReading {
        /// What happens instead at the first visit of a page.
        private var problems: [String: PageFinder.VisitError]
        private let held: String?
        private var isHeld = false
        private(set) var opened: [String] = []

        init(problems: [String: PageFinder.VisitError] = [:], held: String? = nil) {
            self.problems = problems
            self.held = held
        }

        func isWaiting() -> Bool { isHeld }

        func read(_ page: URL) async throws -> PageCapture {
            if let problem = problems.removeValue(forKey: page.path) { throw problem }
            if page.path == held, !opened.contains(page.path) {
                isHeld = true
                while !Task.isCancelled { await Task.yield() }
            }
            opened.append(page.path)
            return PageCapture(
                extraction: ExtractionRecord(title: page.path, markdown: "Words"), address: page.absoluteString, links: ["/", "/a", "/b"])
        }
    }

    /// The copy and the import of a test.
    private final class Copies {
        let store = WebsiteCopyStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("import-copies-\(UUID().uuidString)", isDirectory: true))
        let now = LockedValue(Date(timeIntervalSince1970: 0))
        /// The pages that came into the import, each time.
        var imported: [[String]] = []
        var stopsImport = false
        var site: SiteStore.Site?

        func remove() {
            try? FileManager.default.removeItem(at: store.directory(for: ImportWebsiteModelTests.pots).deletingLastPathComponent())
        }
    }

    private func makeCopyModel(_ website: Website, _ copies: Copies, host: WebsiteHost = .other, allowance: Int? = nil) async throws -> ImportWebsiteModel {
        if let allowance {
            // The question comes after 500 pages.
            let list = PageList(home: Self.pots.url, allowance: allowance)
            try CodableFileStore<PageFinder.Progress>.json(fileURL: PageCopier.listFile(in: copies.store.directory(for: Self.pots)))
                .save(PageFinder.Progress(list: list))
        }
        let clock = copies.now
        let model = ImportWebsiteModel(
            find: { text in OldWebsite(url: text == "cups.example" ? URL(string: "https://cups.example/")! : Self.pots.url, host: host) },
            makeCopy: { old in
                let copier = try PageCopier(
                    website: old, directory: copies.store.directory(for: old),
                    transport: { request, _ in (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) },
                    sleep: { _ in }, now: { clock.value })
                return .init(copier: copier, reader: website)
            },
            importCopy: { copier, _, _ in
                copies.imported.append(await copier.copiedSite().pages.map { URL(string: $0.address)!.path })
                if copies.stopsImport { throw CancellationError() }
                return copies.site
            },
            copies: copies.store, now: { clock.value })
        model.address = "old.example"
        await model.lookUp()
        return model
    }

    @Test("the copy starts after the owner says that the website is theirs, and its pages become the site")
    func copy() async throws {
        let copies = Copies()
        defer { copies.remove() }
        let model = try await makeCopyModel(Website(), copies)
        #expect(model.step == .copy && model.savedPageCount == 0)
        #expect(try await model.copyPages() == nil)
        #expect(model.step == .copy && copies.imported.isEmpty)

        // The owner stops at the summary, and the pages are still here.
        model.isOwner = true
        copies.stopsImport = true
        #expect(try await model.copyPages() == nil)
        #expect(copies.imported == [["/", "/a", "/b"]])
        #expect(model.step == .stopped(.finished) && model.copiedCount == 3 && model.foundCount == 3)
        #expect(copies.store.savedPageCount(of: Self.pots) == 3)

        copies.stopsImport = false
        copies.site = SiteStore.Site(id: "s", name: "Pots", packageURL: URL(fileURLWithPath: "/tmp/Pots.anglesite"), isValid: true, missingSentinels: [], lastSeen: Date())
        #expect(try await model.usePages()?.id == "s")
        // The owner can try again when some of the pictures didn't come.
        #expect(copies.imported.count == 2 && copies.store.savedPageCount(of: Self.pots) == 3)
    }

    @Test("a pause keeps the pages, and the copy goes on or uses the ones that are here")
    func pause() async throws {
        let copies = Copies()
        defer { copies.remove() }
        let website = Website(held: "/a")
        let model = try await makeCopyModel(website, copies)
        model.isOwner = true
        let task = Task { try await model.copyPages() }
        try await waitUntil("the second page") { await website.isWaiting() }
        #expect(model.step == .copying && model.canClose)
        model.pause()
        #expect(model.isPausing)
        _ = try await task.value
        #expect(model.step == .stopped(.paused) && !copies.imported.contains { $0.count == 3 })

        _ = try await model.usePages()
        #expect(copies.imported.count == 1 && model.step == .stopped(.paused))
        _ = try await model.copyPages()
        #expect(copies.imported.last == ["/", "/a", "/b"])
    }

    @Test("a window that closes during the copy keeps the pages for the next time, or for a new start")
    func closeWhileCopying() async throws {
        let copies = Copies()
        defer { copies.remove() }
        let website = Website(held: "/a")
        let model = try await makeCopyModel(website, copies)
        model.isOwner = true
        let task = Task { try await model.copyPages() }
        try await waitUntil("the second page") { await website.isWaiting() }
        model.close()
        #expect(model.step == .copy && model.savedPageCount == 1 && copies.imported.isEmpty)

        // The first copy still ends its page, which must not come back into the new one.
        model.startAgain()
        #expect(model.savedPageCount == 0 && model.step == .copy)
        _ = try await model.copyPages()
        #expect(try await task.value == nil)
        #expect(copies.imported == [["/", "/a", "/b"]])
        #expect(await website.opened.filter { $0 == "/" }.count == 2)

        let next = try await makeCopyModel(Website(), copies)
        #expect(next.savedPageCount == 3)
    }

    @Test("a check for robots and a large website ask the owner, and nothing goes around them")
    func stops() async throws {
        let copies = Copies()
        defer { copies.remove() }
        let model = try await makeCopyModel(Website(problems: ["/a": .robotCheck]), copies, allowance: 2)
        model.isOwner = true
        #expect(try await model.copyPages() == nil)
        #expect(model.step == .stopped(.robotCheck) && copies.imported.isEmpty)
        #expect(try await model.copyPages() == nil)
        #expect(model.step == .stopped(.question) && model.copiedCount == 2 && model.foundCount == 3)
        _ = try await model.copyPages()
        #expect(model.step == .stopped(.finished) && copies.imported.last?.count == 3)
    }

    @Test("the copy doesn't go on before the time that the old website asks for")
    func waits() async throws {
        let copies = Copies()
        defer { copies.remove() }
        let website = Website(problems: ["/a": .askedToWait(600)])
        let model = try await makeCopyModel(website, copies)
        model.isOwner = true
        _ = try await model.copyPages()
        #expect(model.step == .stopped(.askedToWait(600)) && !model.canGoOn)
        _ = try await model.copyPages()
        #expect(model.step == .stopped(.askedToWait(600)))
        #expect(await website.opened == ["/"])

        // No other way in the window leads around it, and another website has nothing to wait for.
        model.goBack()
        #expect(model.step == .address)
        await model.lookUp()
        guard case .stopped(.askedToWait) = model.step else { Issue.record("got \(model.step)"); return }
        let again = try await makeCopyModel(website, copies)
        again.isOwner = true
        _ = try await again.copyPages()
        #expect(again.step == .stopped(.askedToWait(600)))
        again.goBack()
        again.address = "cups.example"
        await again.lookUp()
        #expect(again.step == .copy && again.canGoOn && !again.isOwner)

        copies.now.value += 600
        _ = try await model.copyPages()
        #expect(model.step == .stopped(.finished))
    }

    @Test("a host with a file shows its steps first, and one that forbids a copy never offers it")
    func hosts() async throws {
        let copies = Copies()
        defer { copies.remove() }
        let wordPress = try await makeCopyModel(Website(), copies, host: .wordPress)
        #expect(wordPress.step == .file)
        wordPress.copyInstead()
        #expect(wordPress.step == .copy)
        wordPress.goBack()
        #expect(wordPress.step == .file)
        wordPress.goBack()
        #expect(wordPress.step == .address)

        for host in WebsiteHost.allCases where !host.allowsAutomaticCopy {
            let model = try await makeCopyModel(Website(), copies, host: host)
            model.isOwner = true
            model.copyInstead()
            #expect(try await model.copyPages() == nil)
            #expect(model.step == .file && copies.imported.isEmpty)
        }

        let other = try await makeCopyModel(Website(), copies)
        other.useFile()
        #expect(other.step == .file)
        other.goBack()
        #expect(other.step == .copy)
        other.goBack()
        #expect(other.step == .address)
    }

    @Test("each host that has a file has steps")
    func steps() {
        for host in WebsiteHost.allCases { #expect(ImportWebsiteView.steps(for: host).isEmpty == !host.hasExportFile) }
    }
}
