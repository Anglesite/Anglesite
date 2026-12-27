import Foundation

/// What Mastodon apps, such as Ice Cubes, may do with the site's Fediverse account beyond reading it,
/// and the key for the notifications they get.
///
/// The Mastodon API (#2687) only reads the account unless the owner turns on ``configKey``. With it,
/// an app that the owner approves can also post, reply, follow, report, block accounts or whole
/// servers, and change the profile. Such a post is on the Fediverse only: the site's own posts are
/// files in its repository, which the Worker can't write.
///
/// The value is the time at which the owner turned it on. Most apps ask for all access at every
/// sign-in, and the approval page said that they could only read while this was off. So at the first
/// request with a new value the Worker signs those apps out, and the owner approves each one again.
public enum MastodonAppAccess {
    /// The `.site-config` key, and the name of the Worker var it becomes. Must stay in step with
    /// `hasMastodonWrites` in `Resources/Template/worker/worker.ts`.
    public static let configKey = "MASTODON_API_WRITES_SINCE"
    /// The Worker secret with the key that signs notifications to the apps.
    static let pushKeyName = "WEB_PUSH_KEY"

    private static let since = SinceSetting(key: configKey)

    /// Since when the site at `siteDirectory` lets apps make changes, or `nil` when they only read.
    public static func writesSince(siteDirectory: URL) -> String? {
        since.since(siteDirectory: siteDirectory)
    }

    /// Since when `.site-config`-formatted `contents` lets apps make changes, as
    /// `2026-12-23T23:45:00Z`. `nil` for any other form, which the Worker would refuse too.
    public static func writesSince(in contents: String) -> String? {
        since.since(in: contents)
    }

    /// `contents` with the setting on from `now`, or without its line when it is off. A setting that
    /// is already on keeps its time.
    public static func setting(_ isAllowed: Bool, in contents: String, now: Date = Date()) -> String {
        since.setting(isAllowed, in: contents, now: now)
    }

    /// The site's key for notifications, a P-256 private JWK, made once. Each app keeps the public
    /// half from when it signed in, so a new key ends the notifications of every app.
    static func pushKey(siteID: String, secretStore: any SecretStore) throws -> String {
        let account = SecretAccounts.webPushKey(siteID: siteID)
        if let existing = try secretStore.read(account: account), !existing.isEmpty { return existing }
        let key = try SolidOidcKeyProvisioning.generateSigningKeyJWK()
        try secretStore.write(key, account: account)
        return key
    }
}
