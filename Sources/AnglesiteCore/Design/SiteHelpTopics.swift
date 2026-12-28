import Foundation

/// The steps for common tasks, with examples for one kind of site. It is the text of the help book,
/// for the chat and Siri.
///
/// `scripts/build-industry-help.py` writes one file for each kind into the book, next to the pages.
public struct SiteHelpTopics: Sendable, Decodable {
    /// How to do one thing in the app.
    public struct Topic: Sendable, Equatable, Decodable {
        /// What the owner gets done, such as "Show your products and prices".
        public let title: String
        /// Other words for it that an owner uses.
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

    /// The topic that fits a question best. `nil` when no word of it is about a topic.
    public func topic(for question: String) -> Topic? {
        let asked = Self.words(in: question).filter { !Self.stopWords.contains($0) }
        var best: (topic: Topic, score: Int)?
        for topic in topics {
            let names = Self.words(in: topic.title) + topic.words.flatMap(Self.words(in:))
            let example = Self.words(in: topic.example?.title ?? "")
            let score = asked.reduce(0) { score, word in
                if names.contains(where: { Self.isSame($0, word) }) { return score + 3 }
                return example.contains(where: { Self.isSame($0, word) }) ? score + 2 : score
            }
            // Of equal ones the first stays: the topics of this kind of site come before the general ones.
            if score >= 2, score > best?.score ?? 0 { best = (topic, score) }
        }
        return best?.topic
    }

    /// The answer to a question: the best topic, or what the help can answer.
    public func answer(to question: String) -> String {
        if let topic = topic(for: question) { return topic.text }
        return "The help has no steps for that. It has steps for: \(topics.map(\.title).joined(separator: "; ")). "
            + "For other questions, search in the Help menu."
    }

    /// Words that fit every question or topic.
    private static let stopWords = Set(words(in: """
        a an and anglesite are at button can change customer do does for from get give guest how i in is it make me \
        my new of on one or our people please put say show site so steps that the them this to up use visitor \
        want website what when where which who will with you your add
        """))

    private static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") ? String($0.dropLast()) : String($0) }
    }

    /// Whether two words are forms of one word: "book" and "booking", "photo" and "photograph".
    private static func isSame(_ one: String, _ other: String) -> Bool {
        one == other || (min(one.count, other.count) >= 4 && (one.hasPrefix(other) || other.hasPrefix(one)))
    }
}
