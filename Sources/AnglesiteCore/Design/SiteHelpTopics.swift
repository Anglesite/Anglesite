import Foundation

/// The steps for common tasks, with examples for one kind of site. It is the text of the help book,
/// for the chat and Siri.
///
/// `scripts/build-industry-help.py` writes one file for each kind into the book, next to the pages.
public struct SiteHelpTopics: Sendable, Decodable {
    /// How to do one thing in the app.
    public struct Topic: Sendable, Equatable, Decodable {
        /// The id of the task in the help's data, such as `prices`.
        public let task: String
        /// What the owner gets done, such as "Show your products and prices".
        public let title: String
        /// Other words and phrases for it that an owner uses.
        public let words: [String]
        /// The steps, in order. Each names the app's own commands.
        public let steps: [String]
        /// An example for this kind of site. A general topic has none.
        public let example: Example?

        /// The steps and the example as plain text.
        public var text: String {
            let steps = steps.enumerated().map { "\($0.offset + 1). \($0.element)" }
            let example = example.map { ["Example, \($0.title):"] + $0.lines.map { "- \($0)" } } ?? []
            return ([title] + steps + example).joined(separator: "\n")
        }
    }

    /// What the owner can write there.
    public struct Example: Sendable, Equatable, Decodable {
        /// The name of the page, the list or the event.
        public let title: String
        /// Its lines.
        public let lines: [String]
    }

    /// The topics. The ones for this kind of site come first.
    public let topics: [Topic]

    // MARK: - Files

    /// The help book in the app. `nil` in a tool that has none, such as a test.
    public static func book(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "Anglesite", withExtension: "help")
    }

    /// Reads the topics for a site.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory, whose `.site-config` has the kind.
    ///   - book: The help book, `Anglesite.help`.
    /// - Returns: The topics for the site's kind, or the general ones when it has none that the book knows.
    /// - Throws: The read error when the book has no topics.
    public static func load(forSiteAt sourceDirectory: URL, book: URL) throws -> SiteHelpTopics {
        let folder = book.appendingPathComponent("Contents/Resources/en.lproj/topics", isDirectory: true)
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)) ?? ""
        // The kind comes from a file that the owner can edit, so only a plain id may become a file name.
        if let kind = SiteConfigFile.value(forKey: StarterPages.kindKey, in: config),
           kind.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
           let data = try? Data(contentsOf: folder.appendingPathComponent("\(kind).json")) {
            return try JSONDecoder().decode(Self.self, from: data)
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: folder.appendingPathComponent("general.json")))
    }

    // MARK: - Answers

    /// The topic that fits a question best. `nil` when no topic is about it.
    ///
    /// A wrong answer is worse than none, because the owner follows the steps. So a word that many
    /// questions have, such as "page", counts only as a part of one of a topic's phrases ("add page").
    public func topic(for question: String) -> Topic? {
        let said = Set(Self.words(in: question))
        guard said.isDisjoint(with: Self.wordsWithNoTopic) else { return nil }
        let asked = said.subtracting(Self.commonWords)
        var best: (topic: Topic, score: Int)?
        for topic in topics {
            let keywords = topic.words.map { Set(Self.words(in: $0)) }
            let names = Set(Self.words(in: topic.title)).union(keywords.filter { $0.count == 1 }.joined())
            let example = Set(Self.words(in: topic.example?.title ?? "")).subtracting(names)
            let phrases = keywords.count { $0.count > 1 && $0.isSubset(of: said) }
            let score = 3 * (phrases + asked.intersection(names).count) + 2 * asked.intersection(example).count
            // Of equal ones the first stays: the topics of this kind of site come before the general ones.
            if score > best?.score ?? 0 { best = (topic, score) }
        }
        return best?.topic
    }

    /// The answer to a question: the best topic, or what the help can answer.
    public func answer(to question: String) -> String {
        if let topic = topic(for: question) { return topic.text }
        return "The help has no steps for that. It has steps for: \(topics.map(\.title).joined(separator: "; ")). "
            + "For other questions, search in the Help menu."
    }

    /// Words that are in questions and titles of all subjects. A topic's single keyword can't be one.
    static let commonWords = Set(words(in: """
        a about add after all also am an and anglesite another answer any anything app are as ask at be before button by \
        can change choose client code come could customer day did different do does each edit else every explain find \
        first for from get give go good guest had has have help how i if in into is it its know let like list look make \
        many me more move my need new next no not of on one open or other our out page part people person place plain please \
        prepare print put read right say see set show sign site so some speak start step take tell text than that the their \
        them then there they thing this three time title to too two up us use user visitor want way we web website well what \
        when where which who why will with word work would write you your
        """))

    /// Words that say that the help has no steps for the question, whatever else it names. The steps to
    /// add something are no answer to "How do I delete a page?".
    static let wordsWithNoTopic = Set(words(in: "delete remove rename undo restore erase hide font navigation domain"))

    /// The words of a text in one form, so that "bookings" and "book" are the same word.
    static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "'s", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { stem(String($0)) }
    }

    /// A word without the ending of a plural or a verb. "news" and "class" have none.
    private static func stem(_ word: String) -> String {
        var word = word
        func drop(_ ending: String, leaving count: Int) {
            if word.hasSuffix(ending), word.count - ending.count >= count { word.removeLast(ending.count) }
        }
        if word == "news" { return word }
        if !word.hasSuffix("ss") { drop("s", leaving: 3) }
        drop("ing", leaving: 3)
        drop("ed", leaving: 3)
        drop("e", leaving: 3)
        if word.hasSuffix("y"), word.count > 3 { word = word.dropLast() + "i" }
        return word
    }
}
