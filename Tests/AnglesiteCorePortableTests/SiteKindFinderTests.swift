// The model is a fake here: `FoundationModelAssistant.choose` needs Apple Intelligence.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("SiteKindFinder")
struct SiteKindFinderTests {
    private actor Recorder {
        var requests: [(prompt: String, options: [String], limit: Int)] = []
        var lines: [String] = []
        func record(_ prompt: String, _ options: [String], _ limit: Int) { requests.append((prompt, options, limit)) }
        func log(_ line: String) { lines.append(line) }
    }

    private struct Boom: Error {}

    private static let catalog = SiteKindCatalog(
        starters: [.init(id: "food", name: "Food"), .init(id: "trades", name: "Trades"), .init(id: "care", name: "Care")],
        kinds: [
            SiteKind(id: "bar", name: "Bar", starter: "food", also: ["wine bar"]),
            SiteKind(id: "bakery", name: "Bakery", starter: "food"),
            SiteKind(id: "repair", name: "Home repair", starter: "trades"),
            SiteKind(id: "pests", name: "Pest control", starter: "trades"),
            SiteKind(id: "groomer", name: "Pet groomer", starter: "care"),
        ],
        entries: [.init(words: ["vineyard"], kinds: ["bar", "bakery"])])

    /// A finder whose model answers `starters`, then `kinds`.
    private static func finder(starters: [String], kinds: [String], recorder: Recorder = Recorder()) -> SiteKindFinder {
        SiteKindFinder(catalog: catalog, choose: { prompt, options, limit in
            await recorder.record(prompt, options, limit)
            return options.contains("food") ? starters : kinds
        })
    }

    @Test("the model's picks come first, then the word matches")
    func order() async {
        let kinds = await Self.finder(starters: ["trades"], kinds: ["pests"]).kinds(for: "Falconer for vineyards")
        #expect(kinds.map(\.id) == ["pests", "bar", "bakery"])
    }

    @Test("the second list holds the word matches and the kinds of the chosen starters")
    func lists() async throws {
        let recorder = Recorder()
        _ = await Self.finder(starters: ["trades"], kinds: [], recorder: recorder).kinds(for: "Falconer for vineyards")
        let requests = await recorder.requests
        #expect(requests.map(\.options) == [["food", "trades", "care"], ["bar", "bakery", "repair", "pests"]])
        #expect(requests.map(\.limit) == [SiteKindFinder.starterLimit, SiteKindFinder.limit])
        let first = try #require(requests.first)
        #expect(first.prompt.contains("trades: Home repair, Pest control"))
        #expect(requests.last?.prompt.contains("bar: Bar (wine bar)") == true)
    }

    @Test("drops anything that wasn't in the list, and repeats")
    func filtersAnswer() async {
        let kinds = await Self.finder(starters: ["trades", "invented"], kinds: ["casino", "groomer", "pests", "pests"])
            .kinds(for: "birds of prey")
        #expect(kinds.map(\.id) == ["pests"])
    }

    @Test("asks nothing when the owner wrote a kind's name, or nothing")
    func noQuestion() async {
        let recorder = Recorder()
        let finder = Self.finder(starters: ["food"], kinds: ["bar"], recorder: recorder)
        #expect(await finder.kinds(for: "My bakery").map(\.id) == ["bakery"])
        #expect(await finder.kinds(for: " \n").isEmpty)
        #expect(await recorder.requests.isEmpty)
    }

    @Test("cuts a long description")
    func cutsDescription() async {
        let recorder = Recorder()
        let text = String(repeating: "x", count: SiteKindFinder.maximumDescriptionLength + 50)
        _ = await Self.finder(starters: ["food"], kinds: [], recorder: recorder).kinds(for: "  \(text)\n")
        for request in await recorder.requests {
            #expect(request.prompt.hasSuffix("\n" + text.prefix(SiteKindFinder.maximumDescriptionLength)))
        }
    }

    @Test("with no starter and no word match, asks once and finds nothing")
    func nothingFits() async {
        let recorder = Recorder()
        #expect(await Self.finder(starters: [], kinds: ["bar"], recorder: recorder).kinds(for: "zzz").isEmpty)
        #expect(await recorder.requests.count == 1)
    }

    @Test("without a model, the word search answers alone")
    func wordsOnly() async {
        let kinds = await SiteKindFinder(catalog: Self.catalog, choose: nil).kinds(for: "Falconer for vineyards")
        #expect(kinds.map(\.id) == ["bar", "bakery"])
    }

    @Test("a failure leaves the word matches and a line in the log")
    func failure() async {
        let recorder = Recorder()
        let finder = SiteKindFinder(
            catalog: Self.catalog, choose: { _, _, _ in throw Boom() }, log: { await recorder.log($0) })
        #expect(await finder.kinds(for: "Falconer for vineyards").map(\.id) == ["bar", "bakery"])
        #expect(await recorder.lines.count == 1)
    }

    @Test("a cancelled request is quiet and empty, also as the framework's own error")
    func cancellation() async {
        let recorder = Recorder()
        let direct = SiteKindFinder(
            catalog: Self.catalog, choose: { _, _, _ in throw CancellationError() }, log: { await recorder.log($0) })
        #expect(await direct.kinds(for: "vineyard").isEmpty)
        let wrapped = SiteKindFinder(catalog: Self.catalog, choose: { _, _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            throw Boom()
        }, log: { await recorder.log($0) })
        #expect(await Task { await wrapped.kinds(for: "vineyard") }.value.isEmpty)
        #expect(await recorder.lines.isEmpty)
    }

    /// The real chooser runs in a task of its own, so it answers also after a cancel.
    @Test("an answer that comes after a cancel starts no second request")
    func lateAnswer() async {
        let recorder = Recorder()
        let finder = SiteKindFinder(catalog: Self.catalog, choose: { prompt, options, limit in
            await recorder.record(prompt, options, limit)
            withUnsafeCurrentTask { $0?.cancel() }
            return ["food"]
        }, log: { await recorder.log($0) })
        #expect(await Task { await finder.kinds(for: "vineyard") }.value.isEmpty)
        #expect(await recorder.requests.count == 1)
        #expect(await recorder.lines.isEmpty)
    }

    @Test("each prompt for the template's kinds stays well inside the model's window")
    func promptSize() async throws {
        let catalog = try SiteKindDescriptions.templateCatalog()
        let recorder = Recorder()
        let sizes = Dictionary(grouping: catalog.kinds, by: \.starter).sorted { $0.value.count > $1.value.count }
        let finder = SiteKindFinder(catalog: catalog, choose: { prompt, options, limit in
            await recorder.record(prompt, options, limit)
            return options.contains(sizes[0].key) ? sizes.prefix(limit).map(\.key) : []
        })
        _ = await finder.kinds(for: String(repeating: "vineyard ", count: 60))
        let requests = await recorder.requests
        #expect(requests.count == 2)
        for request in requests {
            // The ids are in the prompt, and a second time in the answer's schema.
            let text = request.prompt + request.options.joined(separator: "\n")
            #expect(FoundationModelContextBudget.estimatedTokens(for: text) < FoundationModelContextBudget.onDeviceTokenBudget / 2)
        }
    }
}
