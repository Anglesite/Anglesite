import Foundation

/// Cloudflare-dashboard deep link for a zone's Bot Preference Sync settings (#1628, design doc
/// `docs/superpowers/specs/2026-08-23-bot-preference-sync-design.md`). Uses the dashboard's `?to=`
/// deep-link resolver with its `:account`/`:zone` placeholders — the same mechanism as
/// `WorkerDashboardLinks` — so the app never needs to know the account or zone name, only that a
/// zone exists.
///
/// Cloudflare documents this exact link for the setting (#1627, read 2026-12-22):
/// <https://developers.cloudflare.com/bots/additional-configurations/managed-robots-txt/>.
/// The link opens Security ▸ Settings, not the setting itself. From there the owner filters by
/// "Bot traffic", opens "AI Crawler and Agent access policies" (named "Configure AI bot policies"
/// before 2026-11-04) and turns on "Enable Bot Preference Sync". `ContentLicensingTab` spells out
/// those steps, so update its text when Cloudflare renames them again.
public enum BotPreferenceSyncDashboardLinks {
    /// `zoneID` isn't interpolated today (the `:zone` placeholder is filled in by the dashboard
    /// itself from account context), but is part of the signature so a future path that does need
    /// it (a deep link straight to the policies, say) doesn't require a call-site change.
    public static func settingsURL(zoneID: String) -> URL {
        URL(string: "https://dash.cloudflare.com/?to=/:account/:zone/security/settings")!
    }
}
