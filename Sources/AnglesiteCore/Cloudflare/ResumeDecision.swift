import Foundation

/// What resuming publishing does after going back (#2213, design doc §4, slice 4): resume at
/// once, or ask the owner one question about their newer work first. Publish Site asks the same
/// question while publishing is paused after going back (#2486); there, `resume` means publish.
///
/// The question is about the site, not files ("The app advises; it does not delegate the
/// decision"): the live site shows an earlier version, and the site's files hold newer work. The
/// owner either publishes that work, or keeps the earlier version and edits from there.
public enum ResumeDecision: Equatable, Sendable {
    /// Nothing to decide: resume publishing.
    case resume
    /// Ask first. `restoring` is the commit "Keep … and edit from there" puts the site's files
    /// back to, or `nil` when that choice isn't offered (the version gone back to has no recorded
    /// commit). `liveVersionDate` is when the version visitors see was published.
    case ask(liveVersionDate: Date, restoring: String?)

    /// - Parameters:
    ///   - entries: The site's publish history, oldest first.
    ///   - hasNewerWork: Whether the site's files differ from the commit the live version was
    ///     built from: `nil` when that couldn't be checked (no recorded commit, or the repository
    ///     couldn't be read), which asks rather than risk publishing over the earlier version.
    public static func decide(entries: [PublishHistoryEntry], hasNewerWork: Bool?) -> ResumeDecision {
        // Only a go-back leaves the site behind its files. A plain pause resumes as it paused.
        guard EarlierVersions.isGoneBack(in: entries), let newest = entries.last,
              let live = EarlierVersions.liveVersion(in: entries)
        else { return .resume }
        if hasNewerWork == false { return .resume }
        return .ask(liveVersionDate: live.publishedAt, restoring: newest.sourceCommit)
    }
}
