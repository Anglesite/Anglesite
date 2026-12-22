import Foundation

/// The site's "Moved from" list (#2568): the owner's old Fediverse accounts, which the site's own
/// actor names in `alsoKnownAs`.
///
/// Mastodon moves an account's followers only when the new account already lists the old one there,
/// and each follower's server repeats that check. So the list holds each old account's actor IRI
/// exactly as its server writes it, never the `@name@host` handle the owner typed —
/// ``CommunityActorResolver/resolveActorID(_:)`` turns one into the other.
///
/// Stored as one comma-separated ``configKey`` line in `.site-config`, like `AP_USERNAME` and
/// `AP_ICON`: git-visible and editable outside the app. Reading keeps every entry, even one the app
/// would not have written, so an edit here never drops a line someone typed by hand. The Worker
/// ignores an unusable entry when it serves the actor (`worker.ts`'s `resolveAlsoKnownAs`).
public enum MovedFromAccounts {
    /// The `.site-config` key, and the name of the Worker var it becomes.
    public static let configKey = "AP_ALSO_KNOWN_AS"

    /// The old accounts listed for the site at `siteDirectory`; empty when there are none.
    public static func load(siteDirectory: URL) -> [String] {
        entries(in: (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? "")
    }

    /// The old accounts listed in `.site-config`-formatted `contents`, in order, without blanks or
    /// repeats.
    public static func entries(in contents: String) -> [String] {
        // "\r\n" is one Character in Swift, so a CRLF file would otherwise read as a single line.
        let contents = contents.replacingOccurrences(of: "\r\n", with: "\n")
        guard let value = WebsiteAnalyticsAsset.configValue(configKey, in: contents) else { return [] }
        var seen: Set<String> = []
        return value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Whether the app may add `actor` to the list: an absolute `https` IRI with no spaces, and no
    /// comma, which would split it in two. A legal IRI can hold a comma, but it can't be escaped
    /// here: peers compare IRIs as exact strings.
    public static func canList(_ actor: String) -> Bool {
        guard let url = URL(string: actor), url.scheme?.lowercased() == "https", url.host?.isEmpty == false
        else { return false }
        return !actor.contains(",") && !actor.contains(where: \.isWhitespace)
            && WorkerComposition.isSafeTomlStringValue(actor)
    }

    /// `contents` with `actor` added to the end of the list; unchanged when it is already there or
    /// ``canList(_:)`` refuses it.
    public static func adding(_ actor: String, to contents: String) -> String {
        let current = entries(in: contents)
        guard canList(actor), !current.contains(actor) else { return contents }
        return writing(current + [actor], to: contents)
    }

    /// `contents` without `entry`, and without the whole ``configKey`` line once the list is empty;
    /// unchanged when `entry` isn't listed.
    public static func removing(_ entry: String, from contents: String) -> String {
        let current = entries(in: contents)
        guard current.contains(entry) else { return contents }
        return writing(current.filter { $0 != entry }, to: contents)
    }

    private static func writing(_ entries: [String], to contents: String) -> String {
        // `configValue` reads an indented line, but `SiteConfigFile` finds a line only at its first
        // column. Without this, a hand-indented list could not be edited, and an added account
        // would go into a second line that is never read.
        let contents = contents.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix("\(configKey)=") ? trimmed : String(line)
            }
            .joined(separator: "\n")
        return entries.isEmpty
            ? SiteConfigFile.remove([configKey], from: contents)
            : SiteConfigFile.upsert([(configKey, entries.joined(separator: ","))], into: contents)
    }
}
