import Foundation

/// Whether apps that can't bind their sign-in to one device may use the site's posting and reading
/// endpoints (#2686).
///
/// The site's IndieAuth server gives every app a token that is bound to a key of that app (DPoP), so
/// a copied token is useless. Most IndieWeb apps, such as Quill, can't make such a token and are
/// refused. With this setting on, they get a plain Bearer token for Micropub and Microsub, which
/// works for whoever holds it until it ends or is revoked. So it is off unless the owner turns it on.
///
/// Stored as one ``configKey`` line in `.site-config`, like `AP_USERNAME`: git-visible and editable
/// outside the app.
public enum PostingAppAccess {
    /// The `.site-config` key, and the name of the Worker var it becomes. Must stay in step with
    /// `acceptsBearerTokens` in `Resources/Template/worker/worker.ts`.
    public static let configKey = "INDIEAUTH_BEARER_TOKENS"

    /// Whether the site at `siteDirectory` lets those apps in.
    public static func allowsBearerTokens(siteDirectory: URL) -> Bool {
        allowsBearerTokens(in: (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? "")
    }

    /// Whether `.site-config`-formatted `contents` lets those apps in. Only `true` does.
    public static func allowsBearerTokens(in contents: String) -> Bool {
        // "\r\n" is one Character in Swift, so a CRLF file would otherwise read as a single line.
        let contents = contents.replacingOccurrences(of: "\r\n", with: "\n")
        return SiteConfigFile.value(forKey: configKey, in: contents)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
    }

    /// `contents` with the setting on, or without its line when it is off.
    public static func setting(_ isAllowed: Bool, in contents: String) -> String {
        guard isAllowed != allowsBearerTokens(in: contents) else { return contents }
        return isAllowed
            ? SiteConfigFile.upsert([(configKey, "true")], into: contents)
            : SiteConfigFile.remove([configKey], from: contents)
    }
}
