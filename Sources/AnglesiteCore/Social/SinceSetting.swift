import Foundation

/// A setting in `.site-config` whose value is the time at which the owner turned it on, so that the
/// Worker can end what it gave out before that time. No line means that it is off.
///
/// The value is git-visible and editable outside the app, so any other form than
/// `2026-12-23T23:45:00Z` reads as off, which is how `settingSince` in
/// `Resources/Template/worker/worker.ts` reads it too.
struct SinceSetting: Sendable {
    /// The `.site-config` key, and the name of the Worker var it becomes.
    let key: String

    /// Since when the setting is on for the site at `siteDirectory`, or `nil` when it is off.
    func since(siteDirectory: URL) -> String? {
        since(in: (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? "")
    }

    /// Since when the setting is on in `.site-config`-formatted `contents`.
    func since(in contents: String) -> String? {
        // "\r\n" is one Character in Swift, so a CRLF file would otherwise read as a single line.
        let contents = contents.replacingOccurrences(of: "\r\n", with: "\n")
        guard let value = SiteConfigFile.value(forKey: key, in: contents)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let date = ISO8601Timestamp.date(from: value), ISO8601Timestamp.string(from: date) == value
        else { return nil }
        return value
    }

    /// `contents` with the setting on from `now`, or without its line when it is off. A setting that
    /// is already on keeps its time.
    func setting(_ isOn: Bool, in contents: String, now: Date) -> String {
        guard isOn != (since(in: contents) != nil) else { return contents }
        return isOn
            ? SiteConfigFile.upsert([(key, ISO8601Timestamp.string(from: now))], into: contents)
            : SiteConfigFile.remove([key], from: contents)
    }
}
