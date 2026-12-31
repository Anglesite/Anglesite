import Foundation

/// Words of a short text, made comparable: without case, accents and a plural ending.
enum PlainWords {
    /// The words of `text`.
    static func words(in text: String) -> [String] {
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

    /// Where `phrase` starts in `text` as whole words, in the same order.
    static func index(of phrase: [String], in text: [String]) -> Int? {
        guard !phrase.isEmpty, phrase.count <= text.count else { return nil }
        return (0...(text.count - phrase.count)).first { text[$0..<($0 + phrase.count)].elementsEqual(phrase) }
    }
}
