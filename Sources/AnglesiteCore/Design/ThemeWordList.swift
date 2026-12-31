import Foundation

/// The words that owners use for looks, colors and pages, from the template's
/// `integrations/theme-words.json`.
///
/// A described theme takes colors only from here, so neither the owner's words nor a model can put
/// a value of their own into a stylesheet.
public struct ThemeWordList: Sendable {
    /// What owners may call a theme's look.
    public struct Look: Sendable, Decodable {
        /// The ``Theme/id``.
        public let id: String
        /// The letter style, for example `serif`. For the model, because it can't be measured.
        public let letters: String
        /// The shape of its forms.
        public let shape: LogoLook.Shape
        /// The weight of its forms.
        public let weight: LogoLook.Weight
        /// The kinds of colors that suit it, best first.
        public let palettes: [LogoLook.Palette]
        /// The words, in English.
        public let words: [String]
    }

    /// A color with a name.
    public struct NamedColor: Sendable, Decodable {
        /// The name, for example `wine red`.
        public let name: String
        /// The value, as `#rrggbb`.
        public let hex: String
        /// Other names for it, for example `burgundy`.
        public var names: [String]?
        /// Things that have it, for example `red velvet`. They say something about a look too.
        public let words: [String]

        var phrases: [String] { [name] + (names ?? []) + words }
    }

    /// The ground of a page, for light mode and for dark mode.
    public struct Page: Sendable, Decodable {
        /// The name, for example `cream and espresso`.
        public let name: String
        /// The page in light mode, as `#rrggbb`.
        public let paper: String
        /// The page in dark mode, as `#rrggbb`.
        public let night: String
        /// Colors that ask for it, for example `cream`.
        public var names: [String]?
        /// Other words that ask for it. They say something about a look too.
        public let words: [String]

        var phrases: [String] { (names ?? []) + words }
    }

    /// The looks, one for each theme that a description can give.
    public let looks: [Look]
    /// The colors for links, buttons and accents.
    public let colors: [NamedColor]
    /// The grounds of a page.
    public let pages: [Page]

    /// Creates a list.
    public init(looks: [Look], colors: [NamedColor], pages: [Page]) {
        self.looks = looks
        self.colors = colors
        self.pages = pages
    }

    private struct File: Decodable {
        let themes: [Look]
        let colors: [NamedColor]
        let pages: [Page]
    }

    /// Reads the list from the template.
    public static func load(templateDirectory: URL) throws -> ThemeWordList {
        let url = templateDirectory.appendingPathComponent("integrations/theme-words.json")
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        return ThemeWordList(looks: file.themes, colors: file.colors, pages: file.pages)
    }

    // MARK: - Search

    /// The ids of the themes whose look `text` describes, best first.
    func looks(in text: String) -> [String] {
        let said = PlainWords.words(in: text)
        var found: [(id: String, score: Int)] = []
        for look in looks {
            let phrases = look.words.map { PlainWords.words(in: $0) }
            let score = phrases.filter { PlainWords.index(of: $0, in: said) != nil }.reduce(0) { $0 + $1.count }
            // After the ones with the same score, so the list's own order decides between them.
            if score > 0 { found.insert((look.id, score), at: found.firstIndex { $0.score < score } ?? found.endIndex) }
        }
        return found.map(\.id)
    }

    /// The ids of all the themes, the ones closest to `logo` first.
    func looks(for logo: LogoLook) -> [String] {
        let scored = looks.enumerated().map { offset, look in
            var score = look.weight == logo.weight ? 1.0 : 0
            for (rank, palette) in look.palettes.enumerated() where logo.palettes.contains(palette) {
                score += rank == 0 ? 3 : 1.5
            }
            if look.shape == logo.shape {
                score += 2
            } else if look.shape != .mixed, logo.shape != .mixed {
                score -= 1.5
            }
            return (id: look.id, score: score, offset: offset)
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }.map(\.id)
    }

    /// The colors that `text` names, in the order of the text.
    func colors(in text: String) -> [NamedColor] {
        Self.named(in: text, from: colors, phrases: \.phrases)
    }

    /// The grounds of a page that `text` names, in the order of the text.
    func pages(in text: String) -> [Page] {
        Self.named(in: text, from: pages, phrases: \.phrases)
    }

    /// Whether `text` names colors and says nothing about a look, such as "make it navy and gold".
    func namesOnlyColors(_ text: String) -> Bool {
        var said = PlainWords.words(in: text)
        let names = colors.flatMap { [$0.name] + ($0.names ?? []) } + pages.flatMap { $0.names ?? [] }
        var isNamed = false
        for name in names.map({ PlainWords.words(in: $0) }).sorted(by: { $0.count > $1.count }) {
            while let start = PlainWords.index(of: name, in: said) {
                isNamed = true
                // Not removed, so that the words around it don't become a phrase.
                for index in name.indices { said[start + index] = "" }
            }
        }
        return isNamed && said.allSatisfy { $0.isEmpty || Self.wordsWithoutLook.contains($0) }
    }

    /// Whether `text` has only words such as "use the theme, please", or none.
    func saysNothing(_ text: String) -> Bool {
        PlainWords.words(in: text).allSatisfy(Self.wordsWithoutLook.contains)
    }

    /// Words that say nothing about a look when they are next to a color or to a theme's name. The letters
    /// are what an apostrophe leaves of "I'd" and "site's".
    private static let wordsWithoutLook = Set(PlainWords.words(in: """
        a an the and or but with in on of to for from into as at by so than my our your me us we i you it its them they \
        he she is be are was were am this that these those there here all every whole entire some any only just also \
        too both one other another new different same current own main primary secondary first second \
        make turn paint use give have has had want need would should could can may might must will shall let like love \
        prefer please thanks thank hi hey hello ok okay yes now again instead maybe perhaps kindly \
        change changed changing switch set go put get apply pick choose select try add update replace redo keep show see \
        do does did help mostly mainly lots lot much more most less very really quite rather bit little touch something \
        anything everything thing kind sort type site website page web homepage blog business company shop store \
        theme design look style feel scheme palette version color colour colored coloured shade tone hue tint accent \
        link button heading headline title menu header footer background text light lighter dark darker bright \
        brighter pale deep s d m t ll re ve
        """))

    /// Longer phrases win, so "red velvet" is wine red and not also red.
    private static func named<Item>(in text: String, from items: [Item], phrases: (Item) -> [String]) -> [Item] {
        var said = PlainWords.words(in: text)
        var found: [(position: Int, item: Int)] = []
        let all = items.enumerated().flatMap { offset, item in
            phrases(item).map { (item: offset, words: PlainWords.words(in: $0)) }
        }
        for phrase in all.sorted(by: { $0.words.count > $1.words.count }) {
            while let start = PlainWords.index(of: phrase.words, in: said) {
                found.append((start, phrase.item))
                for index in phrase.words.indices { said[start + index] = "" }
            }
        }
        var seen = Set<Int>()
        return found.sorted { $0.position < $1.position }.filter { seen.insert($0.item).inserted }.map { items[$0.item] }
    }
}
