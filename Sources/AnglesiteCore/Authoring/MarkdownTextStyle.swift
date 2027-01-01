import Foundation

/// Copy Style and Paste Style in a Markdown text: finds the strong, emphasized and struck text around a
/// place, and writes the marks again when a selection gets another style.
///
/// Positions are UTF-16, as in `NSTextView`.
public enum MarkdownTextStyle {
    /// One replacement in the text, and what is selected after it.
    public struct Edit: Equatable, Sendable {
        public var range: NSRange
        public var replacement: String
        public var selection: NSRange

        /// The same change as one of the `/` menu, for the editor.
        public var command: MarkdownSlashCommand.Edit {
            .init(range: range, replacement: replacement, caret: NSMaxRange(selection))
        }
    }

    /// The formats that Markdown has a mark for, by the names of their HTML elements.
    public static let formats: Set<String> = Set(Format.allCases.map(\.rawValue))

    /// The formats of the first character of `selection`, or of the one before the caret. `nil` in code, in a
    /// table and in the frontmatter.
    public static func formats(at selection: NSRange, in text: NSString, isWholeFile: Bool) -> Set<String>? {
        guard let range = contents(ofBlockAt: selection.location, in: text, isWholeFile: isWholeFile) else { return nil }
        let block = Block(text.substring(with: range))
        let place = selection.location - range.location
        let shown = block.units.indices.filter { !block.units[$0].isMark }
        let found = selection.length > 0 ? shown.first { $0 >= place } : shown.last { $0 < place } ?? shown.first
        return Set((found.map(block.formats) ?? []).map(\.rawValue))
    }

    /// Gives `selection`, or all of the block around a caret, the formats in `style` that Markdown has, and
    /// none of the other two. Links, code and HTML elements in it stay, and one that is only partly selected
    /// gets the style as a whole. `nil` where that can't be written, and where it changes nothing.
    public static func apply(
        _ style: Set<String>, to selection: NSRange, in text: NSString, isWholeFile: Bool
    ) -> Edit? {
        let style = Set(style.compactMap(Format.init(rawValue:)))
        var edits: [(range: NSRange, replacement: String)] = []
        var start = selection.location
        var selected: (start: Int, end: Int)?
        repeat {
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            guard let range = contents(ofBlockAt: start, in: text, isWholeFile: isWholeFile) else {
                start = max(NSMaxRange(line), start + 1)
                continue
            }
            let part = selection.length == 0 ? range : NSIntersectionRange(range, selection)
            if part.length > 0 {
                let block = Block(text.substring(with: range))
                let inBlock = part.location - range.location ..< NSMaxRange(part) - range.location
                guard let written = block.applying(style, to: inBlock) else { return nil }
                let shift = edits.reduce(0) { $0 + $1.replacement.utf16.count - $1.range.length }
                selected = (
                    selected?.start ?? range.location + shift + written.selection.lowerBound,
                    range.location + shift + written.selection.upperBound)
                if written.text != block.text { edits.append((range, written.text)) }
            }
            start = max(NSMaxRange(range), NSMaxRange(line), start + 1)
        } while start < NSMaxRange(selection)
        guard let first = edits.first, let last = edits.last, let selected else { return nil }
        let whole = NSUnionRange(first.range, last.range)
        let result = NSMutableString(string: text.substring(with: whole))
        for edit in edits.reversed() {
            result.replaceCharacters(
                in: NSRange(location: edit.range.location - whole.location, length: edit.range.length), with: edit.replacement)
        }
        if selection.length > 0 {
            return Edit(
                range: whole, replacement: result as String,
                selection: NSRange(location: selected.start, length: selected.end - selected.start))
        }
        // The caret stays after the same character.
        let old = Block(text.substring(with: first.range)), new = Block(edits[0].replacement)
        let before = old.units.prefix(max(0, selection.location - first.range.location)).filter { !$0.isMark }.count
        let shown = new.units.indices.filter { !new.units[$0].isMark }
        let caret = before == 0 ? shown.first ?? 0 : shown[min(before, shown.count) - 1] + 1
        return Edit(range: whole, replacement: result as String, selection: NSRange(location: first.range.location + caret, length: 0))
    }

    // MARK: - Blocks

    private static func matches(_ pattern: String, _ line: String) -> Bool {
        line.range(of: pattern, options: .regularExpression) != nil
    }

    /// What starts a block of its own on a line: a heading, an item, a quote, code or a line across the page.
    private static let opening = #"^[ \t]*(#{1,6}([ \t]|$)|[-*+]([ \t]|$)|\d{1,9}[.)]([ \t]|$)|>|```|~~~|([-*_])[ \t]*(\5[ \t]*){2,}$)"#
    private static let marks = #"^[ \t]*((#{1,6}|[-*+]|\d{1,9}[.)])[ \t]+(\[[ xX]\][ \t]+)?|>[ \t]?)*"#

    /// The text of the paragraph, the heading or the item around `location`, without the marks before it. An
    /// item or a quote can go on in the lines after it.
    private static func contents(ofBlockAt location: Int, in text: NSString, isWholeFile: Bool) -> NSRange? {
        guard location <= text.length else { return nil }
        func line(at place: Int) -> NSRange {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: place, length: 0))
            return NSRange(location: start, length: contentsEnd - start)
        }
        func isBlank(_ range: NSRange) -> Bool { text.substring(with: range).allSatisfy(\.isWhitespace) }
        func opens(_ range: NSRange) -> Bool { matches(opening, text.substring(with: range)) }
        func isHeading(_ range: NSRange) -> Bool { matches(#"^[ \t]*#{1,6}([ \t]|$)"#, text.substring(with: range)) }

        var first = line(at: location), last = first
        guard !isBlank(first),
              let type = MarkdownSlashCommand.textType(at: first.location, in: text, isWholeFile: isWholeFile), type != "pre"
        else { return nil }
        while !opens(first), first.location > 0 {
            let above = line(at: first.location - 1)
            guard !isBlank(above), !isHeading(above),
                  let type = MarkdownSlashCommand.textType(at: above.location, in: text, isWholeFile: isWholeFile), type != "pre"
            else { break }
            first = above
        }
        while !isHeading(last) {
            var start = 0, end = 0
            text.getLineStart(&start, end: &end, contentsEnd: nil, for: NSRange(location: last.location, length: 0))
            guard end < text.length else { break }
            let below = line(at: end)
            // `===` or `---` under a text makes it a heading.
            if isBlank(below) || opens(below) || matches(#"^[ ]{0,3}(=+|-+)[ \t]*$"#, text.substring(with: below)) { break }
            last = below
        }
        let opened = text.substring(with: first)
        let skipped = opened.range(of: marks, options: .regularExpression).map { opened[$0].utf16.count } ?? 0
        let start = first.location + skipped
        return start < NSMaxRange(last) ? NSRange(location: start, length: NSMaxRange(last) - start) : nil
    }

    // MARK: - Marks

    fileprivate enum Format: String, CaseIterable { case strong, em, s }

    fileprivate struct Unit {
        var value: UInt16
        var formats: Set<Format> = []
        /// A part of a mark, which the reader doesn't see.
        var isMark = false
        /// The same number for all units of a code span or a link's address, which no mark can go in.
        var fixed: Int?
        /// The link whose text this is in. A mark starts and ends in the same one.
        var link: Int?
    }

    /// The text of one block, with the formats of each character.
    fileprivate struct Block {
        let text: String
        private(set) var units: [Unit]
        /// The links, pictures and HTML elements. An element is after those in it.
        private var elements: [Element] = []
        /// How many marks start in an HTML element and end out of it, or in another part of its text. The page
        /// would not have correct HTML there.
        private var crossings = 0
        private(set) var usesUnderscoreForEm = false
        private(set) var usesUnderscoreForStrong = false

        init(_ text: String) {
            self.text = text
            units = text.utf16.map { Unit(value: $0) }
            findFixed()
            findElements()
            findMarks()
        }

        private struct Element {
            /// All of it, with its tags or its address.
            var whole: Range<Int>
            /// The parts that can have marks. A `<ruby>` has one before each reading, a picture and a formula none.
            var texts: [Range<Int>]

            /// Is `index` in its tags, its address or its readings?
            func isOutsideText(_ index: Int) -> Bool { whole.contains(index) && !texts.contains { $0.contains(index) } }

            /// Is a place of `range` in one of those? Then it has more than a part of one text.
            func goesOutOfText(_ range: Range<Int>) -> Bool {
                range.overlaps(whole) && !texts.contains { $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound }
            }
        }

        // Escapes, code, addresses and tags, in the order that Markdown looks for them.
        private mutating func findFixed() {
            let all = NSRange(location: 0, length: units.count)
            let pattern = #"\\[!-/:-@\[-`{-~]|(?<!`)(`+)(?!`)[\s\S]*?(?<!`)\1(?!`)|(?<=\])\([^()\s]*(\([^()\s]*\)[^()\s]*)*(\s+("[^"]*"|'[^']*'))?\)|(?<=\])\[[^\]]*\]|<[A-Za-z/!][^<>]*>"#
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return }
            for (number, match) in expression.matches(in: text, range: all).enumerated() {
                for index in match.range.location ..< NSMaxRange(match.range) { units[index].fixed = number }
            }
            var open: [Int] = []
            for index in units.indices where units[index].fixed == nil {
                if units[index].value == 0x5B { open.append(index) }
                guard units[index].value == 0x5D, let start = open.popLast(), index + 1 < units.count,
                      units[index + 1].fixed != nil, [0x28, 0x5B].contains(units[index + 1].value) else { continue }
                for inside in start + 1 ..< index where units[inside].link == nil { units[inside].link = start }
                let address = units[index + 1].fixed
                let isImage = start > 0 && units[start - 1].value == 0x21 && units[start - 1].fixed == nil
                elements.append(Element(
                    whole: (isImage ? start - 1 : start) ..< units[index...].lastIndex { $0.fixed == address }! + 1,
                    texts: isImage || start + 1 == index ? [] : [start + 1 ..< index]))
            }
        }

        /// The HTML elements that end in this block. Those of a formula and of a reading are a part of it.
        private mutating func findElements() {
            guard text.contains("</"), let tags = try? NSRegularExpression(pattern: #"<(/?)([A-Za-z][A-Za-z0-9-]*)[^<>]*>"#) else { return }
            var open: [(name: String, start: Int, texts: [Range<Int>], textStart: Int?)] = []
            let readings: Set = ["rt", "rp", "rtc"]
            func endText(of element: Int, at end: Int) {
                if let start = open[element].textStart, start < end { open[element].texts.append(start ..< end) }
                open[element].textStart = nil
            }
            for match in tags.matches(in: text, range: NSRange(location: 0, length: units.count)) {
                let start = match.range.location, end = NSMaxRange(match.range)
                // Not one in code, or with an escape before it.
                guard let fixed = units[start].fixed, units[end - 1].fixed == fixed, start == 0 || units[start - 1].fixed != fixed,
                      end == units.count || units[end].fixed != fixed else { continue }
                let name = (text as NSString).substring(with: match.range(at: 2)).lowercased()
                if match.range(at: 1).length == 0 {
                    if readings.contains(name), let ruby = open.lastIndex(where: { $0.name == "ruby" }) { endText(of: ruby, at: start) }
                    open.append((name, start, [], end))
                } else if let opener = open.lastIndex(where: { $0.name == name }) {
                    endText(of: opener, at: start)
                    let whole = open[opener].start ..< end
                    let isFormula = name == "math"
                    if isFormula || readings.contains(name) { elements.removeAll { whole.contains($0.whole.lowerBound) } }
                    if !readings.contains(name) { elements.append(Element(whole: whole, texts: isFormula ? [] : open[opener].texts)) }
                    open.removeSubrange(opener...)
                    // The text of a `<ruby>` goes on after a reading.
                    if readings.contains(name), let ruby = open.indices.last, open[ruby].name == "ruby" { open[ruby].textStart = end }
                }
            }
        }

        /// What the reader sees at `index`. A tag and an address have the formats of the text beside them, and
        /// a reading has those of the text that it is for.
        func formats(at index: Int) -> Set<Format> {
            guard let element = elements.last(where: { !$0.texts.isEmpty && $0.isOutsideText(index) }) else { return units[index].formats }
            let before = element.texts.last { $0.upperBound <= index }
            let shown = (before ?? element.texts[0]).filter { !units[$0].isMark }
            return (before == nil ? shown.first : shown.last).map(formats) ?? units[index].formats
        }

        private struct Delimiter {
            var place: Int
            var count: Int
            let length: Int
            let value: UInt16
            let canOpen: Bool
            let canClose: Bool
            let link: Int?
        }

        /// The rules for emphasis of CommonMark, and `~~` of GitHub.
        private mutating func findMarks() {
            // The text that each place is in, by where that starts.
            var texts = [Int?](repeating: nil, count: units.count)
            for text in elements.flatMap(\.texts).sorted(by: { $0.count > $1.count }) {
                for index in text { texts[index] = text.lowerBound }
            }
            var delimiters: [Delimiter] = []
            var index = 0
            while index < units.count {
                let value = units[index].value
                guard units[index].fixed == nil, [0x2A, 0x5F, 0x7E].contains(value) else { index += 1; continue }
                var end = index
                while end < units.count, units[end].value == value, units[end].fixed == nil { end += 1 }
                let before = character(before: index), after = character(at: end)
                let leftFlanking = !after.isSpace && (!after.isPunctuation || before.isSpace || before.isPunctuation)
                let rightFlanking = !before.isSpace && (!before.isPunctuation || after.isSpace || after.isPunctuation)
                let isUnderscore = value == 0x5F
                if value != 0x7E || end - index == 2 {
                    delimiters.append(Delimiter(
                        place: index, count: end - index, length: end - index, value: value,
                        canOpen: leftFlanking && (!isUnderscore || !rightFlanking || before.isPunctuation),
                        canClose: rightFlanking && (!isUnderscore || !leftFlanking || after.isPunctuation),
                        link: units[index].link))
                }
                index = end
            }
            var closer = 0
            while closer < delimiters.count {
                guard delimiters[closer].canClose, delimiters[closer].count > 0,
                      let opener = delimiters[..<closer].lastIndex(where: { [closer = delimiters[closer]] in
                          $0.value == closer.value && $0.canOpen && $0.count > 0 && $0.link == closer.link
                              && !(($0.canClose || closer.canOpen) && ($0.length + closer.length).isMultiple(of: 3)
                                  && !($0.length.isMultiple(of: 3) && closer.length.isMultiple(of: 3)))
                      }) else { closer += 1; continue }
                let value = delimiters[closer].value
                let used = value == 0x7E || (delimiters[opener].count > 1 && delimiters[closer].count > 1) ? 2 : 1
                let format: Format = value == 0x7E ? .s : used == 2 ? .strong : .em
                if value == 0x5F { if used == 2 { usesUnderscoreForStrong = true } else { usesUnderscoreForEm = true } }
                delimiters[opener].count -= used
                let opened = delimiters[opener].place + delimiters[opener].count
                let closed = delimiters[closer].place
                if texts[opened] != texts[closed] { crossings += 1 }
                delimiters[closer].place += used
                delimiters[closer].count -= used
                for mark in Array(opened ..< opened + used) + Array(closed ..< closed + used) { units[mark].isMark = true }
                for inside in opened + used ..< closed { units[inside].formats.insert(format) }
                for between in opener + 1 ..< closer where delimiters[between].link == delimiters[opener].link { delimiters[between].count = 0 }
            }
        }

        private struct Neighbor { var isSpace: Bool, isPunctuation: Bool }

        private func character(before index: Int) -> Neighbor { index == 0 ? neighbor(nil) : neighbor(index - 1) }
        private func character(at index: Int) -> Neighbor { index == units.count ? neighbor(nil) : neighbor(index) }

        private func neighbor(_ index: Int?) -> Neighbor {
            guard let index else { return Neighbor(isSpace: true, isPunctuation: false) }
            guard let scalar = Unicode.Scalar(units[index].value) else { return Neighbor(isSpace: false, isPunctuation: false) }
            return Neighbor(
                isSpace: scalar.properties.isWhitespace,
                isPunctuation: CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar))
        }

        /// The block with `style` on the characters in `range`, and where those are in it. `nil` when Markdown
        /// would read the result another way.
        func applying(_ style: Set<Format>, to range: Range<Int>) -> (text: String, selection: Range<Int>)? {
            let shown = units.indices.filter { !units[$0].isMark }
            // A mark can't be in the middle of a link or an element: more than a part of its text means all of it.
            var range = range, before: Range<Int>
            repeat {
                before = range
                for element in elements where element.goesOutOfText(range) {
                    range = min(range.lowerBound, element.whole.lowerBound) ..< max(range.upperBound, element.whole.upperBound)
                }
            } while range != before
            let touched = Set(shown.compactMap { range.contains($0) ? units[$0].fixed : nil })
            func isSelected(_ index: Int) -> Bool { range.contains(index) || units[index].fixed.map(touched.contains) == true }
            guard let first = shown.firstIndex(where: isSelected), let last = shown.lastIndex(where: isSelected) else { return (text, range) }
            guard shown[first...last].contains(where: { units[$0].formats != style && !isSpace(units[$0]) }) else { return (text, range) }
            var wanted = shown.map { units[$0] }
            for index in first...last { wanted[index].formats = style }
            if let written = writing(wanted, shown, selected: first...last) { return written }
            // Markdown reads no mark between a tag and a letter, and Japanese has no space there. And a mark
            // can't go on in an element when a part of it gets another style. Then the marks are only in the
            // texts of the elements, as `MarkdownRuby` has them, and not around a tag.
            let around = elements.filter { !$0.texts.isEmpty && $0.whole.overlaps(range) }
            for index in wanted.indices where around.contains(where: { $0.isOutsideText(shown[index]) }) { wanted[index].formats = [] }
            return around.isEmpty ? nil : writing(wanted, shown, selected: first...last)
        }

        /// The block with the characters in `wanted`, which are those at the places `shown`, each with its formats.
        private func writing(_ wanted: [Unit], _ shown: [Int], selected: ClosedRange<Int>) -> (text: String, selection: Range<Int>)? {
            // Only the part whose marks change is written again.
            let changed = wanted.indices.filter { wanted[$0].formats != units[shown[$0]].formats }
            var from = min(changed.first ?? selected.lowerBound, selected.lowerBound)
            var to = max(changed.last ?? selected.upperBound, selected.upperBound)
            func isJoined(_ one: Int, _ other: Int) -> Bool {
                !wanted[one].formats.isEmpty || !units[shown[one]].formats.isDisjoint(with: units[shown[other]].formats)
            }
            while from > 0, isJoined(from - 1, from) { from -= 1 }
            while to < wanted.count - 1, isJoined(to + 1, to) { to += 1 }
            let start = markStart(before: shown[from]), end = markEnd(after: shown[to])
            let old = Array(text.utf16)
            for (em, strong) in candidates {
                let (middle, places) = Self.write(Array(wanted[from...to]), em: em, strong: strong)
                let all = Array(old[..<start]) + middle + Array(old[end...])
                let new = Block(String(decoding: all, as: UTF16.self))
                let check = new.units.filter { !$0.isMark }
                guard new.crossings <= crossings, check.count == wanted.count, zip(check, wanted).allSatisfy({
                    $0.value == $1.value && ($0.formats == $1.formats || isSpace($1))
                }) else { continue }
                return (new.text, start + places[selected.lowerBound - from] ..< start + places[selected.upperBound - from] + 1)
            }
            return nil
        }

        private var candidates: [(em: String, strong: String)] {
            let ems = usesUnderscoreForEm ? ["_", "*"] : ["*", "_"]
            let strongs = usesUnderscoreForStrong ? ["__", "**"] : ["**", "__"]
            return strongs.flatMap { strong in ems.map { ($0, strong) } }
        }

        private func markStart(before index: Int) -> Int {
            var start = index
            while start > 0, units[start - 1].isMark { start -= 1 }
            return start
        }

        private func markEnd(after index: Int) -> Int {
            var end = index + 1
            while end < units.count, units[end].isMark { end += 1 }
            return end
        }

        private func isSpace(_ unit: Unit) -> Bool { Self.isSpace(unit) }
        private static func isSpace(_ unit: Unit) -> Bool {
            unit.fixed == nil && Unicode.Scalar(unit.value)?.properties.isWhitespace == true
        }

        /// The units with their marks, and the place of each unit in that. A mark can't be next to a space on
        /// its inside, so the spaces at the ends of a format are outside of it.
        private static func write(_ units: [Unit], em: String, strong: String) -> (text: [UInt16], places: [Int]) {
            var formats = units.map(\.formats)
            for format in Format.allCases {
                var index = 0
                while index < units.count {
                    guard formats[index].contains(format) else { index += 1; continue }
                    var end = index
                    while end < units.count, formats[end].contains(format) { end += 1 }
                    for place in index ..< end {
                        guard isSpace(units[place]) else { break }
                        formats[place].remove(format)
                    }
                    for place in (index ..< end).reversed() {
                        guard isSpace(units[place]) else { break }
                        formats[place].remove(format)
                    }
                    index = end
                }
            }
            func length(of format: Format, from index: Int) -> Int {
                (formats[index...].firstIndex { !$0.contains(format) } ?? formats.endIndex) - index
            }
            let marks: [Format: [UInt16]] = [.strong: Array(strong.utf16), .em: Array(em.utf16), .s: Array("~~".utf16)]
            var text: [UInt16] = [], places: [Int] = [], open: [Format] = []
            for index in units.indices {
                if let keep = open.firstIndex(where: { !formats[index].contains($0) }) {
                    while open.count > keep { text += marks[open.removeLast()] ?? [] }
                }
                // The longest one goes around the others.
                let new = Format.allCases.filter { formats[index].contains($0) && !open.contains($0) }
                    .sorted { length(of: $0, from: index) > length(of: $1, from: index) }
                for format in new {
                    text += marks[format] ?? []
                    open.append(format)
                }
                places.append(text.count)
                text.append(units[index].value)
            }
            while let format = open.popLast() { text += marks[format] ?? [] }
            return (text, places)
        }
    }
}
