import Foundation

/// A captions file for a video, in the [WebVTT](https://www.w3.org/TR/webvtt1/) format that every
/// browser reads.
///
/// It keeps what it has no fields for: a cue's identifier and position, and the file's notes and
/// styles. So an owner who corrects one word of a file from another app loses nothing.
public struct WebVTT: Equatable, Sendable {
    /// Words that show for a part of the video.
    public struct Cue: Equatable, Sendable {
        /// Seconds from the start of the video.
        public var start: TimeInterval
        public var end: TimeInterval
        /// The words as a person reads them, with no markup.
        public var text: String {
            didSet { if text != oldValue { markup = nil } }
        }
        /// What the file has for `text`, such as `<i>Hello</i> &amp; welcome`. `nil` when the words are new.
        private(set) var markup: String?
        private(set) var identifier: String?
        /// Where the cue stands on the video, such as `line:0 align:start`.
        private(set) var settings: String

        public init(start: TimeInterval, end: TimeInterval, text: String) {
            self.init(start: start, end: end, text: text, markup: nil, identifier: nil, settings: "")
        }

        init(start: TimeInterval, end: TimeInterval, text: String, markup: String?, identifier: String?, settings: String) {
            (self.start, self.end, self.text) = (start, end, text)
            (self.markup, self.identifier, self.settings) = (markup, identifier, settings)
        }
    }

    public var cues: [Cue]
    /// The file's first line after `WEBVTT`, and the lines below it.
    private(set) var header = ""
    /// The blocks that aren't cues: notes, styles and regions. Styles and regions are valid only before
    /// the first cue, so all of them go there.
    private(set) var otherBlocks: [String] = []

    public init(cues: [Cue] = []) {
        self.cues = cues
    }

    /// Reads a captions file.
    ///
    /// - Returns: `nil` when `text` isn't a WebVTT file.
    public init?(_ text: String) {
        var text = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard text.hasPrefix("WEBVTT") else { return nil }
        let rest = text.dropFirst("WEBVTT".count)
        guard rest.first.map({ " \t\n".contains($0) }) ?? true else { return nil }

        var blocks = rest.split(separator: "\n", omittingEmptySubsequences: false)
            .split { $0.isEmpty }
            .map { $0.map(String.init) }
        if let first = rest.first, first != "\n" || !rest.hasPrefix("\n\n"), let block = blocks.first,
           !block.contains(where: { $0.contains(Self.arrow) }) {
            header = (first == "\n" ? "\n" : "") + block.joined(separator: "\n")
            blocks.removeFirst()
        }
        cues = []
        for block in blocks {
            if let cue = Self.cue(from: block) { cues.append(cue) } else { otherBlocks.append(block.joined(separator: "\n")) }
        }
    }

    /// The text of the file. Cues with no words are left out, and the rest are in the order of the video.
    public var fileText: String {
        let written = cues.filter { !Self.lines(of: $0.text).isEmpty }.sorted { $0.start < $1.start }.map { cue in
            let words = cue.markup ?? Self.escaped(Self.lines(of: cue.text).joined(separator: "\n"))
            let timing = [Self.timestamp(cue.start), Self.arrow, Self.timestamp(max(cue.end, cue.start + 0.001)), cue.settings]
                .filter { !$0.isEmpty }.joined(separator: " ")
            return [cue.identifier, timing, words].compactMap { $0 }.joined(separator: "\n")
        }
        return (["WEBVTT" + header] + otherBlocks + written).joined(separator: "\n\n") + "\n"
    }

    // MARK: - Times

    private static let arrow = "-->"

    /// `3725.5` is `01:02:05.500`.
    static func timestamp(_ seconds: TimeInterval) -> String {
        let all = Int((max(seconds, 0) * 1000).rounded())
        func pad(_ number: Int, _ width: Int) -> String {
            let digits = String(number)
            return String(repeating: "0", count: max(width - digits.count, 0)) + digits
        }
        return "\(pad(all / 3_600_000, 2)):\(pad(all / 60_000 % 60, 2)):\(pad(all / 1000 % 60, 2)).\(pad(all % 1000, 3))"
    }

    /// Reads `01:02:05.500`, and `02:05.500` with no hours.
    static func seconds(from timestamp: some StringProtocol) -> TimeInterval? {
        guard let match = String(timestamp).wholeMatch(of: /(?:(\d{2,}):)?([0-5]\d):([0-5]\d)\.(\d{3})/),
              let minutes = Double(match.2), let seconds = Double(match.3), let thousandths = Double(match.4)
        else { return nil }
        return (match.1.flatMap { Double($0) } ?? 0) * 3600 + minutes * 60 + seconds + thousandths / 1000
    }

    // MARK: - Cues

    private static func cue(from block: [String]) -> Cue? {
        // The line before the times is the cue's identifier.
        guard let line = block.prefix(2).firstIndex(where: { $0.contains(arrow) }), let range = block[line].range(of: arrow)
        else { return nil }
        let after = block[line][range.upperBound...].split(maxSplits: 1) { $0 == " " || $0 == "\t" }
        guard let start = seconds(from: block[line][..<range.lowerBound].trimmingCharacters(in: .whitespaces)),
              let end = after.first.flatMap({ seconds(from: $0) })
        else { return nil }
        let markup = block[(line + 1)...].joined(separator: "\n")
        return Cue(
            start: start, end: end, text: words(in: markup), markup: markup, identifier: line == 0 ? nil : block[0],
            settings: after.count > 1 ? after[1].trimmingCharacters(in: .whitespaces) : "")
    }

    /// A blank line ends a cue, so the words can't have one.
    private static func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }

    private static func words(in markup: String) -> String {
        markup.replacing(/<[^>]*>/, with: "")
            .replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&nbsp;", with: "\u{A0}")
            .replacing("&lrm;", with: "\u{200E}").replacing("&rlm;", with: "\u{200F}").replacing("&amp;", with: "&")
    }
}
