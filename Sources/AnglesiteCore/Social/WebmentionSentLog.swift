import Foundation

/// A `(source, target)` webmention pair — the unit `WebmentionSentLog` tracks and
/// `WebmentionSendCommand` sends.
public struct WebmentionTargetPair: Equatable, Sendable {
    /// The just-published page on the owner's site that mentions the target.
    public let source: URL
    /// The external URL being notified.
    public let target: URL

    /// Creates a pair; identity is exact URL equality (no normalization).
    public init(source: URL, target: URL) {
        self.source = source
        self.target = target
    }
}

/// Per-site record of `(source, target)` webmention pairs already sent successfully, persisted at
/// `Config/webmention-sent.json` — app-owned state, never committed to the site's git repo (same
/// place as `DeployedRoutesSnapshot`'s `last-deployed-routes.json`). Lets `WebmentionSendCommand`
/// skip pairs it already notified on a prior deploy, instead of re-pinging every target's
/// endpoint on every redeploy.
public struct WebmentionSentLog: Equatable, Sendable {
    /// One successfully-sent pair plus when it was sent — the timestamp is diagnostic (nothing
    /// currently expires entries; the pair alone decides dedup).
    public struct Entry: Codable, Equatable, Sendable {
        /// The owner-site page that carried the mention.
        public let source: URL
        /// The external URL that was notified.
        public let target: URL
        /// When the send succeeded (ISO 8601 on disk).
        public let sentAt: Date

        /// Memberwise creation — normally reached via ``WebmentionSentLog/recording(_:now:)``
        /// rather than directly.
        public init(source: URL, target: URL, sentAt: Date) {
            self.source = source
            self.target = target
            self.sentAt = sentAt
        }
    }

    /// Every pair recorded as sent, in recording order. Append-only via ``recording(_:now:)``.
    public let sent: [Entry]

    /// Creates a log; the empty default is the "fresh site, nothing sent yet" starting state.
    public init(sent: [Entry] = []) {
        self.sent = sent
    }

    /// On-disk filename inside the site's `Config/` directory.
    public static let filename = "webmention-sent.json"

    private struct Envelope: Codable, Sendable {
        let sent: [Entry]
    }

    /// The log's file in `configDirectory`. It has always been written compact, with unsorted
    /// keys (#2541), so it opts out of `CodableFileStore.json`'s pretty-printed, sorted-keys
    /// default; ISO 8601 dates match the default.
    private static func fileStore(in configDirectory: URL) -> CodableFileStore<Envelope> {
        .json(fileURL: configDirectory.appendingPathComponent(filename), outputFormatting: [])
    }

    /// `nil` when the file is absent or unreadable — the normal "no prior sends yet" case.
    public static func load(from configDirectory: URL) -> WebmentionSentLog? {
        guard let envelope = try? fileStore(in: configDirectory).load() else { return nil }
        return WebmentionSentLog(sent: envelope.sent)
    }

    /// Writes the log atomically; throws if `configDirectory` is missing. Losing this file is
    /// safe — the worst case is re-sending webmentions the targets already received, which the
    /// protocol treats as an update.
    public func save(to configDirectory: URL) throws {
        try Self.fileStore(in: configDirectory).saveIntoExistingDirectory(Envelope(sent: sent))
    }

    /// Pairs from `plan`'s entries not already recorded as sent. Of the source, only the path
    /// counts: a site that gets its own domain must not send its old webmentions again from the new
    /// address, because the receivers would show each one twice (#2680).
    public func pending(in plan: SocialPublishPlan.Plan) -> [WebmentionTargetPair] {
        let sentKeys = Set(sent.map { pairKey(source: $0.source, target: $0.target) })
        var result: [WebmentionTargetPair] = []
        for entry in plan.entries {
            for target in entry.webmentionTargets {
                let key = pairKey(source: entry.canonicalURL, target: target)
                if !sentKeys.contains(key) {
                    result.append(WebmentionTargetPair(source: entry.canonicalURL, target: target))
                }
            }
        }
        return result
    }

    /// A new log with `pairs` appended, all stamped with the same `now()` timestamp.
    public func recording(
        _ pairs: [WebmentionTargetPair],
        now: @escaping () -> Date = Date.init
    ) -> WebmentionSentLog {
        let timestamp = now()
        let newEntries = pairs.map { Entry(source: $0.source, target: $0.target, sentAt: timestamp) }
        return WebmentionSentLog(sent: sent + newEntries)
    }

    private func pairKey(source: URL, target: URL) -> String {
        "\(SiteAddress.pagePath(source))\n\(target.absoluteString)"
    }
}
