import Foundation

/// Whether apps that can't bind their sign-in to one device may use the site's posting and reading
/// endpoints (#2686).
///
/// The site's IndieAuth server gives every app a token that is bound to a key of that app (DPoP), so
/// a copied token is useless. Most IndieWeb apps, such as Quill, can't make such a token and are
/// refused. With this setting on, they get a plain Bearer token for Micropub and Microsub, which
/// works for whoever holds it until it ends or is revoked. So it is off unless the owner turns it on.
///
/// The value is the time at which the owner turned it on. The Worker revokes the Bearer tokens from
/// before that time, so a copied one doesn't work again when the owner turns the setting off, to stop
/// it, and later on again.
///
/// Stored as one ``configKey`` line in `.site-config`, like `AP_USERNAME`: git-visible and editable
/// outside the app.
public enum PostingAppAccess {
    /// The `.site-config` key, and the name of the Worker var it becomes. Must stay in step with
    /// `bearerTokensSince` in `Resources/Template/worker/worker.ts`.
    public static let configKey = "INDIEAUTH_BEARER_TOKENS_SINCE"

    /// Since when the site at `siteDirectory` lets those apps in, or `nil` when it keeps them out.
    public static func bearerTokensSince(siteDirectory: URL) -> String? {
        bearerTokensSince(in: (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? "")
    }

    /// Since when `.site-config`-formatted `contents` lets those apps in, as `2026-12-23T23:45:00Z`.
    /// `nil` for any other form, which the Worker would refuse too.
    public static func bearerTokensSince(in contents: String) -> String? {
        // "\r\n" is one Character in Swift, so a CRLF file would otherwise read as a single line.
        let contents = contents.replacingOccurrences(of: "\r\n", with: "\n")
        guard let value = SiteConfigFile.value(forKey: configKey, in: contents)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let date = ISO8601Timestamp.date(from: value), ISO8601Timestamp.string(from: date) == value
        else { return nil }
        return value
    }

    /// `contents` with the setting on from `now`, or without its line when it is off. A setting that
    /// is already on keeps its time.
    public static func setting(_ isAllowed: Bool, in contents: String, now: Date = Date()) -> String {
        guard isAllowed != (bearerTokensSince(in: contents) != nil) else { return contents }
        return isAllowed
            ? SiteConfigFile.upsert([(configKey, ISO8601Timestamp.string(from: now))], into: contents)
            : SiteConfigFile.remove([configKey], from: contents)
    }
}
