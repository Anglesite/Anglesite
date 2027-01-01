import AnglesiteCore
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
        site: OldWebsite? = Self.squarespace, publicPaths: Set<String>? = ["/about"],
        exports: [(channel: WXRChannel, entries: [WXREntry])] = Self.exports(), answer: Answer = Answer()
    ) -> ImportWebsiteModel {
        ImportWebsiteModel(
            find: { text in
                guard text != "bad" else { throw OldWebsite.Problem.notAnAddress }
                guard let site else { throw OldWebsite.Problem.noAnswer("offline") }
                return site
            },
            publicPaths: { _ in publicPaths },
            importFiles: { _, question in
                answer.choice = try await question(exports)
                return nil
            })
    }

    /// Lets the import go on until the window asks.
    private func waitForPages(_ model: ImportWebsiteModel) async -> [SwitchedOffPage] {
        for _ in 0..<1_000 {
            if case .pages(let pages) = model.step { return pages }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return []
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
            #expect(await waitForPages(model) == [page])
            if wanted { model.wantedPages = [page.id] }
            model.answerPages(goOn: true)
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
        #expect(await waitForPages(model).count == 1)
        model.answerPages(goOn: false)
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

    @Test("a Squarespace file gets the question also after the address of another website")
    func anotherAddress() async throws {
        let model = makeModel(site: OldWebsite(url: Self.squarespace.url, host: .wordPress))
        model.address = "other.example"
        await model.lookUp()
        let task = Task { try await model.importSite(from: Self.files) }
        #expect(await waitForPages(model).count == 1)
        model.answerPages(goOn: false)
        _ = try await task.value
    }

    @Test("each host that has a file has steps")
    func steps() {
        for host in WebsiteHost.allCases { #expect(ImportWebsiteView.steps(for: host).isEmpty == !host.hasExportFile) }
    }
}
