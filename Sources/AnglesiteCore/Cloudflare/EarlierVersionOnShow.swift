import Foundation

/// A site that visitors see at an earlier version while its files hold, or may hold, newer work:
/// the owner went back and publishing is still paused. Publishing now replaces the version they
/// chose, so a publish from outside the site's window says so first (#2604), as Publish Site does
/// in it (#2486).
public struct EarlierVersionOnShow: Equatable, Sendable {
    /// When the version visitors see was published.
    public let publishedAt: Date
    /// Whether the site's files were checked and do hold newer work; `false` when they couldn't
    /// be, so the text doesn't claim more than the app knows.
    public let newerWorkConfirmed: Bool

    public init(publishedAt: Date, newerWorkConfirmed: Bool) {
        self.publishedAt = publishedAt
        self.newerWorkConfirmed = newerWorkConfirmed
    }

    /// Reads whether the site is at an earlier version, by the same rule as Publish Site
    /// (``ResumeDecision``). `nil` when a publish replaces nothing the owner chose: publishing
    /// isn't paused, the owner didn't go back, or there's no newer work.
    ///
    /// Reads `Source/` and `Config/`, so call it with access to the package.
    public static func read(sourceDirectory: URL, configDirectory: URL) async -> EarlierVersionOnShow? {
        guard InvisiblePublishQueue.isPublishingPaused(configDirectory: configDirectory) else { return nil }
        let entries = await PublishHistoryStore(configDirectory: configDirectory).entries()
        var hasNewerWork: Bool?
        #if canImport(Darwin)
        if EarlierVersions.isGoneBack(in: entries), let commit = entries.last?.sourceCommit {
            hasNewerWork = await SourceRestore.hasNewerWork(siteDirectory: sourceDirectory, than: commit)
        }
        #endif
        guard case .ask(let date, _) = ResumeDecision.decide(entries: entries, hasNewerWork: hasNewerWork)
        else { return nil }
        return EarlierVersionOnShow(publishedAt: date, newerWorkConfirmed: hasNewerWork == true)
    }

    /// What Siri and Shortcuts ask before they publish `siteName`.
    public func confirmation(siteName: String, now: Date = .now) -> String {
        let have = newerWorkConfirmed ? "have" : "may have"
        return "\(siteName) is showing the version from \(when(now: now)). You \(have) newer changes that aren't on it, and publishing replaces that version. Publish \(siteName)?"
    }

    /// What a script is told instead of publishing `siteName`: no one may be there to ask.
    public func refusal(siteName: String, now: Date = .now) -> String {
        "\(siteName) is showing the version from \(when(now: now)), and publishing would replace it. Nothing was published. Open \(siteName) in Anglesite and choose Publish Site there."
    }

    /// The weekday within the last week, and the date before that, as the app's own question says it.
    private func when(now: Date) -> String {
        now.timeIntervalSince(publishedAt) < 6 * 24 * 60 * 60
            ? publishedAt.formatted(.dateTime.weekday(.wide))
            : publishedAt.formatted(.dateTime.month(.wide).day())
    }
}
