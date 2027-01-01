import Foundation

/// Which part of one version is which part of another: the same one, the same one with changes, or
/// the same one at another place.
struct MergeAlignment {
    /// For each part of the base, its index in the other version; `nil` when it isn't there.
    private(set) var positions: [Int?]
    /// The parts of the base that are at another place in the other version.
    private(set) var moved: Set<Int> = []
    /// For each part of the other version, its index in the base; `nil` for a new part.
    private(set) var origins: [Int?]

    /// - Parameters:
    ///   - base: The parts of the version that both people started from.
    ///   - side: The parts of one person's version.
    ///   - exact: Matches only parts with the same text or key at the same place, for lines of code.
    init(base: [MergeNode], side: [MergeNode], exact: Bool = false) {
        positions = Array(repeating: nil, count: base.count)
        origins = Array(repeating: nil, count: side.count)

        // A name that is there twice doesn't tell which part is which, so its text counts too.
        func repeated(_ nodes: [MergeNode]) -> Set<String> {
            var seen: Set<String> = []
            return Set(nodes.compactMap(\.key).filter { !seen.insert($0).inserted })
        }
        let repeated = repeated(base).union(repeated(side))

        // The parts that are the same and in the same order.
        var numbers: [String: Int] = [:]
        func number(_ node: MergeNode) -> Int {
            let name = node.key.map { repeated.contains($0) ? "r" + $0 + "\n" + node.text : "k" + $0 } ?? "t" + node.text
            if let known = numbers[name] { return known }
            numbers[name] = numbers.count
            return numbers.count - 1
        }
        let baseNumbers = base.map(number), sideNumbers = side.map(number)
        var removed: Set<Int> = [], inserted: Set<Int> = []
        for change in sideNumbers.difference(from: baseNumbers) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        for (b, s) in zip(base.indices.filter { !removed.contains($0) }, side.indices.filter { !inserted.contains($0) }) {
            match(b, s)
        }
        if exact { return }

        // The same parts at another place. They come first, so that what is new at the old place isn't
        // taken for the part itself.
        var free: [Int: [Int]] = [:]
        for s in side.indices.reversed() where origins[s] == nil { free[sideNumbers[s], default: []].append(s) }
        for b in base.indices where positions[b] == nil {
            guard let s = free[baseNumbers[b]]?.popLast() else { continue }
            match(b, s)
            moved.insert(b)
        }

        // Of the parts with one name that are left, the first is the first, and so on.
        for key in repeated {
            let b = base.indices.filter { base[$0].key == key && positions[$0] == nil }
            let s = side.indices.filter { side[$0].key == key && origins[$0] == nil }
            for (b, s) in zip(b, s) {
                match(b, s)
                // At its place only if no part before it is now after it.
                let isInOrder = positions.indices.allSatisfy { other in
                    guard let position = positions[other], other != b, !moved.contains(other) else { return true }
                    return (other < b) == (position < s)
                }
                if !isInOrder { moved.insert(b) }
            }
        }

        // What is left after this is new or gone.
        matchChangedParts(base: base, side: side)
    }

    private mutating func match(_ b: Int, _ s: Int) {
        positions[b] = s
        origins[s] = b
    }

    /// Between two parts that are the same, matches the parts without a key that have most of their
    /// words in common, in order.
    private mutating func matchChangedParts(base: [MergeNode], side: [MergeNode]) {
        var start = (base: 0, side: 0)
        for end in base.indices.filter({ positions[$0] != nil && !moved.contains($0) }) + [base.count] {
            let sideEnd = end == base.count ? side.count : positions[end]!
            let b = (start.base..<end).filter { base[$0].key == nil && positions[$0] == nil }
            let s = (start.side..<sideEnd).filter { side[$0].key == nil && origins[$0] == nil }
            start = (end + 1, sideEnd + 1)
            // The limit keeps a file with thousands of new lines fast. Its parts are then new or gone.
            if b.isEmpty || s.isEmpty || b.count * s.count > 40_000 { continue }
            let baseWords = b.map { MergeWords(base[$0].text) }, sideWords = s.map { MergeWords(side[$0].text) }

            var best = [[Double]](repeating: Array(repeating: 0, count: s.count + 1), count: b.count + 1)
            var likeness = best
            for i in b.indices.reversed() {
                for j in s.indices.reversed() {
                    let value = base[b[i]].kind == side[s[j]].kind ? baseWords[i].likeness(to: sideWords[j]) : 0
                    likeness[i][j] = value >= 0.5 ? value : 0
                    best[i][j] = max(best[i + 1][j], best[i][j + 1], likeness[i][j] + best[i + 1][j + 1])
                }
            }
            var i = 0, j = 0
            var leftBase: [Int] = [], leftSide: [Int] = []
            func matchLeft(_ alignment: inout MergeAlignment) {
                // The same number of parts went and came at one place: each is a new text for the old.
                if leftBase.count == leftSide.count, zip(leftBase, leftSide).allSatisfy({ base[$0].kind == side[$1].kind }) {
                    for (b, s) in zip(leftBase, leftSide) { alignment.match(b, s) }
                }
                leftBase = []
                leftSide = []
            }
            while i < b.count || j < s.count {
                if i < b.count, j < s.count, likeness[i][j] > 0, best[i][j] == likeness[i][j] + best[i + 1][j + 1] {
                    matchLeft(&self)
                    match(b[i], s[j])
                    i += 1
                    j += 1
                } else if i < b.count, j == s.count || best[i + 1][j] >= best[i][j + 1] {
                    leftBase.append(b[i])
                    i += 1
                } else {
                    leftSide.append(s[j])
                    j += 1
                }
            }
            matchLeft(&self)
        }
    }
}

/// The words of a text, for a comparison that ignores their order.
struct MergeWords {
    private var counts: [String: Int] = [:]
    private var total = 0

    init(_ text: String) {
        var word = ""
        func end(_ words: inout MergeWords) {
            if !word.isEmpty { words.add(word) }
            word = ""
        }
        for scalar in text.lowercased().unicodeScalars {
            // Chinese and Japanese have no spaces between words, so each character counts as one.
            if scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value) {
                end(&self)
                add(String(scalar))
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                word.unicodeScalars.append(scalar)
            } else {
                end(&self)
            }
        }
        end(&self)
    }

    private mutating func add(_ word: String) {
        counts[word, default: 0] += 1
        total += 1
    }

    /// 1 for the same words, 0 for no word in common.
    func likeness(to other: MergeWords) -> Double {
        if total == 0 || other.total == 0 { return 0 }
        let common = counts.reduce(0) { $0 + min($1.value, other.counts[$1.key, default: 0]) }
        return 2 * Double(common) / Double(total + other.total)
    }
}
