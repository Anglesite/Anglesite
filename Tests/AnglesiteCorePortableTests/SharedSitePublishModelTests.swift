import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// The publish sheet when a teammate published other text in the same place. What the answers do to a
/// file is in `SharedSiteQuestionTests`.
@Suite("SharedSitePublishModel", .serialized)
@MainActor
struct SharedSitePublishModelTests {
    private nonisolated static let page = "src/pages/index.md"

    /// A joined site whose page this person and a teammate both changed.
    private struct Team {
        let root: URL
        let source: URL
        let config: URL
        let publisher: SharedSitePublisher
        private let teammate: URL

        init() async throws {
            root = try makeTempDir(prefix: "team-publish")
            teammate = root.appendingPathComponent("teammate")
            for (path, text) in [".site-config": "SITE_NAME=Team\n", "package.json": "{}\n", page: "May\n"] {
                let url = teammate.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            try CommittedFiles.git(["init", "-q", "-b", "main"], in: teammate)
            try Self.commit("first", in: teammate)
            let shared = root.appendingPathComponent("shared.git")
            try CommittedFiles.git(["clone", "-q", "--bare", teammate.path, shared.path], in: root)
            let package = try await SharedSiteJoiner().join(
                shared.absoluteString, name: "Team", author: .init(name: "Ana", email: ""), into: root.appendingPathComponent("Sites"), onStep: { _ in })
            source = package.sourceURL
            config = package.configURL
            let updater = SharedSiteUpdater(copy: SharedCopy(directory: source), configDirectory: package.configURL, templateDirectory: nil)
            publisher = SharedSitePublisher(updater: updater, check: { .passed(warnings: []) }, restoreAppFiles: {})
            try Data("June\n".utf8).write(to: source.appendingPathComponent(page))
            try Self.commit("mine", in: source)
            try Data("April\n".utf8).write(to: teammate.appendingPathComponent(page))
            try Self.commit("theirs", in: teammate)
            try CommittedFiles.git(["push", "-q", shared.path, "main"], in: teammate)
        }

        var text: String? { try? String(contentsOf: source.appendingPathComponent(page), encoding: .utf8) }

        private static func commit(_ message: String, in directory: URL) throws {
            try CommittedFiles.git(["config", "user.name", "Ben"], in: directory)
            try CommittedFiles.git(["config", "user.email", "ben@example.invalid"], in: directory)
            try CommittedFiles.git(["add", "-A"], in: directory)
            try CommittedFiles.git(["commit", "-q", "-m", message], in: directory)
        }
    }

    /// Presses Publish, and waits for the question.
    private func ask(
        _ model: SharedSitePublishModel, _ team: Team, watch: @escaping @Sendable () async -> SharedSiteLiveWatch? = { nil }
    ) async throws -> SharedSiteQuestion {
        model.start(team.publisher, didChange: { _ in }, watch: watch)
        await model.open()
        #expect(model.phase == .ready && model.sheetPresented)
        model.publish()
        try await waitUntil("the question") { if case .questions = model.phase { true } else { false } }
        guard case .questions(let questions) = model.phase, questions.count == 1 else { throw CancellationError() }
        return questions[0]
    }

    @Test("the chosen text goes in the page, and the publish goes on")
    func choose() async throws {
        let team = try await Team(), model = SharedSitePublishModel(fallbackMessage: { _ in "Changed" })
        defer { try? FileManager.default.removeItem(at: team.root) }
        let question = try await ask(model, team)
        #expect(question.ours.text == "June" && question.theirs.text == "April" && question.theirs.author == "Ben")
        #expect(model.choices[question.id] == question.suggestion)
        model.choices[question.id] = .theirs
        #expect(await model.useChoices())
        try await waitUntil("the publish ends") { !model.isRunning }
        // With the teammate's text there is nothing of this person's left to send.
        #expect(model.phase == .nothingToSend && team.text == "April\n")
    }

    @Test("Edit Text puts the chosen text in the page and publishes nothing")
    func edit() async throws {
        let team = try await Team(), model = SharedSitePublishModel(fallbackMessage: { _ in "Changed" })
        defer { try? FileManager.default.removeItem(at: team.root) }
        let question = try await ask(model, team)
        model.choices[question.id] = .ours
        #expect(await model.useChoices(edits: true))
        #expect(!model.sheetPresented && !model.isRunning && team.text == "June\n")
        #expect(try await !team.publisher.review().isEmpty)
    }

    @Test("a publish that the host can't build says so once, and the toolbar keeps it")
    func notLive() async throws {
        let team = try await Team(), model = SharedSitePublishModel(fallbackMessage: { _ in "Changed" })
        defer { try? FileManager.default.removeItem(at: team.root) }
        let report = URL(string: "https://dash.cloudflare.com/x")
        let question = try await ask(model, team, watch: { [source = team.source, config = team.config] in
            SharedSiteLiveWatch(
                copy: SharedCopy(directory: source), configDirectory: config, result: { _ in .failed(report: report) },
                sleep: { _ in throw CancellationError() })
        })
        #expect(model.live == nil, "nothing was published from here yet")
        model.choices[question.id] = .ours
        #expect(await model.useChoices())
        try await waitUntil("the result of the build") { model.live != nil }
        #expect(model.live == .failed(report: report) && model.liveReport == report)
        #expect(model.liveFailurePresented && !model.sheetPresented)
        model.stop()
        #expect(model.live == nil && !model.liveFailurePresented)
    }
}
