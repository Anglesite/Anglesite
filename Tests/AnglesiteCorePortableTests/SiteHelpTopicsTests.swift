import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The help's text for the chat and Siri")
struct SiteHelpTopicsTests {
    /// A help book with the topics of a bakery and the general ones, in the form that
    /// `scripts/build-industry-help.py` writes. The real files are made when the app is built.
    private func withBook(site config: String?, _ body: (_ site: URL, _ book: URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SiteHelpTopics-\(UUID().uuidString)")
        let topics = root.appendingPathComponent("Anglesite.help/Contents/Resources/en.lproj/topics")
        let site = root.appendingPathComponent("Source")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in [topics, site] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let steps = #""steps": ["Choose Page ▸ New Page….", "Fill in the table."]"#
        try """
            {"topics": [
              {"task": "prices", "title": "Show what you bake, and the price", "words": ["price", "menu"], \(steps),
               "example": {"title": "Menu", "lines": ["Country loaf: your price, Each day"]}},
              {"task": "notice", "title": "Say when you are closed", "words": ["closed", "holiday"], \(steps),
               "example": {"title": "Closed for Thanksgiving", "lines": ["We bake again on Friday."]}},
              {"task": "donate", "title": "Ask for donations", "words": ["donation"], \(steps)}
            ]}
            """.write(to: topics.appendingPathComponent("bakery.json"), atomically: true, encoding: .utf8)
        try #"{"topics": [{"task": "prices", "title": "Show your products and prices", "words": ["price"], \#(steps)}]}"#
            .write(to: topics.appendingPathComponent("general.json"), atomically: true, encoding: .utf8)
        try config?.write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        try body(site, root.appendingPathComponent("Anglesite.help"))
    }

    @Test("a site gets the topics of its kind")
    func ownKind() throws {
        try withBook(site: "SITE_KIND=bakery\n") { site, book in
            let help = try SiteHelpTopics.load(forSiteAt: site, book: book)
            #expect(help.answer(to: "How do I show my prices?") == """
                Show what you bake, and the price
                1. Choose Page ▸ New Page….
                2. Fill in the table.
                Example, Menu:
                - Country loaf: your price, Each day
                """)
        }
    }

    @Test(
        "a site with no kind, or with one that the book doesn't have, gets the general topics",
        arguments: [nil, "SITE_NAME=Kettle\n", "SITE_KIND=not-a-kind\n", "SITE_KIND=../topics/bakery\n"])
    func general(config: String?) throws {
        try withBook(site: config) { site, book in
            let help = try SiteHelpTopics.load(forSiteAt: site, book: book)
            #expect(help.topics.map(\.title) == ["Show your products and prices"])
            #expect(help.topics.first?.example == nil)
        }
    }

    @Test("finds the topic from an owner's words", arguments: [
        ("Where can I put the menu?", "Show what you bake, and the price"),
        ("we close for the holidays", "Say when you are closed"),
        ("thanksgiving", "Say when you are closed"),
        ("I want a donation button", "Ask for donations"),
        ("How do I let people see the menus?", "Show what you bake, and the price"),
        ("our pricing", "Show what you bake, and the price"),
    ])
    func finds(question: String, title: String) throws {
        try withBook(site: "SITE_KIND=bakery\n") { site, book in
            let help = try SiteHelpTopics.load(forSiteAt: site, book: book)
            #expect(help.topic(for: question)?.title == title)
        }
    }

    @Test("names the topics when none fits", arguments: ["", "How do I do it on my site?", "What is a galaxy?", "How do I delete a price?"])
    func namesTheTopics(question: String) throws {
        try withBook(site: "SITE_KIND=bakery\n") { site, book in
            let help = try SiteHelpTopics.load(forSiteAt: site, book: book)
            #expect(help.topic(for: question) == nil)
            #expect(help.answer(to: question).contains("Say when you are closed"))
        }
    }

    @Test("a book with no topics is an error, not an empty help")
    func noTopics() throws {
        try withBook(site: nil) { site, _ in
            #expect(throws: (any Error).self) {
                try SiteHelpTopics.load(forSiteAt: site, book: site.appendingPathComponent("missing.help"))
            }
        }
    }
}
