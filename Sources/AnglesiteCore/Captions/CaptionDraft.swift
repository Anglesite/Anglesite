import Foundation

/// Makes captions from the words that a computer heard in a video.
public enum CaptionDraft {
    /// A word or a phrase, with the spaces around it, and when it is said.
    public struct Word: Equatable, Sendable {
        public var text: String
        /// Seconds from the start of the video.
        public var start: TimeInterval
        public var end: TimeInterval

        public init(text: String, start: TimeInterval, end: TimeInterval) {
            (self.text, self.start, self.end) = (text, start, end)
        }
    }

    /// Two lines on the video. A Chinese, Japanese or Korean character is as wide as two others.
    static let maximumWidth = 84
    /// The longest time that the same words stay.
    static let maximumDuration: TimeInterval = 7
    /// The shortest, when the next words leave room for it.
    static let minimumDuration: TimeInterval = 1.2
    /// A silence that starts new captions.
    static let pause: TimeInterval = 0.9
    /// How full captions are before the end of a sentence starts new ones. So "Hi. I'm Ana." stays together.
    static let fullEnough = 28

    /// Puts `words` in groups that a person has time to read: two lines at most, and a new group after a
    /// sentence or a silence.
    public static func cues(from words: [Word]) -> [WebVTT.Cue] {
        var groups: [[Word]] = []
        var group: [Word] = []
        for word in words.flatMap(parts) {
            if let first = group.first, let last = group.last {
                let isFull = width(of: group) + width(word.text) > maximumWidth || word.end - first.start > maximumDuration
                if word.start - last.end >= pause || (endsSentence(last.text) && width(of: group) >= fullEnough) {
                    groups.append(group)
                    group = []
                } else if isFull {
                    // After a comma reads better than in the middle of a phrase.
                    let comma = group.indices.last { $0 >= group.count / 2 && endsPhrase(group[$0].text) } ?? group.count - 1
                    groups.append(Array(group[...comma]))
                    group = Array(group[(comma + 1)...])
                }
            }
            group.append(word)
        }
        groups.append(group)

        var cues = groups.compactMap { group -> WebVTT.Cue? in
            let text = group.map(\.text).joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard let first = group.first, let last = group.last, !text.isEmpty else { return nil }
            return WebVTT.Cue(start: first.start, end: max(last.end, first.start), text: text)
        }
        for index in cues.indices {
            let limit = index + 1 < cues.count ? cues[index + 1].start : .infinity
            cues[index].end = min(max(cues[index].end, cues[index].start + minimumDuration), max(limit, cues[index].start))
        }
        return cues
    }

    /// The words of a phrase, each with its share of the time. A long text with no spaces is cut in
    /// pieces, because Chinese and Japanese have none.
    private static func parts(of word: Word) -> [Word] {
        var pieces: [String] = []
        for character in word.text {
            if let last = pieces.last, !(character.isWhitespace && last.last?.isWhitespace == false), width(last) < maximumWidth / 2 {
                pieces[pieces.count - 1].append(character)
            } else {
                pieces.append(String(character))
            }
        }
        // The space after the last word is no word of its own, or the last word would end too early.
        if pieces.count > 1, let last = pieces.last, last.allSatisfy(\.isWhitespace) {
            pieces.removeLast()
            pieces[pieces.count - 1] += last
        }
        guard pieces.count > 1 else { return [word] }
        let perCharacter = (word.end - word.start) / Double(word.text.count)
        var start = word.start
        return pieces.map { piece in
            defer { start += perCharacter * Double(piece.count) }
            return Word(text: piece, start: start, end: start + perCharacter * Double(piece.count))
        }
    }

    private static func endsSentence(_ text: String) -> Bool { text.last { !$0.isWhitespace && !"\"”’')".contains($0) }.map { ".?!…。？！؟।".contains($0) } ?? false }
    private static func endsPhrase(_ text: String) -> Bool { text.last { !$0.isWhitespace }.map { ",;:、，；：،".contains($0) } ?? false }

    private static func width(of group: [Word]) -> Int { group.reduce(0) { $0 + width($1.text) } }

    private static func width(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ((0x1100...0x115F).contains($1.value) || (0x2E80...0xD7A3).contains($1.value)
            || (0xF900...0xFAFF).contains($1.value) || (0xFF00...0xFF60).contains($1.value) ? 2 : 1) }
    }
}
