import AnglesiteCore
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore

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

    @Test("each host that has a file has steps")
    func steps() {
        for host in WebsiteHost.allCases { #expect(ImportWebsiteView.steps(for: host).isEmpty == !host.hasExportFile) }
    }
}
