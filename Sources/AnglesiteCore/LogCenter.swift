import Foundation

/// Central, in-memory fan-out for subprocess log lines.
///
/// Every long-running process launched through `ProcessSupervisor.launch(...)` streams its
/// stdout/stderr lines into a `LogCenter`. Consumers — the Debug pane, runtime readiness
/// regex, the MCP client's framing — subscribe via `subscribe()` and receive an `AsyncStream`
/// of every subsequent line. Recent history is retained in a bounded ring buffer so a newly
/// opened Debug pane can show the immediate past.
///
/// Filtering by source/stream is done on the subscriber side. Keeping the fan-out cheap and
/// uniform means we have a single, easy-to-reason-about path for every byte coming off a child
/// process — which is how the app stays diagnosable when something inevitably goes sideways
/// in a user's environment.
///
/// Every line has a ``ConsoleLevel``, as the [console standard](https://console.spec.whatwg.org)
/// has it. The app's own code states it (``append(source:level:text:timestamp:)``). A program's line
/// carries it in a mark or in its text, or has none and is a plain `log`.
public actor LogCenter {
    /// Shared instance used by `ProcessSupervisor` by default. Tests build their own.
    public static let shared = LogCenter()

    /// Which pipe a line arrived on. Its own `CaseIterable` type (not a Bool) so filter UI can
    /// enumerate the options, and so the distinction survives into export/filter APIs.
    public enum Stream: String, Sendable, Equatable, CaseIterable {
        /// Standard output.
        case stdout
        /// Standard error.
        case stderr
    }

    /// One captured line of subprocess output plus its provenance.
    public struct LogLine: Sendable, Equatable, Identifiable {
        /// Monotonic per-`LogCenter` sequence number — a stable `Identifiable` identity and an
        /// ordering key that, unlike `timestamp`, never collides for lines appended in the
        /// same instant.
        public let id: UInt64
        /// When the line was appended (`append` defaults it to now).
        public let timestamp: Date
        /// Which process/component emitted the line (e.g. `mcp`, `container:<siteID>`) — the
        /// Debug pane's Source-picker key.
        public let source: String
        /// The pipe the line came from. It says nothing about how severe the line is: see ``level``.
        public let stream: Stream
        /// What kind of line this is, in the console standard's terms.
        public let level: ConsoleLevel
        /// The ids of the ``ConsoleLevel/group`` lines that this line is under, outermost first.
        public let groups: [UInt64]
        /// The line's text.
        public let text: String

        /// Memberwise init — public so tests and previews can fabricate lines without going
        /// through a live `LogCenter`.
        ///
        /// - Parameters:
        ///   - id: The line's number in its log.
        ///   - timestamp: When the line was written.
        ///   - source: What wrote it.
        ///   - stream: The pipe it came from.
        ///   - level: Its level. Leave it out for a program's line that states none, or only in its text.
        ///   - groups: The ids of the groups that it is in, outermost first.
        ///   - text: The line.
        public init(
            id: UInt64, timestamp: Date, source: String, stream: Stream, level: ConsoleLevel? = nil,
            groups: [UInt64] = [], text: String
        ) {
            self.id = id
            self.timestamp = timestamp
            self.source = source
            self.stream = stream
            self.level = level ?? .stated(in: text)
            self.groups = groups
            self.text = text
        }
    }

    /// Handle returned by `subscribe()`. Holds the stream consumers iterate, and a `cancel()`
    /// method that finishes the underlying continuation — needed because `AsyncStream` iteration
    /// doesn't unblock on task cancellation alone; the producer side has to call `finish()`.
    public struct Subscription: Sendable {
        /// The stream consumers `for await` over. Ends only when ``cancel()`` runs (or the
        /// stream is otherwise terminated) — see the type doc for why task cancellation alone
        /// is not enough.
        public let stream: AsyncStream<LogLine>
        private let continuation: AsyncStream<LogLine>.Continuation

        init(stream: AsyncStream<LogLine>, continuation: AsyncStream<LogLine>.Continuation) {
            self.stream = stream
            self.continuation = continuation
        }

        /// Ends the subscription. The iterator returns `nil` on its next `next()`, the for-await
        /// loop exits, and `LogCenter` drops the registration via `onTermination`.
        public func cancel() {
            continuation.finish()
        }
    }

    /// Maximum number of lines the history ring retains for late subscribers; older lines are
    /// evicted first.
    public let bufferCapacity: Int

    private var nextID: UInt64 = 0
    private var buffer: [LogLine] = []
    /// The ids of the open groups of each source.
    private var openGroups: [String: [UInt64]] = [:]
    private var subscribers: [UUID: AsyncStream<LogLine>.Continuation] = [:]

    /// `bufferCapacity` bounds the retained history (preconditioned positive); the default
    /// trades a useful Debug-pane backlog against unbounded growth from a chatty subprocess.
    public init(bufferCapacity: Int = 5000) {
        precondition(bufferCapacity > 0, "bufferCapacity must be positive")
        self.bufferCapacity = bufferCapacity
        self.buffer.reserveCapacity(bufferCapacity)
    }

    /// Records a line that a program wrote, and pushes it to every active subscriber. For a line of
    /// the app's own, use ``append(source:level:text:timestamp:)``.
    ///
    /// - Parameters:
    ///   - source: Which process wrote it.
    ///   - stream: The pipe it came from.
    ///   - text: The line. A mark of ``ConsoleLevel/marking(_:)`` in it gives the level.
    ///   - timestamp: When it was written.
    public func append(source: String, stream: Stream, text: String, timestamp: Date = Date()) {
        let (level, text) = ConsoleLevel.removingMark(from: text)
        record(source: source, stream: stream, level: level, text: text, timestamp: timestamp)
    }

    /// Records a line of the app's own, and pushes it to every active subscriber.
    ///
    /// - Parameters:
    ///   - source: Which component wrote it.
    ///   - level: ``ConsoleLevel/error`` when what was asked for didn't happen, ``ConsoleLevel/warn``
    ///     when the work goes on without a part of it, ``ConsoleLevel/info`` for a step or a result.
    ///   - text: The line.
    ///   - timestamp: When it was written.
    public func append(source: String, level: ConsoleLevel, text: String, timestamp: Date = Date()) {
        record(source: source, stream: level.stream, level: level, text: text, timestamp: timestamp)
    }

    /// Runs `work` as one step: everything that `source` logs meanwhile is in a group named `label`,
    /// and a line after the group says how long it took. These are the console standard's `group`,
    /// `groupEnd`, `time` and `timeEnd`, as one call so that a group always ends.
    ///
    /// A source is a console of its own. A source whose name starts with this one and a colon, such as
    /// `deploy:<site>:build` under `deploy:<site>`, is part of it, so its lines are in the group too.
    ///
    /// - Parameters:
    ///   - label: The name of the step.
    ///   - source: Which component does it.
    ///   - others: Sources with other names that also write their part of this step.
    ///   - isolation: The caller's actor, which `work` runs on.
    ///   - work: The step.
    /// - Returns: What `work` returns.
    /// - Throws: What `work` throws.
    public func step<Result>(
        _ label: String, source: String, including others: [String] = [],
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> Result
    ) async rethrows -> Result {
        let group = await openGroup(label, source: source, others: others)
        let start = ContinuousClock.now
        do {
            let result = try await work()
            await close(group, label, source: source, after: .now - start)
            return result
        } catch {
            await close(group, label, source: source, after: .now - start)
            throw error
        }
    }

    private func openGroup(_ label: String, source: String, others: [String]) -> UInt64 {
        let id = record(
            source: source, stream: ConsoleLevel.group.stream, level: .group, text: label, timestamp: Date())
        for source in [source] + others { openGroups[source, default: []].append(id) }
        return id
    }

    /// Ends `group` by its id, and not simply the newest one, because two steps of a source can overlap.
    private func close(_ group: UInt64, _ label: String, source: String, after duration: Duration) {
        openGroups = openGroups.mapValues { $0.filter { $0 != group } }.filter { !$0.value.isEmpty }
        append(source: source, level: .timeEnd, text: "\(label): \(Self.text(for: duration))")
    }

    static func text(for duration: Duration) -> String {
        let seconds = duration / .seconds(1)
        return seconds < 1 ? "\(Int((seconds * 1000).rounded())) ms" : String(format: "%.1f s", seconds)
    }

    /// The open groups of `source` and of the sources that it is part of, oldest first.
    private func groups(around source: String) -> [UInt64] {
        guard !openGroups.isEmpty else { return [] }
        return openGroups
            .filter { source == $0.key || source.hasPrefix($0.key + ":") }
            .flatMap(\.value)
            .sorted()
    }

    @discardableResult
    private func record(
        source: String, stream: Stream, level: ConsoleLevel?, text: String, timestamp: Date
    ) -> UInt64 {
        let id = nextID
        nextID &+= 1
        let line = LogLine(
            id: id, timestamp: timestamp, source: source, stream: stream, level: level,
            groups: groups(around: source), text: text)
        buffer.append(line)
        if buffer.count > bufferCapacity {
            buffer.removeFirst(buffer.count - bufferCapacity)
        }
        for continuation in subscribers.values {
            continuation.yield(line)
        }
        return id
    }

    /// Snapshot of currently retained lines, oldest first.
    public func snapshot() -> [LogLine] {
        buffer
    }

    /// Subscribes to all future log lines. The returned `Subscription` exposes the stream and a
    /// `cancel()` method that finishes iteration — call it from cleanup paths so consumers don't
    /// hang in `for await`. Dropping the subscription also fires `onTermination` and unregisters.
    public func subscribe() -> Subscription {
        let (stream, continuation) = AsyncStream<LogLine>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removeSubscriber(id) }
        }
        return Subscription(stream: stream, continuation: continuation)
    }

    /// Number of live subscribers. Exposed for tests; not part of the public contract.
    public func subscriberCount() -> Int {
        subscribers.count
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }
}

public extension LogCenter.LogLine {
    /// The text without the color codes of a terminal, for views that show plain text.
    var plainText: String { text.removingTerminalCodes.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension String {
    /// Without ANSI control sequences. The `?` in the pattern matters: private-mode sequences (e.g.
    /// `ESC[?25l`, which hides the cursor) wouldn't be removed without it. The `#` in `\#u{1B}` puts the
    /// escape character itself in the pattern, because regular expressions don't read `\u{1B}`.
    var removingTerminalCodes: String {
        replacingOccurrences(of: #"\#u{1B}\[[0-9;?]*[A-Za-z]"#, with: "", options: .regularExpression)
    }
}

public extension Sequence where Element == LogCenter.LogLine {
    /// Filters log lines for the Debug pane:
    /// - `source`: `nil` keeps every source; otherwise an exact match.
    /// - `query`: trimmed; when non-empty, a case-insensitive substring match against the
    ///   line's source *or* text. Whitespace-only queries are treated as empty.
    func filtered(source: String?, query: String) -> [LogCenter.LogLine] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return filter { line in
            if let source, line.source != source { return false }
            if !needle.isEmpty {
                guard line.source.lowercased().contains(needle) || line.text.lowercased().contains(needle) else {
                    return false
                }
            }
            return true
        }
    }

    /// Renders the lines as plain text — one `HH:mm:ss.SSS  [source/level]  text` row each —
    /// for the Debug pane's copy-to-clipboard and save-to-file actions. The text of a line in a group
    /// starts two spaces further in, as Node prints it.
    func exportText(timestampFormat: String = "HH:mm:ss.SSS") -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = timestampFormat
        return map { line in
            "\(formatter.string(from: line.timestamp))  [\(line.source)/\(line.level.rawValue)]  \(String(repeating: "  ", count: line.groups.count))\(line.text)"
        }.joined(separator: "\n")
    }
}
