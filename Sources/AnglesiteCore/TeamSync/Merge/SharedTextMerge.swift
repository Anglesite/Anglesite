import Foundation

/// Two people's changes to one text file, put together part by part: a paragraph, a field, a
/// setting or a color at a time.
///
/// What only one person changed is in the result. When both changed the same part, or one deleted
/// what the other changed, nobody's text is dropped: it becomes one of ``questions``, and
/// ``text(choosing:)`` gives the file for the answers.
public struct SharedTextMerge: Sendable {
    /// Whose version of a part goes into the file.
    public enum Choice: Sendable, Hashable, CaseIterable {
        /// This person's version.
        case ours
        /// The version that is already in the shared copy.
        case theirs
        /// Both, the shared one first. It is a choice only where ``Question/canKeepBoth`` is true.
        case both
    }

    /// A part of the file that both people changed.
    public struct Question: Sendable, Hashable, Identifiable {
        /// The question's place among those of this file, from 0.
        public let id: Int
        /// The names of the field, setting or style and of what it is in, from the outside in:
        /// `[":root", "--color-primary"]`. Empty for a part of the page's text.
        public let place: [String]
        /// The text that both people started from; `nil` when both added the part.
        public let base: String?
        /// This person's text; `nil` when they deleted the part.
        public let ours: String?
        /// The text in the shared copy; `nil` when the part was deleted there.
        public let theirs: String?
        /// Whether the file can hold both versions, one after the other. It can't for a field or a
        /// setting, which has one value.
        public let canKeepBoth: Bool
    }

    /// The parts that need a person, in the order of the file. Empty when the merge is complete.
    public let questions: [Question]
    /// What to merge from the next time, while some of ``questions`` have no answer.
    ///
    /// It is the shared copy's text, with the text that both people started from in each place that is a
    /// question. A merge from it asks those questions again. It leaves alone what is settled: a
    /// paragraph of a teammate's that this person deletes after the merge stays deleted.
    public let openBase: String
    private let root: MergedGroup
    private let finish: @Sendable (String) -> String

    /// The complete file, or `nil` while there are ``questions``.
    public var mergedText: String? {
        questions.isEmpty ? text { _ in .theirs } : nil
    }

    /// The file for a set of answers.
    ///
    /// - Parameter choice: Called once for each of ``questions``. ``Choice/both`` counts as
    ///   ``Choice/theirs`` where ``Question/canKeepBoth`` is false.
    /// - Returns: The file's text, with LF line ends.
    public func text(choosing choice: (Question) -> Choice) -> String {
        finish(root.text(answers: questions.map { question in
            let choice = choice(question)
            return choice == .both && !question.canKeepBoth ? .theirs : choice
        }))
    }

    /// Merges three versions of a file that are all read the same way.
    ///
    /// - Parameters:
    ///   - combine: Settles a part that both people changed or added, by its name and the three texts,
    ///     where the answer is known. `base` is empty for a part that both added. `nil` makes it a
    ///     question.
    ///   - finish: Changes the complete file, whatever the answers are.
    init(
        base: MergeNode, ours: MergeNode, theirs: MergeNode,
        combine: @escaping (_ name: String, _ base: String, _ ours: String, _ theirs: String) -> String? = { _, _, _, _ in nil },
        finish: @escaping @Sendable (String) -> String = { $0 }
    ) {
        var builder = MergeBuilder(combine: combine)
        root = builder.group(base: base, ours: ours, theirs: theirs, place: [])
        questions = builder.questions
        openBase = root.openBase(of: theirs, bases: builder.questions.map(\.base))
        self.finish = finish
    }
}

/// A group of the result. Its text depends on the answers to the questions in it.
struct MergedGroup: Sendable {
    struct Item: Sendable {
        enum Content: Sendable {
            case text(String)
            case group(MergedGroup)
            case question(ours: String?, theirs: String?, id: Int)
        }

        var content: Content
        var kind: MergeNode.Kind
        /// The part's index among its siblings in each version, in the order of ``MergedGroup/gaps``.
        var places: [Int?]
        /// Their parts that a question about some lines stands for, which have no single place.
        var theirRun: Range<Int>?
    }

    enum Ends: Sendable {
        case known(open: String, close: String)
        case question(
            base: (open: String, close: String), ours: (open: String, close: String), theirs: (open: String, close: String), id: Int)
    }

    var ends: Ends
    var items: [Item]
    /// The text after each part, in the base, in our version and in theirs.
    var gaps: [[String]]
    var rule: MergeGroupRule

    func text(answers: [SharedTextMerge.Choice]) -> String {
        var written: [(text: String, kind: MergeNode.Kind, places: [Int?])] = []
        for item in items {
            switch item.content {
            case .text(let text): written.append((text, item.kind, item.places))
            case .group(let group): written.append((group.text(answers: answers), item.kind, item.places))
            case .question(let ours, let theirs, let id):
                let answer = answers[id]
                if answer != .ours, let theirs { written.append((theirs, item.kind, [item.places[0], nil, item.places[2]])) }
                if answer != .theirs, let ours { written.append((ours, item.kind, [item.places[0], item.places[1], nil])) }
            }
        }
        let (open, close): (String, String) = switch ends {
        case .known(let open, let close): (open, close)
        case .question(_, let ours, let theirs, let id): answers[id] == .ours ? ours : theirs
        }
        var result = open
        for (index, part) in written.enumerated() {
            result += part.text
            if index + 1 < written.count {
                let next = written[index + 1]
                result += gap(from: (part.kind, part.places), to: (next.kind, next.places))
            }
        }
        // The line end before the closing `---` is a part of it only in a version with lines in it.
        if close == "---", !written.isEmpty, !result.hasSuffix("\n") { result += "\n" }
        return result + close
    }

    /// The text of `theirs`, the node that this group was merged from, with the base's text in the places
    /// that are a question.
    func openBase(of theirs: MergeNode, bases: [String?]) -> String {
        guard case .group(var open, let children, var close, let rule) = theirs.content else { return theirs.text }
        if case .question(let base, _, _, _) = ends { (open, close) = base }

        // A question about a part that they deleted comes after the part before it.
        var byPart: [Int: Item] = [:], deleted: [Int: [String]] = [:], next = 0
        for item in items {
            if let run = item.theirRun, !run.isEmpty {
                byPart[run.lowerBound] = item
                next = run.upperBound
            } else if let place = item.places[2] {
                byPart[place] = item
                next = place + 1
            } else if case .question(_, _, let id) = item.content, let base = bases[id] {
                deleted[next, default: []].append(base)
            }
        }
        // The last part has no gap of its own, and can get a neighbor here.
        let gap = { (index: Int) in
            index + 1 < children.count ? children[index].gap : children.dropLast().last?.gap ?? rule.standardGap(between: .plain, and: .plain)
        }
        var written: [(text: String, gap: String)] = []
        var index = 0
        while index <= children.count {
            written += deleted[index, default: []].map { ($0, gap(max(index - 1, 0))) }
            guard index < children.count else { break }
            let child = children[index]
            switch byPart[index]?.content {
            case .question(_, _, let id):
                let last = (byPart[index]?.theirRun?.upperBound ?? index + 1) - 1
                if let base = bases[id] { written.append((base, gap(last))) }
                index = last
            case .group(let group): written.append((group.openBase(of: child, bases: bases), gap(index)))
            case .text, nil: written.append((child.text, gap(index)))
            }
            index += 1
        }
        var result = open
        for (index, part) in written.enumerated() { result += part.text + (index + 1 < written.count ? part.gap : "") }
        if close == "---", !written.isEmpty, !result.hasSuffix("\n") { result += "\n" }
        return result + close
    }

    private func gap(
        from first: (kind: MergeNode.Kind, places: [Int?]), to second: (kind: MergeNode.Kind, places: [Int?])
    ) -> String {
        // The text that stood between these two parts, where some version has them together.
        let found = (0..<3).map { version -> String? in
            guard let a = first.places[version], let b = second.places[version], b == a + 1 else { return nil }
            return gaps[version][a]
        }
        if let base = found[0], let ours = found[1], let theirs = found[2] { return theirs == base ? ours : theirs }
        if let gap = found[2] ?? found[1] ?? found[0] { return gap }

        // They are together only in the result: take a gap that stood next to one of them.
        var candidates: [String] = []
        for version in [2, 1, 0] {
            if let a = first.places[version] { candidates.append(gaps[version][a]) }
            if let b = second.places[version], b > 0 { candidates.append(gaps[version][b - 1]) }
        }
        candidates += [2, 1, 0].flatMap { gaps[$0] }
        return candidates.first { rule.accepts($0, between: first.kind, and: second.kind) }
            ?? rule.standardGap(between: first.kind, and: second.kind)
    }
}

/// Puts three versions of a tree together and collects the questions.
private struct MergeBuilder {
    let combine: (String, String, String, String) -> String?
    var questions: [SharedTextMerge.Question] = []

    private mutating func ask(
        _ place: [String], base: String?, ours: String?, theirs: String?, canKeepBoth: Bool
    ) -> Int {
        questions.append(.init(
            id: questions.count, place: place, base: base, ours: ours, theirs: theirs, canKeepBoth: canKeepBoth))
        return questions.count - 1
    }

    mutating func group(base: MergeNode, ours: MergeNode, theirs: MergeNode, place: [String]) -> MergedGroup {
        guard case .group(let baseOpen, let baseChildren, let baseClose, let rule) = base.content,
              case .group(let ourOpen, let ourChildren, let ourClose, _) = ours.content,
              case .group(let theirOpen, let theirChildren, let theirClose, _) = theirs.content
        else {
            preconditionFailure("only groups have parts to merge")
        }
        let open = pick(baseOpen, ourOpen, theirOpen), close = pick(baseClose, ourClose, theirClose)
        let ends: MergedGroup.Ends = if let open, let close {
            .known(open: open, close: close)
        } else {
            .question(
                base: (baseOpen, baseClose), ours: (ourOpen, ourClose), theirs: (theirOpen, theirClose),
                id: ask(place, base: baseOpen, ours: ourOpen, theirs: theirOpen, canKeepBoth: false))
        }
        let items = rule == .lines
            ? lines(base: baseChildren, ours: ourChildren, theirs: theirChildren, place: place)
            : parts(base: baseChildren, ours: ourChildren, theirs: theirChildren, place: place)
        return MergedGroup(
            ends: ends, items: items, gaps: [baseChildren, ourChildren, theirChildren].map { $0.map(\.gap) }, rule: rule)
    }

    /// The version that changed, or `nil` when both changed to something else. Spaces alone are
    /// never a question.
    private func pick(_ base: String, _ ours: String, _ theirs: String) -> String? {
        if ours == theirs || ours == base { return theirs }
        if theirs == base { return ours }
        func words(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }
        if words(ours) == words(theirs) || words(ours) == words(base) { return theirs }
        return words(theirs) == words(base) ? ours : nil
    }

    // MARK: Parts that stand on their own

    private mutating func parts(
        base: [MergeNode], ours: [MergeNode], theirs: [MergeNode], place: [String]
    ) -> [MergedGroup.Item] {
        let our = MergeAlignment(base: base, side: ours), their = MergeAlignment(base: base, side: theirs)

        /// What goes after each part of the base that stayed in its place; 0 is the start.
        func additions(_ side: [MergeNode], _ alignment: MergeAlignment) -> [[Int]] {
            var result = [[Int]](repeating: [], count: base.count + 1)
            var slot = 0
            for s in side.indices {
                if let b = alignment.origins[s], !alignment.moved.contains(b) { slot = b + 1 } else { result[slot].append(s) }
            }
            return result
        }
        let ourAdditions = additions(ours, our), theirAdditions = additions(theirs, their)

        // A new part that both added under one name is one part, at the place where the other person
        // added it.
        var ourNew: [String: [Int]] = [:]
        for s in ours.indices.reversed() where our.origins[s] == nil { if let key = ours[s].key { ourNew[key, default: []].append(s) } }
        var addedTogether: [Int: Int] = [:]
        for s in theirs.indices where their.origins[s] == nil {
            if let key = theirs[s].key, let o = ourNew[key]?.popLast() { addedTogether[s] = o }
        }
        let addedByBoth = Set(addedTogether.values)

        var items: [MergedGroup.Item] = []
        for slot in 0...base.count {
            if slot > 0 {
                let b = slot - 1
                // Written where it was moved to, if it was.
                if !our.moved.contains(b), !their.moved.contains(b),
                   let item = part(base[b], b, ours: (ours, our), theirs: (theirs, their), place: place) {
                    items.append(item)
                }
            }
            // The same new text from both is there once. It must be all that one person added here: a
            // single equal part can be the end of two different blocks.
            func text(_ additions: [Int], _ nodes: [MergeNode]) -> [String] { additions.map { nodes[$0].text } }
            let isOurs = { (s: Int) in our.origins[s] == nil && !addedByBoth.contains(s) }
            let isTheirs = { (s: Int) in their.origins[s] == nil && addedTogether[s] == nil }
            let ourRun = ourAdditions[slot].filter(isOurs), theirRun = theirAdditions[slot].filter(isTheirs)
            let hasOurs = !ourRun.isEmpty && text(theirRun, theirs).contains(text(ourRun, ours))
            let hasTheirs = !hasOurs && !theirRun.isEmpty && text(ourRun, ours).contains(text(theirRun, theirs))
            for s in theirAdditions[slot] where !(hasTheirs && isTheirs(s)) {
                if let b = their.origins[s] {
                    if let item = part(base[b], b, ours: (ours, our), theirs: (theirs, their), place: place) { items.append(item) }
                } else if let o = addedTogether[s] {
                    items.append(newPart(ours: ours[o], theirs: theirs[s], places: [nil, o, s], place: place))
                } else {
                    items.append(.init(content: .text(theirs[s].text), kind: theirs[s].kind, places: [nil, nil, s]))
                }
            }
            for s in ourAdditions[slot] where !addedByBoth.contains(s) && !(hasOurs && isOurs(s)) {
                if let b = our.origins[s] {
                    // Both moved it: the shared copy's place counts.
                    if !their.moved.contains(b),
                       let item = part(base[b], b, ours: (ours, our), theirs: (theirs, their), place: place) {
                        items.append(item)
                    }
                } else {
                    items.append(.init(content: .text(ours[s].text), kind: ours[s].kind, places: [nil, s, nil]))
                }
            }
        }
        return items
    }

    /// One part of the base in the result, or `nil` when it is gone.
    private mutating func part(
        _ base: MergeNode, _ b: Int, ours: ([MergeNode], MergeAlignment), theirs: ([MergeNode], MergeAlignment), place: [String]
    ) -> MergedGroup.Item? {
        let o = ours.1.positions[b], t = theirs.1.positions[b]
        let places = [b, o, t]
        guard let o, let t else {
            // Deleted by one person or both. What the other one changed stays, with a question.
            guard let left = o.map({ ours.0[$0] }) ?? t.map({ theirs.0[$0] }), left.text != base.text else { return nil }
            let ourText = o.map { ours.0[$0].text }, theirText = t.map { theirs.0[$0].text }
            let id = ask(place + name(of: base), base: base.text, ours: ourText, theirs: theirText, canKeepBoth: false)
            return .init(content: .question(ours: ourText, theirs: theirText, id: id), kind: left.kind, places: places)
        }
        let our = ours.0[o], their = theirs.0[t]
        if our.text == their.text || our.text == base.text {
            return .init(content: .text(their.text), kind: their.kind, places: places)
        }
        if their.text == base.text { return .init(content: .text(our.text), kind: our.kind, places: places) }
        if sameRule(base, our, their) {
            return .init(
                content: .group(group(base: base, ours: our, theirs: their, place: place + name(of: base))),
                kind: their.kind, places: places)
        }
        if let key = base.key, let text = combine(key, base.text, our.text, their.text) {
            return .init(content: .text(text), kind: their.kind, places: places)
        }
        let id = ask(
            place + name(of: base), base: base.text, ours: our.text, theirs: their.text, canKeepBoth: base.key == nil)
        return .init(content: .question(ours: our.text, theirs: their.text, id: id), kind: their.kind, places: places)
    }

    /// A part that both people added under the same name.
    private mutating func newPart(ours: MergeNode, theirs: MergeNode, places: [Int?], place: [String]) -> MergedGroup.Item {
        if ours.text == theirs.text { return .init(content: .text(theirs.text), kind: theirs.kind, places: places) }
        if case .group(let open, _, let close, let rule) = theirs.content {
            let empty = MergeNode(open: open, children: [], close: close, rule: rule, key: theirs.key)
            if sameRule(empty, ours, theirs) {
                return .init(
                    content: .group(group(base: empty, ours: ours, theirs: theirs, place: place + name(of: theirs))),
                    kind: theirs.kind, places: places)
            }
        }
        if let key = theirs.key, let text = combine(key, "", ours.text, theirs.text) {
            return .init(content: .text(text), kind: theirs.kind, places: places)
        }
        let id = ask(place + name(of: theirs), base: nil, ours: ours.text, theirs: theirs.text, canKeepBoth: false)
        return .init(content: .question(ours: ours.text, theirs: theirs.text, id: id), kind: theirs.kind, places: places)
    }

    private func name(of node: MergeNode) -> [String] {
        guard let key = node.key, node.kind != .importLine, key != MergeReader.frontMatterKey, key != MergeReader.wholeValueKey else { return [] }
        return [key]
    }

    private func sameRule(_ nodes: MergeNode...) -> Bool {
        let rules = nodes.map { node -> MergeGroupRule? in
            if case .group(_, _, _, let rule) = node.content { rule } else { nil }
        }
        return rules[0] != nil && rules.allSatisfy { $0 == rules[0] }
    }

    // MARK: Lines of code

    /// Between two lines that nobody changed, one person's change goes in. Changes by both are a
    /// question, as in Git.
    private mutating func lines(
        base: [MergeNode], ours: [MergeNode], theirs: [MergeNode], place: [String]
    ) -> [MergedGroup.Item] {
        let our = MergeAlignment(base: base, side: ours, exact: true)
        let their = MergeAlignment(base: base, side: theirs, exact: true)
        var items: [MergedGroup.Item] = []
        var start = (b: 0, o: 0, t: 0)
        for b in base.indices.filter({ our.positions[$0] != nil && their.positions[$0] != nil }) + [base.count] {
            let isEnd = b == base.count
            let end = (b: b, o: isEnd ? ours.count : our.positions[b]!, t: isEnd ? theirs.count : their.positions[b]!)
            let old = Array(base[start.b..<end.b]), mine = Array(ours[start.o..<end.o]), other = Array(theirs[start.t..<end.t])
            func texts(_ nodes: [MergeNode]) -> [String] { nodes.map(\.text) }
            func add(_ nodes: [MergeNode], version: Int, from first: Int) {
                for (offset, node) in nodes.enumerated() {
                    var places: [Int?] = [nil, nil, nil]
                    places[version] = first + offset
                    items.append(.init(content: .text(node.text), kind: node.kind, places: places))
                }
            }
            if texts(mine) == texts(old) || texts(mine) == texts(other) {
                add(other, version: 2, from: start.t)
            } else if texts(other) == texts(old) {
                add(mine, version: 1, from: start.o)
            } else if (old + mine + other).allSatisfy({ $0.kind == .importLine }) {
                // The order of imports has no meaning: what one person removed goes, what one added stays.
                for (offset, node) in other.enumerated() where texts(mine).contains(node.text) || !texts(old).contains(node.text) {
                    items.append(.init(content: .text(node.text), kind: node.kind, places: [nil, nil, start.t + offset]))
                }
                for (offset, node) in mine.enumerated() where !texts(other).contains(node.text) && !texts(old).contains(node.text) {
                    items.append(.init(content: .text(node.text), kind: node.kind, places: [nil, start.o + offset, nil]))
                }
            } else {
                func joined(_ nodes: [MergeNode]) -> String? {
                    nodes.isEmpty ? nil : zip(nodes.indices, nodes).map { $1.text + ($0 == nodes.count - 1 ? "" : $1.gap) }.joined()
                }
                let id = ask(place, base: joined(old), ours: joined(mine), theirs: joined(other), canKeepBoth: false)
                items.append(.init(
                    content: .question(ours: joined(mine), theirs: joined(other), id: id), kind: .plain,
                    places: [nil, nil, nil], theirRun: start.t..<end.t))
            }
            if !isEnd {
                items.append(.init(content: .text(base[b].text), kind: base[b].kind, places: [end.b, end.o, end.t]))
            }
            start = (end.b + 1, end.o + 1, end.t + 1)
        }
        return withOneImportForEachName(items, place: place)
    }

    /// A page can't import one name twice. When each person has an own new import of a name, the same
    /// line is there once, and two different lines are a question.
    private mutating func withOneImportForEachName(_ items: [MergedGroup.Item], place: [String]) -> [MergedGroup.Item] {
        func line(_ item: MergedGroup.Item) -> String? {
            if item.kind == .importLine, case .text(let text) = item.content { text } else { nil }
        }
        var items = items
        for index in items.indices.reversed() {
            guard items[index].places[2] == nil, items[index].places[1] != nil, let our = line(items[index]) else { continue }
            let names = Set(MergeImports.names(in: our))
            guard let other = items.indices.first(where: { other in
                guard items[other].places[1] == nil, items[other].places[2] != nil, let their = line(items[other]) else { return false }
                return their == our || !names.isDisjoint(with: MergeImports.names(in: their))
            }), let their = line(items[other]) else { continue }
            if their != our {
                let id = ask(place, base: nil, ours: our, theirs: their, canKeepBoth: false)
                items[other].content = .question(ours: our, theirs: their, id: id)
                items[other].places[1] = items[index].places[1]
            }
            items.remove(at: index)
        }
        return items
    }
}
