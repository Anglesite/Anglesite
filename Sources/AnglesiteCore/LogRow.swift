import Foundation

/// One row of a log as a reader shows it: a line, or a run of lines that say the same thing.
public struct LogRow: Identifiable, Equatable, Sendable {
    /// The line, or the first of the run.
    public let line: LogCenter.LogLine
    /// How many lines the row stands for. A browser's console shows repeated lines in this way too.
    public fileprivate(set) var count: Int
    /// How many of the groups that the line is in are also in the log.
    public let depth: Int

    /// The id of ``line``, so that a row stays the same one while its count goes up.
    public var id: UInt64 { line.id }

    /// Whether the row is the name of a group, which opens and closes.
    public var isGroup: Bool { line.level == .group }

    fileprivate func repeats(_ other: LogCenter.LogLine) -> Bool {
        !isGroup && line.source == other.source && line.level == other.level && line.groups == other.groups
            && line.text == other.text
    }
}

public extension Collection where Element == LogCenter.LogLine {
    /// The rows that a reader shows for this log, oldest first.
    ///
    /// - Parameters:
    ///   - closed: The ids of the groups that the reader has closed. Their lines aren't shown.
    ///   - isShown: The reader's filter. The name of a group also shows when the filter keeps a line in
    ///     it, so that the line doesn't lose its place.
    /// - Returns: The rows.
    func rows(closed: Set<UInt64> = [], where isShown: (LogCenter.LogLine) -> Bool = { _ in true }) -> [LogRow] {
        let kept = filter(isShown)
        let named = kept.reduce(into: Set<UInt64>()) { $0.formUnion($1.groups) }
        // Not each group that a line names is here: Clear, or a long log, can have removed its name.
        let groups = Set(lazy.filter { $0.level == .group }.map(\.id))
        let shown = named.isEmpty
            ? kept : filter { ($0.level == .group && named.contains($0.id)) || isShown($0) }
        var rows: [LogRow] = []
        for line in shown where closed.isDisjoint(with: line.groups) {
            if rows.last?.repeats(line) == true {
                rows[rows.count - 1].count += 1
            } else {
                rows.append(LogRow(line: line, count: 1, depth: line.groups.count(where: groups.contains)))
            }
        }
        return rows
    }
}
