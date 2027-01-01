import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

extension TeamGitTests {
/// What a person is asked when a teammate published other text in the same place, and what their
/// answers do.
@Suite("SharedSiteQuestion")
struct SharedSiteQuestionTests {
    private typealias Site = SharedSiteUpdaterTests.Site
    private static let page = "src/pages/classes.md"
    private static let ana = SharedCopyAuthor(name: "Ana", email: "ana@example.invalid")

    private static func text(_ title: String = "Classes", _ first: String = "We start in May.", _ last: String = "Bring water.") -> String {
        "---\ntitle: \(title)\n---\n\n# Classes\n\n\(first)\n\n\(last)\n"
    }

    /// Both people changed the first paragraph. Each also changed something that the other didn't.
    private static func site() async throws -> Site {
        let site = try await Site([page: text(), "src/pages/index.md": "# Home\n"])
        try site.save(text("Classes", "We start in June.", "Bring water and a hat."), page)
        try site.publish([page: text("Our classes", "We start in April.")], "New dates")
        try site.publish(["src/pages/index.md": "# Hello\n"], "Home")
        _ = try await site.update()
        return site
    }

    @Test("a question has both texts, both dates, and the teammate who changed this page")
    func question() async throws {
        let site = try await Self.site()
        defer { site.remove() }
        let questions = try await site.updater.questions()
        #expect(questions.count == 1)
        let question = try #require(questions.first)
        #expect(question.path == Self.page && question.page == "Classes" && question.place.isEmpty)
        #expect(question.ours.text == "We start in June." && question.theirs.text == "We start in April.")
        #expect(question.ours.author == nil && question.theirs.author == "T")
        #expect(question.ours.date != nil && question.theirs.date != nil)
        #expect(question.canKeepBoth)
    }

    @Test("each answer puts its text in the page, keeps what only one person changed, and lets the publish go", arguments: [
        (SharedTextMerge.Choice.ours, "We start in June."), (.theirs, "We start in April."), (.both, "We start in April.\n\nWe start in June."),
    ])
    func answer(choice: SharedTextMerge.Choice, first: String) async throws {
        let site = try await Self.site()
        defer { site.remove() }
        let publisher = SharedSitePublisher(updater: site.updater, check: { .passed(warnings: []) }, restoreAppFiles: {})
        #expect(try await publisher.publish(message: "Dates", fallbackAuthor: Self.ana) == .questions([Self.page]))
        #expect(try await publisher.answer(try await publisher.questions().map { ($0, choice) })?.openPaths == [])
        #expect(site.text(Self.page) == Self.text("Our classes", first, "Bring water and a hat."))
        #expect(try site.status().isEmpty, "the answer is saved in the history")
        #expect(try await publisher.questions().isEmpty)
        guard case .sent = try await publisher.publish(message: "Dates", fallbackAuthor: Self.ana) else {
            Issue.record("the publish goes out after the answer")
            return
        }
        let published = try Site.git(["show", "main:\(Self.page)"], site.folder.appendingPathComponent("shared.git"))
        #expect(published + "\n" == Self.text("Our classes", first, "Bring water and a hat."))
    }

    @Test("an answer for a text that changed meanwhile does nothing, and the question comes again")
    func changedMeanwhile() async throws {
        let site = try await Self.site()
        defer { site.remove() }
        let old = try await site.updater.questions()
        try site.save(Self.text("Our classes", "We start in July.", "Bring water and a hat."), Self.page)
        #expect(try await site.updater.answer(old.map { ($0, .theirs) }) == nil)
        #expect(try await site.updater.answer([]) == nil)
        #expect(site.text(Self.page)?.contains("July") == true)
        #expect(try await site.updater.questions().map(\.ours.text) == ["We start in July."])
    }

    @Test("a deleted page and a picture are questions about the whole file")
    func wholeFile() async throws {
        let site = try await Site(["a.md": "a\n", "b.md": "b\n", "c.bin": "\0c"])
        defer { site.remove() }
        try site.save("mine\n", "a.md")
        try FileManager.default.removeItem(at: site.source.appendingPathComponent("b.md"))
        try site.save("\0mine", "c.bin")
        try site.publish(["a.md": nil, "b.md": "theirs\n", "c.bin": "\0theirs"])
        _ = try await site.update()
        let questions = try await site.updater.questions()
        #expect(questions.map(\.path) == ["a.md", "b.md", "c.bin"])
        #expect(questions.map(\.ours.isDeleted) == [false, true, false] && questions.map(\.theirs.isDeleted) == [true, false, false])
        #expect(questions.map(\.ours.text) == ["mine\n", nil, nil] && questions.map(\.theirs.text) == [nil, "theirs\n", nil])
        #expect(questions.allSatisfy { !$0.canKeepBoth })
        #expect(try await site.updater.answer(questions.map { ($0, $0.path == "c.bin" ? .ours : .theirs) })?.paths == ["a.md", "b.md"])
        #expect(site.text("a.md") == nil && site.text("b.md") == "theirs\n" && site.text("c.bin") == "\0mine")
        #expect(try site.state().open.isEmpty)
        #expect(try site.status().isEmpty)
    }

    @Test("the texts show without the marks of the file, unless only those differ")
    func readable() {
        func question(_ path: String, _ ours: String?, _ theirs: String?) -> SharedSiteQuestion {
            .init(
                path: path, page: nil, place: [], ours: .init(text: ours, contents: nil, date: nil, author: nil),
                theirs: .init(text: theirs, contents: nil, date: nil, author: nil), canKeepBoth: false, index: 0)
        }
        #expect(question("a.md", "**May** 1", "[June](/june) 1").readableTexts == ("May 1", "June 1"))
        #expect(question("a.md", "**May**", "May").readableTexts == ("**May**", "May"))
        #expect(question("a.astro", "<p>May</p>", nil).readableTexts == ("May", nil))
        #expect(question("a.astro", "<br>", "<p>May</p>").readableTexts == ("<br>", "<p>May</p>"))
        #expect(question("a.json", "**a**", "b").readableTexts == ("**a**", "b"))
    }

    @Test("the newer text stands chosen first")
    func suggestion() {
        func question(_ ours: TimeInterval?, _ theirs: TimeInterval?) -> SharedSiteQuestion {
            func version(_ time: TimeInterval?) -> SharedSiteQuestion.Version {
                .init(text: "a", contents: nil, date: time.map(Date.init(timeIntervalSince1970:)), author: nil)
            }
            return .init(path: "a", page: nil, place: [], ours: version(ours), theirs: version(theirs), canKeepBoth: false, index: 0)
        }
        #expect(question(2, 1).suggestion == .ours)
        #expect(question(1, 2).suggestion == .theirs)
        #expect(question(nil, 2).suggestion == .ours)
    }
}
}
