import Foundation

/// A captions file for a video, in the [WebVTT](https://www.w3.org/TR/webvtt1/) format that every
/// browser reads.
///
/// A file from another app keeps all that the owner doesn't change, byte for byte and in its place:
/// notes, styles, positions, and the cues with the same words as before.
public struct WebVTT: Equatable, Sendable {
    /// Words that show for a part of the video.
    public struct Cue: Equatable, Sendable {
        /// Seconds from the start of the video.
        public var start: TimeInterval
        public var end: TimeInterval
        /// The words as a person reads them, with no markup.
        public var text: String
        /// What the cue is in the file it came from. `nil` for a new one.
        fileprivate let source: Source?

        public init(start: TimeInterval, end: TimeInterval, text: String) {
            (self.start, self.end, self.text, source) = (start, end, text, nil)
        }

        fileprivate init(source: Source) {
            (start, end, text, self.source) = (source.start, source.end, source.text, source)
        }
    }

    /// A cue as the file has it.
    fileprivate struct Source: Equatable, Sendable {
        var start: TimeInterval
        var end: TimeInterval
        var text: String
        var block: Block
        /// The line before the times.
        var identifier: String?
        /// Where the cue stands on the video, such as `line:0 align:start`.
        var settings: String
        /// Who says each line, as the file writes it: `<v Ana>`. Empty for a line that doesn't say.
        var voices: [String]
    }

    /// Lines with no blank line between them.
    fileprivate struct Block: Equatable, Sendable {
        var text: String
        /// Its place in the file.
        var index: Int
        /// The line breaks after it. Two make a blank line.
        var breaks: Int

        /// A cue that starts with its times can follow the lines above it with no blank line.
        var startsWithTimes: Bool { text.prefix { $0 != "\n" }.contains(WebVTT.arrow) }
    }

    public var cues: [Cue]
    private var header = Block(text: "WEBVTT", index: -1, breaks: 2)
    /// The notes, styles and regions, and what no browser reads.
    private var others: [Block] = []
    private var lineBreak = "\n"
    private var byteOrderMark = ""
    private var breaksAtEnd = 1

    public init(cues: [Cue] = []) {
        self.cues = cues
    }

    /// Reads a captions file.
    ///
    /// - Returns: `nil` when `text` isn't a WebVTT file.
    public init?(_ text: String) {
        cues = []
        if text.contains("\r\n") { lineBreak = "\r\n" }
        var text = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") {
            byteOrderMark = "\u{FEFF}"
            text.removeFirst()
        }
        guard text.hasPrefix("WEBVTT"), text.dropFirst(6).first.map({ " \t\n".contains($0) }) ?? true else { return nil }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [Block] = []
        var next = 0
        while next < lines.count {
            let first = next
            var hasTimes = false
            next += 1
            if first > 0, lines[first].contains(Self.arrow) { hasTimes = true }
            while next < lines.count, !lines[next].isEmpty {
                if lines[next].contains(Self.arrow) {
                    // Times start a new cue, also with no blank line before them. Only the second line of a
                    // block can have the times of the same cue, after its identifier.
                    guard first > 0, next == first + 1, !hasTimes else { break }
                    hasTimes = true
                }
                next += 1
            }
            let last = next - 1
            while next < lines.count, lines[next].isEmpty { next += 1 }
            let end = min(next, lines.count - 1)
            blocks.append(Block(text: lines[first...last].joined(separator: "\n"), index: blocks.count, breaks: end - last))
        }
        if let last = blocks.indices.last {
            breaksAtEnd = blocks[last].breaks
            blocks[last].breaks = 2
        }
        header = blocks.removeFirst()
        for block in blocks {
            if let source = Self.source(block) { cues.append(Cue(source: source)) } else { others.append(block) }
        }
    }

    /// The text of the file. Cues with no words are left out.
    public var fileText: String {
        var written = [header]
        var waiting = others[...]
        func write(othersBefore index: Int) {
            while let other = waiting.first, other.index < index { written.append(waiting.removeFirst()) }
        }
        // Styles are valid only before the first cue, also before one that the owner adds at the start.
        write(othersBefore: cues.compactMap { $0.source?.block.index }.min() ?? .max)
        for cue in cues {
            guard let block = Self.block(for: cue) else { continue }
            if let index = cue.source?.block.index { write(othersBefore: index) }
            written.append(block)
        }
        write(othersBefore: .max)

        var text = ""
        for (block, following) in zip(written, written.dropFirst().map(Optional.init) + [nil]) {
            let breaks = following.map { $0.startsWithTimes ? max(block.breaks, 1) : max(block.breaks, 2) } ?? breaksAtEnd
            text += block.text + String(repeating: "\n", count: breaks)
        }
        return byteOrderMark + (lineBreak == "\n" ? text : text.replacing("\n", with: lineBreak))
    }

    // MARK: - Times

    fileprivate static let arrow = "-->"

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

    private static func source(_ block: Block) -> Source? {
        let lines = block.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // The line before the times is the cue's identifier.
        guard let line = lines.prefix(2).firstIndex(where: { $0.contains(arrow) }), let range = lines[line].range(of: arrow)
        else { return nil }
        let after = lines[line][range.upperBound...].split(maxSplits: 1) { $0 == " " || $0 == "\t" }
        guard let start = seconds(from: lines[line][..<range.lowerBound].trimmingCharacters(in: .whitespaces)),
              let end = after.first.flatMap({ seconds(from: $0) })
        else { return nil }
        let markup = lines[(line + 1)...]
        return Source(
            start: start, end: end, text: words(in: markup.joined(separator: "\n")), block: block,
            identifier: line == 0 ? nil : lines[0],
            settings: after.count > 1 ? after[1].trimmingCharacters(in: .whitespaces) : "",
            voices: markup.map { $0.prefixMatch(of: /<v[. \t][^>]*>/).map { String($0.output) } ?? "" })
    }

    /// The cue for the file: as it was if it is the same, else with the new words. `nil` with no words.
    private static func block(for cue: Cue) -> Block? {
        let source = cue.source
        if let source, (source.start, source.end, source.text) == (cue.start, cue.end, cue.text) { return source.block }
        // A blank line would end the cue.
        let lines = cue.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let words = lines.enumerated().map { index, line in
            (source?.voices.dropFirst(index).first ?? "")
                + line.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
        }
        let times = [timestamp(cue.start), arrow, timestamp(max(cue.end, cue.start + 0.001)), source?.settings ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        return Block(
            text: ([source?.identifier, times].compactMap { $0 } + words).joined(separator: "\n"),
            index: source?.block.index ?? .max, breaks: source?.block.breaks ?? 2)
    }

    private static func words(in markup: String) -> String {
        markup.replacing(/<[^>]*>/, with: "")
            .replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&nbsp;", with: "\u{A0}")
            .replacing("&lrm;", with: "\u{200E}").replacing("&rlm;", with: "\u{200F}").replacing("&amp;", with: "&")
    }
}
