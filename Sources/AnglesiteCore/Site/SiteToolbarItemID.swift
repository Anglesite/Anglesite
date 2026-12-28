import Foundation

/// Stable identifiers for the site window's customizable toolbar items (#519).
///
/// These raw values are API: macOS persists each user's toolbar customization keyed by them, so
/// renaming one silently discards every user's saved layout. `SiteToolbarItemIDTests` freezes the
/// full set — change a raw value only with a deliberate migration story.
///
/// Lives in AnglesiteCore (not the app target) solely so CI's SwiftPM test suites can enforce the
/// freeze; hosted app-target tests don't run on CI (see CLAUDE.md "Build").
public enum SiteToolbarItemID: String, CaseIterable, Sendable {
    case graph
    case backup
    case audit
    case openInBrowser
    case harden
    /// Domain config drift audit + reconcile (#1171): declared `anglesite.json` vs live Cloudflare.
    case domainConfigAudit
    /// Cloudflare Agent Readiness score for the deployed site (#1248).
    case agentReadiness
    case onionRouting
    case aiSearch
    case domain
    case integration
    case siriReadiness
    case relatedPages
    /// Non-MAS builds only; the id stays reserved on MAS so layouts roam across build flavors.
    case github
    case deploy
    case chat
    case inspector
    /// Toggles the native WYSIWYG block palette source list (#1588 Task 20).
    case wysiwygPalette
    case styleGuide
    /// iCloud sync status badge (#881) — synced/syncing/waiting-for-iCloud/needs-attention.
    case sync
    /// Open GitHub security advisories + Dependabot alerts badge (#975).
    case securityReports
    /// The `+` content-creation menu (#714 v2 slice 3): New Page…/New Post…/New Collection
    /// Entry…, joined later by a Blocks section (slice 4).
    case insert
    /// Toggles the Website inspector (Document analog, #714 v2 slice 1/3) — mutually exclusive
    /// with `inspector` (the selection/Format-analog inspector).
    case websiteInspector
    /// Whether the owner's work is saved: Saved, Edited, Saving…, Couldn't save
    /// (#2289). Sits just before `publishStatus`, so the default toolbar reads "is my work saved?"
    /// then "what do visitors see?".
    case saveStatus
    /// Whether visitors see the latest changes: Live, Changes waiting, Publishing…, Waiting for
    /// connection, Not published, Couldn't publish (#2212).
    case publishStatus
    /// Toggles the setup task list (#2370 follow-up): Hosting, Address, Email and how far along
    /// each is. Default-visible so a first-time owner finds the list without the View menu.
    /// The SwiftUI toolbar puts it next to the two inspector toggles. The AppKit shell orders its
    /// defaults by `allCases`, so there it comes after `publishStatus`; the two inspector
    /// toggles are already apart there too. Accepted for now, rather than an explicit AppKit order.
    case setupTasks
    /// What a first visit to the page in the preview downloads, and whether it runs JavaScript
    /// (#2170). Renders nothing until the site has been published or audited once.
    /// The SwiftUI toolbar puts it next to `publishStatus`. In the AppKit shell it comes last, after
    /// `setupTasks`, for the same reason and accepted the same way.
    case pageWeight
    /// Shows the preview in the Mac's mode, in light, or in dark. A view setting: the site itself
    /// doesn't change, and no site gets a switch of its own by default.
    /// The SwiftUI toolbar puts it next to `openInBrowser`. In the AppKit shell it comes last, for
    /// the same reason as `setupTasks` and accepted the same way.
    case previewAppearance

    /// Whether this item starts in the toolbar's curated default set, vs. hidden in the palette
    /// until a user adds it via View ▸ Customize Toolbar… (#510). `SiteWindow` drives each item's
    /// `.defaultCustomization(_:)` modifier from this property rather than hardcoding `.hidden`
    /// per call site, so `SiteToolbarItemIDTests` can pin the default/hidden split in CI — a gap
    /// the #714 v2 slice 3 review flagged: nothing previously caught a PR that dropped or forgot
    /// a `.defaultCustomization(.hidden)` line.
    public var isDefaultVisible: Bool {
        switch self {
        case .graph, .backup, .audit, .harden, .domainConfigAudit, .agentReadiness, .onionRouting,
             .aiSearch, .domain, .integration, .siriReadiness, .relatedPages, .github, .styleGuide:
            return false
        case .openInBrowser, .insert, .deploy, .chat, .inspector, .wysiwygPalette, .sync,
             .securityReports, .websiteInspector, .saveStatus, .publishStatus, .setupTasks, .pageWeight,
             .previewAppearance:
            return true
        }
    }
}
