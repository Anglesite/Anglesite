import Foundation

/// A text with its reading in a post: Format ▸ Phrase ▸ Ruby Annotation… in the Markdown editor. Markdown
/// has no mark for it, so the post has the HTML that the page has, which Markdown keeps as it is
/// (https://spec.commonmark.org/0.31.2/#raw-html). This finds the `<ruby>` at the selection, or the text
/// that gets one, and makes the change.
///
/// Markdown reads `**` beside a tag as plain stars when a letter is on its other side, and Japanese has no
/// space there. So the marks for bold and italic text go inside: `<ruby>**東京**<rt>とうきょう</rt></ruby>は`.
///
/// Positions are UTF-16, as in `NSTextView`.
public struct MarkdownRuby: Equatable, Sendable {
    /// What the reader sees of the text, without marks and readings.
    public let text: String
    /// The readings that it has now, each with its part of the text. None for a new one.
    public let readings: [RubyReading]
    /// The parts for a reading over each character.
    public let characters: [String]
    /// The text that the change replaces.
    public let range: NSRange

    /// The marks around each part, such as `**`, from the outside in.
    private let marks: [String]
    /// The marks that end before the new `<ruby>`, because the text before it has them too, and those that
    /// start again after it.
    private var before = ""
    private var after = ""
    /// The parts as they are in the post, when they have other marks in them. Then only the readings change.
    private var written: [String]?
    private var brackets: [[String]?] = []
    /// For when the readings go: the marks that end right before the `<ruby>` and start again in it, and the
    /// same after it, to make one of the two again.
    private var joinsBefore = ""
    private var joinsAfter = ""

    /// `nil` where there is no place for it: no text or more than a line of it, in code, in an address, over
    /// other marks, or at a `<ruby>` of a form that this can't write back.
    public init?(in text: NSString, selection: NSRange, isWholeFile: Bool) {
        guard selection.location != NSNotFound, NSMaxRange(selection) <= text.length else { return nil }
        let place = text.lineRange(for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(selection) <= NSMaxRange(place),
              !MarkdownSlashCommand.isInCodeOrFrontmatter(lineAt: place.location, of: text, isWholeFile: isWholeFile)
        else { return nil }
        let line = text.substring(with: place) as NSString
        let selected = NSRange(location: selection.location - place.location, length: selection.length)
        for match in Self.rubyPattern.matches(in: line as String, range: NSRange(location: 0, length: line.length)) {
            let isInside = selected.location > match.range.location && selected.location < NSMaxRange(match.range)
            guard isInside || NSIntersectionRange(selected, match.range).length > 0 else { continue }
            self.init(existing: match.range, in: line, offset: place.location)
            return
        }
        self.init(new: selected, in: line, offset: place.location)
    }

    // MARK: - A new one

    private init?(new selected: NSRange, in line: NSString, offset: Int) {
        let marks = Marks(line)
        var start = selected.location
        var end = NSMaxRange(selected)
        func isEdge(_ at: Int) -> Bool { marks.isMark(at) || Marks.isSpace(line.character(at: at)) }
        while start < end, isEdge(start) { start += 1 }
        while end > start, isEdge(end - 1) { end -= 1 }
        let core = line.substring(with: NSRange(location: start, length: end - start))
        let beforeCore = line.substring(to: start)
        guard !core.isEmpty, core.rangeOfCharacter(from: Self.special) == nil,
              beforeCore.filter({ $0 == "`" }).count.isMultiple(of: 2),
              // In a tag, in the address of a link, or in the description of a picture.
              beforeCore.range(of: #"(<[A-Za-z/!][^>]*|\]\([^)]*|!\[[^\]]*)$"#, options: .regularExpression) == nil
        else { return nil }

        let open = marks.open(at: start)
        let opened = open.reversed().prefix { mark in
            // Right before the text, with only other marks between.
            (mark.end..<start).allSatisfy(marks.isMark)
        }
        let closed = marks.closed(after: end, open: open)
        let inside = open.suffix(max(opened.count, closed.count))
        self.marks = inside.map(\.text)
        before = inside.dropLast(opened.count).reversed().map(\.text).joined()
        after = inside.dropLast(closed.count).map(\.text).joined()
        let length = { (marks: [Marks.Mark]) in marks.reduce(0) { $0 + $1.text.utf16.count } }
        start -= length(Array(opened))
        end += length(Array(closed))
        range = NSRange(location: offset + start, length: end - start)
        text = core
        readings = []
        characters = Self.characters(of: core)
    }

    // MARK: - One that is there

    private init?(existing found: NSRange, in line: NSString, offset: Int) {
        var written: [String] = []
        var values: [String] = []
        let content = line.substring(with: found) as NSString
        var at = "<ruby>".utf16.count
        while at < content.length - "</ruby>".utf16.count {
            let rest = NSRange(location: at, length: content.length - at)
            guard let match = Self.partPattern.firstMatch(in: content as String, options: .anchored, range: rest) else { return nil }
            func group(_ i: Int) -> String? {
                match.range(at: i).location == NSNotFound ? nil : content.substring(with: match.range(at: i))
            }
            guard let part = group(1), let value = (group(3) ?? group(5)).flatMap(Self.unescaped) else { return nil }
            written.append(part)
            values.append(value)
            brackets.append(group(2).flatMap { open in group(4).map { [open, $0] } })
            at = NSMaxRange(match.range)
        }
        guard !written.isEmpty else { return nil }
        range = NSRange(location: offset + found.location, length: found.length)

        // All the same marks around each part, and none in it.
        let wrapper = written[0].prefix { "*_~".contains($0) }
        let marks = Marks(wrapper + "a" + String(wrapper.reversed()) as NSString).runs(before: wrapper.utf16.count)
        let end = marks.reversed().joined()
        let plain = written.compactMap { part -> String? in
            guard part.hasPrefix(wrapper), part.hasSuffix(end), part.count > wrapper.count * 2 || wrapper.isEmpty else { return nil }
            let core = String(part.dropFirst(wrapper.count).dropLast(wrapper.count))
            return core.rangeOfCharacter(from: Self.special) == nil ? core : nil
        }
        if plain.count == written.count {
            self.marks = marks
            text = plain.joined()
            characters = Self.characters(of: text)
            readings = zip(plain, values).map { RubyReading(text: $0, value: $1) }
            if !marks.isEmpty {
                let around = Marks(line)
                // `***` is bold and italic in one, and the text beside it can have only one of them.
                let outer = (1...marks.count).reversed().map { Array(marks.prefix($0)) }
                    + (marks[0] == "***" ? [["**"], ["*"]] : [])
                if !around.open(at: found.location).contains(where: { $0.end == found.location }) {
                    let before = line.substring(to: found.location)
                    joinsBefore = outer.first { before.hasSuffix($0.reversed().joined()) }?.joined() ?? ""
                }
                if around.closed(after: NSMaxRange(found), open: around.open(at: NSMaxRange(found))).isEmpty {
                    let after = line.substring(from: NSMaxRange(found))
                    joinsAfter = outer.first { after.hasPrefix($0.joined()) }?.joined() ?? ""
                }
            }
        } else {
            self.marks = []
            self.written = written
            let shown = written.map { $0.replacingOccurrences(of: #"<[^>]+>|[*_~`\\]"#, with: "", options: .regularExpression) }
            text = shown.joined()
            characters = shown
            readings = zip(shown, values).map { RubyReading(text: $0, value: $1) }
        }
    }

    // MARK: - The change

    /// One reading over all of the text, or one over each part. `nil` takes the readings off. The result is
    /// `nil` when the parts aren't those of the text.
    public func edit(_ newReadings: [RubyReading]?) -> MarkdownSlashCommand.Edit? {
        let open = marks.joined()
        let close = marks.reversed().joined()
        guard let newReadings, newReadings.contains(where: { !$0.value.isEmpty }) else {
            guard !readings.isEmpty else { return nil }
            var range = range
            var base = written?.joined() ?? open + text + close
            range.location -= joinsBefore.utf16.count
            range.length += joinsBefore.utf16.count + joinsAfter.utf16.count
            base = String(base.dropFirst(joinsBefore.count).dropLast(joinsAfter.count))
            return .init(range: range, replacement: base, caret: range.location + base.utf16.count)
        }
        let parts: [String]
        if newReadings.count == 1 {
            parts = [written?.joined() ?? open + text + close]
        } else if let written {
            guard written.count == newReadings.count else { return nil }
            parts = written
        } else {
            parts = newReadings.map { open + $0.text + close }
        }
        guard newReadings.map(\.text).joined() == text else { return nil }
        let pairs = zip(parts, newReadings).enumerated().map { i, pair in
            let reading = "<rt>\(Self.escaped(pair.1.value))</rt>"
            let brackets = (brackets.count == parts.count ? brackets[i] : brackets.first ?? nil)
            return pair.0 + (brackets.map { "<rp>\($0[0])</rp>\(reading)<rp>\($0[1])</rp>" } ?? reading)
        }
        let ruby = before + "<ruby>" + pairs.joined() + "</ruby>"
        return .init(range: range, replacement: ruby + after, caret: range.location + ruby.utf16.count)
    }

    // MARK: - The text as others read it

    /// `text` with each `<ruby>` as its text and then its reading in brackets, `東京(とうきょう)`, for a place
    /// that shows no HTML. Code stays as it is. The site has the same in `src/lib/ruby.ts`.
    public static func withBrackets(_ text: String) -> String {
        guard text.contains("<ruby") else { return text }
        let whole = text as NSString
        var result = ""
        var end = 0
        for match in codeOrRubyPattern.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            result += whole.substring(with: NSRange(location: end, length: match.range.location - end))
            end = NSMaxRange(match.range)
            let found = whole.substring(with: match.range)
            result += match.range(at: 1).location == NSNotFound ? found : withBrackets(ruby: whole.substring(with: match.range(at: 1)))
        }
        return result + whole.substring(from: end)
    }

    /// `content` is what is in the `<ruby>`. A part with no reading is read as it is written.
    private static func withBrackets(ruby content: String) -> String {
        func plain(_ html: String) -> String {
            html.replacingOccurrences(of: "</?(rb|rtc|rt|rp)\\b[^>]*>", with: "", options: .regularExpression)
        }
        var brackets: [String] = []
        var base = ""
        var reading = ""
        var part = ""
        for match in readingPattern.matches(in: content, range: NSRange(content.startIndex..., in: content)) {
            func group(_ i: Int) -> String? { Range(match.range(at: i), in: content).map { String(content[$0]) } }
            if let bracket = group(1) {
                brackets.append(bracket)
            } else if let own = group(2) {
                let own = plain(own).trimmingCharacters(in: .whitespaces)
                reading += own.isEmpty ? part.trimmingCharacters(in: .whitespaces) : own
                base += part
                part = ""
            } else {
                part += plain(group(0) ?? "")
            }
        }
        base += part
        if !reading.isEmpty { reading += part.trimmingCharacters(in: .whitespaces) }
        guard !reading.isEmpty, reading != base else { return base }
        return base + (brackets.first ?? "(") + reading + (brackets.dropFirst().first ?? ")")
    }

    /// The characters of `text` as the reader counts them. A space goes with the one before it, as in
    /// `charactersOf` of the page editor.
    static func characters(of text: String) -> [String] {
        text.reduce(into: []) { characters, character in
            if characters.isEmpty || !character.isWhitespace {
                characters.append(String(character))
            } else {
                characters[characters.count - 1].append(character)
            }
        }
    }

    // MARK: - Patterns

    private static let rubyPattern = pattern("<ruby>.*?</ruby>")
    private static let codeOrRubyPattern = pattern("(?s)(?:```.*?```|~~~.*?~~~|`[^`\\n]*`)|<ruby\\b[^>]*>(.*?)</ruby>")
    /// A bracket, a reading, or a piece of the text.
    private static let readingPattern = pattern("(?s)<rp\\b[^>]*>([^<]*)</rp>|<rt\\b[^>]*>(.*?)</rt>|<[^>]*>|[^<]+")
    /// A part of the text, and its reading with brackets around it or none: what the sidecar's
    /// `text-run-edit.mjs` takes on a page.
    private static let partPattern = pattern(
        "((?:(?!</?(?:ruby|rt|rp|rb|rtc)\\b).)+?)(?:<rp>([^<>]*)</rp><rt>([^<>]*)</rt><rp>([^<>]*)</rp>|<rt>([^<>]*)</rt>)")
    /// What Markdown or HTML can read as a mark.
    private static let special = CharacterSet(charactersIn: "*_~`[]<>\\|\n")

    private static func pattern(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern) } catch { preconditionFailure("\(pattern): \(error)") }
    }

    /// A reading as text in the post: a star in it is a star.
    private static func escaped(_ reading: String) -> String {
        reading.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: #"([\\`*_~\[\]|])"#, with: #"\\$1"#, options: .regularExpression)
    }

    /// `nil` for a character reference that isn't one of those, which would come back as other text.
    private static func unescaped(_ reading: String) -> String? {
        let text = reading.replacingOccurrences(of: #"\\([!-/:-@\[-`{-~])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        guard text.replacingOccurrences(of: "&amp;", with: "")
            .range(of: "&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);", options: .regularExpression) == nil else { return nil }
        return text.replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// The `*`, `_` and `~` of one line that start or end a bold, italic or struck-through text.
private struct Marks {
    struct Mark: Equatable {
        var text: String
        var end: Int
    }

    private let line: [UInt16]
    private var found: [Mark] = []
    private static let stars = Set("*_~".utf16)
    private static let underscore = UInt16(UInt8(ascii: "_"))
    private static let backslash = UInt16(UInt8(ascii: "\\"))
    private static let backtick = UInt16(UInt8(ascii: "`"))
    private static let punctuation = CharacterSet.punctuationCharacters.union(.symbols)

    static func isSpace(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
    }

    /// Pairs the marks by the rules of https://spec.commonmark.org/0.31.2/#emphasis-and-strong-emphasis. One
    /// with no other half, such as the star in `2*3`, is text.
    init(_ text: NSString) {
        line = Array((text as String).utf16)
        var started: [Int] = []
        var i = 0
        var isCode = false
        while i < line.count {
            if line[i] == Self.backslash { i += 2; continue }
            if line[i] == Self.backtick { isCode.toggle() }
            guard !isCode, Self.stars.contains(line[i]) else { i += 1; continue }
            let start = i
            while i < line.count, line[i] == line[start] { i += 1 }
            let (canStart, canEnd) = canStartOrEnd(start..<i)
            var at = start
            while canEnd, at < i, let last = started.last {
                let mark = found[last]
                let length = mark.text.utf16.count
                guard line[mark.end - 1] == line[start],
                      !canStart || (length + i - start) % 3 != 0 || (length % 3 == 0 && (i - start) % 3 == 0) else { break }
                if length > i - at { // `***東京**都*`: the inner two end here
                    found[last] = self.mark(mark.end - length..<mark.end - (i - at))
                    found.insert(self.mark(mark.end - (i - at)..<mark.end), at: last + 1)
                } else {
                    started.removeLast()
                }
                let end = min(i, at + length)
                found.append(self.mark(at..<end))
                at = end
            }
            if canStart, at < i {
                started.append(found.count)
                found.append(mark(at..<i))
            }
        }
        for index in started.reversed() { found.remove(at: index) }
    }

    private func mark(_ range: Range<Int>) -> Mark {
        Mark(text: String(decoding: line[range], as: UTF16.self), end: range.upperBound)
    }

    /// A mark right beside another one counts as if it were not there, as in micromark, which reads the
    /// posts of a site: `**_東京_**です` is bold.
    private func canStartOrEnd(_ run: Range<Int>) -> (Bool, Bool) {
        enum Kind { case letter, space, punctuation, mark }
        func kind(_ at: Int) -> Kind {
            guard line.indices.contains(at), !Self.isSpace(line[at]) else { return .space }
            if Self.stars.contains(line[at]) { return .mark }
            return Unicode.Scalar(line[at]).map(Self.punctuation.contains) ?? false ? .punctuation : .letter
        }
        let before = kind(run.lowerBound - 1)
        let after = kind(run.upperBound)
        let canStart = after == .letter || after == .mark || after == .punctuation && before != .letter
        let canEnd = before == .letter || before == .mark || before == .punctuation && after != .letter
        guard line[run.lowerBound] == Self.underscore else { return (canStart, canEnd) }
        return (canStart && (before != .letter || !canEnd), canEnd && (after != .letter || !canStart))
    }

    func runs(before position: Int) -> [String] { found.filter { $0.end <= position }.map(\.text) }

    func isMark(_ at: Int) -> Bool { Self.stars.contains(line[at]) }

    /// The marks that started before `position` and didn't end there, from the outside in.
    func open(at position: Int) -> [Mark] {
        found.prefix { $0.end <= position }.reduce(into: []) { open, mark in
            if open.last?.text == mark.text { open.removeLast() } else { open.append(mark) }
        }
    }

    /// Those of `open` that end right after `position`, from the inside out.
    func closed(after position: Int, open: [Mark]) -> [Mark] {
        var closed: [Mark] = []
        var at = position
        for mark in found where mark.end > position {
            guard mark.end - mark.text.utf16.count == at, closed.count < open.count,
                  open[open.count - 1 - closed.count].text == mark.text else { break }
            closed.append(mark)
            at = mark.end
        }
        return closed
    }
}
