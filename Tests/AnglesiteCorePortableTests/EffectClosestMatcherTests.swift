// Portable target because the matcher is pure Foundation and this is what the Linux CI leg runs.
// The model itself is a fake here: `FoundationModelAssistant.choose` needs Apple Intelligence.
import Testing
import Foundation
@testable import AnglesiteCore

@Suite("EffectClosestMatcher (#2171)")
struct EffectClosestMatcherTests {
    private actor Recorder {
        var requests: [(prompt: String, options: [String], limit: Int)] = []
        var lines: [String] = []
        func record(_ prompt: String, _ options: [String], _ limit: Int) { requests.append((prompt, options, limit)) }
        func log(_ line: String) { lines.append(line) }
    }

    private struct Boom: Error {}

    private static let catalog = EffectCatalog(entries: ["Glow", "Blob", "Tilt", "Grain"].map {
        EffectCatalogEntry(
            component: $0, title: "\($0) title", ownerDescription: "What \($0) looks like.",
            category: .generativeArt, keyProps: [:], snippet: "s")
    })

    private static func matches(answering answer: [String]) async -> [String] {
        await EffectClosestMatcher(choose: { _, _, _ in answer })
            .matches(for: "something soft", in: catalog).map(\.component)
    }

    @Test("keeps the model's order")
    func keepsOrder() async {
        #expect(await Self.matches(answering: ["Tilt", "Glow"]) == ["Tilt", "Glow"])
    }

    @Test("drops anything that isn't in the catalog, repeats, and matches past the limit")
    func filtersAnswer() async {
        #expect(await Self.matches(answering: ["Sparkle", "Blob", "Blob", "Glow title"]) == ["Blob"])
        #expect(await Self.matches(answering: ["Glow", "Blob", "Tilt", "Grain"]) == ["Glow", "Blob", "Tilt"])
        #expect(await Self.matches(answering: []).isEmpty)
    }

    @Test("asks with the catalog's ids as the only choices, and the owner's words cut to length")
    func asksForCatalogIDs() async throws {
        let recorder = Recorder()
        let matcher = EffectClosestMatcher(choose: { prompt, options, limit in
            await recorder.record(prompt, options, limit)
            return []
        })
        let long = String(repeating: "x", count: EffectClosestMatcher.maximumDescriptionLength + 50)
        _ = await matcher.matches(for: "  \(long)\n", in: Self.catalog)

        let request = try #require(await recorder.requests.first)
        #expect(request.options == ["Glow", "Blob", "Tilt", "Grain"])
        #expect(request.limit == EffectClosestMatcher.limit)
        #expect(request.prompt.contains("Blob: What Blob looks like."))
        #expect(request.prompt.hasSuffix("\n" + String(repeating: "x", count: EffectClosestMatcher.maximumDescriptionLength)))
    }

    @Test("a failure means no matches and leaves a line in the log")
    func failureIsLogged() async {
        let recorder = Recorder()
        let matcher = EffectClosestMatcher(choose: { _, _, _ in throw Boom() }, log: { await recorder.log($0) })
        #expect(await matcher.matches(for: "glow", in: Self.catalog).isEmpty)
        #expect(await recorder.lines.count == 1)
    }

    @Test("a cancelled request is quiet")
    func cancellationIsQuiet() async {
        let recorder = Recorder()
        let matcher = EffectClosestMatcher(choose: { _, _, _ in throw CancellationError() }, log: { await recorder.log($0) })
        #expect(await matcher.matches(for: "glow", in: Self.catalog).isEmpty)
        #expect(await recorder.lines.isEmpty)
    }

    @Test("a cancelled request is quiet when the framework reports it as its own error")
    func wrappedCancellationIsQuiet() async {
        let recorder = Recorder()
        let matcher = EffectClosestMatcher(choose: { _, _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            throw Boom()
        }, log: { await recorder.log($0) })
        let matches = await Task { await matcher.matches(for: "glow", in: Self.catalog) }.value
        #expect(matches.isEmpty)
        #expect(await recorder.lines.isEmpty)
    }

    @Test("an empty catalog asks nothing")
    func emptyCatalog() async {
        let recorder = Recorder()
        let matcher = EffectClosestMatcher(choose: { prompt, options, limit in
            await recorder.record(prompt, options, limit)
            return options
        })
        #expect(await matcher.matches(for: "glow", in: EffectCatalog(entries: [])).isEmpty)
        #expect(await recorder.requests.isEmpty)
    }
}
