import Foundation

extension SiteKindCatalog {
    /// The kinds for a search field, where `text` can stop in the middle of a word, best first.
    ///
    /// The kinds whose name has words that begin with the typed ones come first: "law" is a law office,
    /// and "nail" a nail salon. Then come the results of ``search(_:)``, which wants whole words, and
    /// the kinds with another name, or a phrase of the word file, that has words beginning like that.
    public func kinds(typing text: String) -> [SiteKind] {
        let typed = Self.typedWords(text)
        guard !typed.isEmpty else { return [] }
        let named = kinds.compactMap { kind in
            Self.closeness(of: Self.typedWords(kind.name), to: typed).map { (kind: kind, closeness: $0) }
        }
        let byName = (0...Self.farthest).flatMap { closeness in
            named.filter { $0.closeness == closeness }.map(\.kind)
        }
        let byOtherName = kinds.filter { kind in
            kind.also.contains { Self.closeness(of: Self.typedWords($0), to: typed) != nil }
        }
        let byPhrase = phrases.filter { Self.closeness(of: $0.words, to: typed) != nil }
            .flatMap(\.kinds).map { kinds[$0] }
        var seen: Set<String> = []
        return (byName + search(text).map(\.kind) + byOtherName + byPhrase).filter { seen.insert($0.id).inserted }
    }

    /// Whether each typed word begins a word of one kind's name, as "nail" does. Then the owner looks
    /// for that name, and there is nothing to interpret.
    func isName(typing text: String) -> Bool {
        let typed = Self.typedWords(text)
        return !typed.isEmpty && kinds.contains { Self.closeness(of: Self.typedWords($0.name), to: typed) != nil }
    }

    /// The words of `text` without case and accents. A plural keeps its ending: the text may be half a word.
    private static func typedWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// The largest value of ``closeness(of:to:)``.
    private static let farthest = 4

    /// How far `name` is from the typed words: 0 for the name itself, more for a name that begins with
    /// them, and most for one that has them somewhere. `nil` when a typed word begins no word of it.
    private static func closeness(of name: [String], to typed: [String]) -> Int? {
        if name == typed { return 0 }
        guard typed.allSatisfy({ word in name.contains { $0.hasPrefix(word) } }) else { return nil }
        if name.starts(with: typed) { return 1 }
        if name.starts(with: typed, by: { $0.hasPrefix($1) }) { return 2 }
        return typed.allSatisfy(name.contains) ? 3 : farthest
    }
}
