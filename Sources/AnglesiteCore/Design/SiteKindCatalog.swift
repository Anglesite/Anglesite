import Foundation

/// One kind of site that an owner can start with, such as a plumber or a food truck.
public struct SiteKind: Sendable, Codable, Identifiable, Hashable {
    /// The stable id, for example `food-truck`.
    public let id: String
    /// The name that the owner sees.
    public let name: String
    /// The ``SiteKindCatalog/Starter`` that this kind belongs to.
    public let starter: String
    /// Other names for the same kind.
    public let also: [String]

    /// Creates a kind.
    public init(id: String, name: String, starter: String, also: [String] = []) {
        self.id = id
        self.name = name
        self.starter = starter
        self.also = also
    }
}

/// The kinds of site, and the word search that finds the closest ones from an owner's own words.
///
/// The search needs no network, no account and no Apple Intelligence. ``SiteKindFinder`` adds the
/// on-device model on top of it.
public struct SiteKindCatalog: Sendable {
    /// A group of kinds that share one set of starter pages.
    public struct Starter: Sendable, Codable, Identifiable, Hashable {
        /// The stable id, for example `food`.
        public let id: String
        /// The name that the owner sees.
        public let name: String

        /// Creates a starter.
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// Trades and phrases that no kind has as a name, with the kinds whose pages fit them.
    public struct WordEntry: Sendable, Codable, Hashable {
        /// Phrases that mean the same trade.
        public let words: [String]
        /// The ids of the kinds that fit, best first.
        public let kinds: [String]

        /// Creates an entry.
        public init(words: [String], kinds: [String]) {
            self.words = words
            self.kinds = kinds
        }
    }

    /// A kind that the word search found.
    public struct Match: Sendable, Equatable {
        /// The kind.
        public let kind: SiteKind
        /// How well it fits. Only the order has a meaning.
        public let score: Double
        /// Whether the owner's words say this kind and nothing else, as "my bakery" does.
        public let isWholeName: Bool
    }

    /// The starters, in the order that the owner sees.
    public let starters: [Starter]
    /// The kinds, in the order that the owner sees.
    public let kinds: [SiteKind]

    /// The words of each name, stop words included: without them "Home care" is only "care".
    private let nameWords: [[String]]
    private let alsoWords: [[[String]]]
    private let phrases: [(words: [String], kinds: [Int])]

    /// Creates a catalog. An entry's unknown kind id is ignored, so a newer word file still works.
    public init(starters: [Starter], kinds: [SiteKind], entries: [WordEntry]) {
        self.starters = starters
        self.kinds = kinds
        nameWords = kinds.map { Self.words(in: $0.name) }
        alsoWords = kinds.map { $0.also.map { Self.meaningful(Self.words(in: $0)) }.filter { !$0.isEmpty } }
        let index = Dictionary(kinds.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        phrases = entries.flatMap { entry in
            let targets = entry.kinds.compactMap { index[$0] }
            return entry.words.map { (words: Self.words(in: $0), kinds: targets) }
        }
    }

    private struct KindsFile: Decodable {
        let starters: [Starter]
        let kinds: [SiteKind]
    }

    private struct WordsFile: Decodable {
        let entries: [WordEntry]
    }

    /// Reads the catalog from the template's `integrations/site-kinds/` folder.
    public static func load(templateDirectory: URL) throws -> SiteKindCatalog {
        let folder = templateDirectory.appendingPathComponent("integrations/site-kinds", isDirectory: true)
        func read<File: Decodable>(_ name: String) throws -> File {
            try JSONDecoder().decode(File.self, from: Data(contentsOf: folder.appendingPathComponent(name)))
        }
        let kinds: KindsFile = try read("kinds.json")
        let words: WordsFile = try read("words.json")
        return SiteKindCatalog(starters: kinds.starters, kinds: kinds.kinds, entries: words.entries)
    }

    // MARK: - Search

    /// The kinds closest to `text`, best first. Empty when no word fits.
    ///
    /// A kind comes first when `text` is its name. Next is a phrase from the word file, because it was
    /// chosen by hand for that trade. Then come a kind's name inside a longer text, one of its other
    /// names, and a part of either.
    public func search(_ text: String) -> [Match] {
        let all = Self.words(in: text)
        let meaningful = Self.meaningful(all)
        guard !meaningful.isEmpty else { return [] }
        let asked = Set(meaningful), said = Set(all)
        var scores = [Double](repeating: 0, count: kinds.count)

        for phrase in phrases where Self.contains(all, phrase.words) {
            for (rank, kind) in phrase.kinds.enumerated() {
                scores[kind] = max(scores[kind], 7 + Double(phrase.words.count) - Double(rank) * 1.5)
            }
        }
        for index in kinds.indices {
            let name = nameWords[index]
            let hits = name.filter(asked.contains).count
            if hits > 0, name.allSatisfy(said.contains) {
                let isWholeName = asked.isSubset(of: name)
                scores[index] = isWholeName ? Self.wholeNameScore : max(scores[index], 8)
            } else if hits > 0 {
                scores[index] = max(scores[index], 3.2 * Double(hits) / Double(min(name.count, 2)))
            }
            for other in alsoWords[index] {
                let hits = other.filter(asked.contains).count
                if hits == other.count {
                    scores[index] = max(scores[index], 5.2 + 0.4 * Double(hits))
                } else if hits > 0 {
                    scores[index] = max(scores[index], 2)
                }
            }
        }
        return scores.enumerated()
            .filter { $0.element >= Self.minimumScore }
            .sorted { $0.element != $1.element ? $0.element > $1.element : $0.offset < $1.offset }
            .map { Match(kind: kinds[$0.offset], score: $0.element, isWholeName: $0.element == Self.wholeNameScore) }
    }

    /// More than any phrase can have, so a kind comes first for its own name.
    private static let wholeNameScore = 100.0
    /// Below this, only a small part of a name fits, such as "shop" for a coffee shop.
    private static let minimumScore = 2.0

    /// Words that owners put around the thing that they do.
    private static let stopWords = Set(words(in: """
        a am an and are as at be business by company do for from have home i im in is it local m make \
        me mobile my near of on or our own owner page people place run runs s sell service site small that \
        the they to us we website who with work you your
        """))

    /// The words of `text` without case, accents and a plural ending.
    private static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { singular(String($0)) }
    }

    /// A rough singular, the same for both sides of a comparison: "movie" and "movies" both become "movy".
    private static func singular(_ word: String) -> String {
        guard word.count > 3, word != "news" else { return word }
        var result = word
        if ["ches", "shes", "sses", "xes"].contains(where: word.hasSuffix) {
            result.removeLast(2)
        } else if word.hasSuffix("s"), !word.hasSuffix("ss") {
            result.removeLast()
        }
        return result.count > 3 && result.hasSuffix("ie") ? result.dropLast(2) + "y" : result
    }

    private static func meaningful(_ words: [String]) -> [String] {
        words.filter { !stopWords.contains($0) }
    }

    /// Whether `phrase` is in `text` as whole words, in the same order.
    private static func contains(_ text: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, phrase.count <= text.count else { return false }
        return (0...(text.count - phrase.count)).contains { text[$0..<($0 + phrase.count)].elementsEqual(phrase) }
    }
}
