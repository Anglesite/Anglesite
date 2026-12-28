import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// Runs owners' questions against the topics that the app ships, for all kinds of site. The files are
/// generated, so the suite builds them first. The rules of the search are in `SiteHelpTopicsTests`.
@Suite("The help's answers in the real help book")
struct SiteHelpTopicsBookTests {
    private static let book = Result { try buildTopics() }

    /// The topics by file name, from `scripts/build-industry-help.py`.
    private static func buildTopics() throws -> [String: SiteHelpTopics] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("help-topics-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let build = Process()
        build.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        build.arguments = [
            "python3", try packageRepoRoot().appendingPathComponent("scripts/build-industry-help.py").path,
            "--topics", folder.path,
        ]
        build.standardOutput = FileHandle.nullDevice
        try build.run()
        build.waitUntilExit()
        try #require(build.terminationStatus == 0, "scripts/build-industry-help.py failed")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: files.map {
            ($0.lastPathComponent, try JSONDecoder().decode(SiteHelpTopics.self, from: Data(contentsOf: $0)))
        })
    }

    @Test("a question gets the task that it is about", arguments: [
        ("How do I show my prices?", "prices"), ("what does it cost", "prices"),
        ("How do I add a page?", "page"), ("I want a page about our history", "page"),
        ("add a picture of my work", "photos"),
        ("How can customers contact me?", "form"), ("How do people email me?", "form"),
        ("How can customers book me?", "booking"), ("take reservations", "booking"),
        ("we are closed on Monday", "notice"), ("How do I change my hours?", "notice"),
        ("add a concert", "event"), ("add a class to the calendar", "event"),
        ("How do I make a post?", "post"), ("start a blog", "post"),
        ("I want a QR code", "qr"), ("make a poster", "qr"),
        ("How do I share a draft?", "draft"), ("let my partner check it first", "draft"),
        ("How do I let customers pay?", "buy"), ("add a buy button", "buy"),
        ("ask for donations", "donate"), ("start a podcast", "podcast"),
    ])
    func findsTheTask(question: String, task: String) throws {
        let book = try Self.book.get()
        #expect(book["general.json"]?.topic(for: question)?.task == task)
        // A few kinds have a task of their own that is closer: "book" is also what a writer sells.
        let others = book.filter { $0.value.topic(for: question)?.task != task }.keys.sorted()
        #expect(others.count <= 6, "\(others)")
    }

    @Test("a question that the help has no steps for gets none", arguments: [
        "How do I delete a page?", "How do I get reviews?", "How do I change the page title?",
        "How do I print the page?", "How do I check my site for errors?", "How do I take my site offline?",
        "What is my site about?", "How do I publish my site?", "How do I change the font?",
        "How do I format text?", "connect my domain", "How do I sign in to Cloudflare?",
        "What should I do first?", "move my site from WordPress",
    ])
    func hasNoAnswer(question: String) throws {
        let wrong = try Self.book.get().compactMapValues { $0.topic(for: question)?.title }
        #expect(wrong.isEmpty)
    }

    @Test("each keyword can match")
    func keywordsMatch() throws {
        let topics = try #require(try Self.book.get()["general.json"]).topics
        for topic in topics {
            for keyword in topic.words {
                let words = SiteHelpTopics.words(in: keyword)
                #expect(words.count > 1 || SiteHelpTopics.commonWords.isDisjoint(with: words), "\(topic.task): \(keyword)")
                #expect(SiteHelpTopics.wordsWithNoTopic.isDisjoint(with: words), "\(topic.task): \(keyword)")
            }
        }
    }
}
