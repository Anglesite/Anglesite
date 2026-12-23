import Foundation

/// The single "Anglesite" Cloudflare API token: one custom template carrying every permission the
/// app can use across deploy, harden, and the integration wizards (spec:
/// docs/superpowers/specs/2026-07-04-cloudflare-free-services-integration-design.md §4).
///
/// The dashboard pre-fill query params are undocumented; if Cloudflare changes the schema the link
/// still lands on the token page and the prompt tells the user to fall back to at least the built-in
/// Edit Cloudflare Workers permissions, so deploy keeps working and feature wizards re-prompt for the
/// rest, so the flow degrades rather than breaks (verified pre-fill behavior last on 2026-06-16 for
/// the original five groups).
public enum AnglesiteTokenTemplate {
    /// The token's display name, pre-filled into the dashboard form so the owner can recognize —
    /// and later audit or revoke — the app's token among any others on their account.
    public static let tokenName = "Anglesite"

    /// Dashboard permission-group keys with their access level. Order is display order.
    ///
    /// Every key was checked against the live token-creation form, and fills in: the first 20 on
    /// Dec 18, 2026 (#2547), later ones on the date beside them. The dashboard matches a key to a
    /// permission group's label minus its access suffix (`email_routing_rule_write` →
    /// `email_routing_rule` + `edit`), and drops any other key quietly, so check a new key on the
    /// live form. Harden's Zstandard write targets the `http_response_compression` ruleset phase,
    /// which is governed by the Response Compression permission group, not `zone_waf`; and Page
    /// Shield needs write access because Harden enables the script monitor via a `PUT`, not just
    /// reads its state.
    public static let permissionGroups: [(key: String, type: String)] = [
        // Deploy (the original "Edit Cloudflare Workers" set), plus Account Settings: Read
        // (#1853) — `wrangler deploy` (and this app's own account-id lookups, e.g.
        // `HTTPCloudflareClient.accountID`) call `GET /accounts` to resolve which account to
        // publish under, and that call 401s without this permission even though the rest of the
        // token authenticates fine. Cloudflare's own built-in "Edit Cloudflare Workers" template
        // — the fallback this app's token prompt suggests when the pre-fill doesn't take — omits
        // it too, so a token created either way used to authenticate but fail at the very last
        // step of a deploy with a cryptic "Failed to automatically retrieve account IDs" error.
        ("account_settings", "read"),
        ("workers_routes", "edit"),
        ("workers_scripts", "edit"),
        ("workers_kv_storage", "edit"),
        ("workers_tail", "read"),
        ("workers_r2", "edit"),
        ("d1", "edit"),
        // Harden + zone state
        ("zone_settings", "edit"),
        ("dns", "edit"),
        ("zone_waf", "edit"),
        // Bot Fight Mode: `GET` and `PUT /zones/{id}/bot_management` accept no other permission.
        // Checked on Dec 22, 2026: the key fills in Bot Management: Edit on the live form, and the
        // registered OAuth client allows `bot-management.write`. A sign-in or token made before
        // that doesn't have it until the owner connects Cloudflare again.
        ("bot_management", "edit"),
        ("response_compression", "edit"),
        ("page_shield", "edit"),
        ("analytics", "read"),
        // Integration wizards (slices 1, 2, 5, 7)
        ("challenge_widgets", "edit"),
        // Singular keys: the plural `email_routing_rules`/`email_routing_addresses` filled in
        // nothing (#2547).
        ("email_routing_rule", "edit"),
        ("email_routing_address", "edit"),
        ("zaraz", "edit"),
        // Registrar: Domains has Read and Admin levels, no Edit. Buy a Domain needs Admin.
        ("registrar_domains", "admin"),
        ("ai_search", "edit"),
        // Worker error reports (#2095): the Notifications webhook, alert policy and Workers Issues
        // automation. Verified Dec 17, 2026: the key fills in Observability: Edit on the live form.
        observabilityPermissionGroup,
        // Keep a Copy on Cloudflare (#1266). Checked on Dec 22, 2026.
        artifactsPermissionGroup,
        // The assistant on Workers AI. Read is enough to run a model. The key is `ai`, although the
        // form shows "Workers AI": `workers_ai` fills in nothing. Checked on the live form Dec 22, 2026.
        ("ai", "read"),
    ]

    /// The OAuth scope ID for each ``permissionGroups`` key. Cloudflare's OAuth scopes are a
    /// separate vocabulary from the token form's keys, and the IDs don't follow one pattern
    /// (`challenge_widgets` is `challenge-widgets.write`, named Turnstile Sites Write; `zaraz` is
    /// `zaraz.write`, named Zaraz Admin). Copy a new ID from Cloudflare's List OAuth scopes
    /// endpoint (`GET /client/v4/oauth/scopes`); don't derive it from a name or label. These were
    /// matched by permission name on Dec 18, 2026 (#2536). Sending the token form's keys failed
    /// every sign-in with `invalid_scope` (#1826).
    ///
    /// `page_shield` has no entry. The OAuth Page Shield scopes are `page.shield`,
    /// `page-shield.read`, `domain-page.shield` and `domain-page-shield.read`, and none of them is
    /// needed: Cloudflare's API schema accepts Zone Settings Write (`zone-settings.write`, above)
    /// for both `GET` and `PUT /zones/{id}/page_shield`, the two calls Harden makes. When a key
    /// changes here, update `CloudflareOAuthSignInView.accessExplanation` too, so the consent text
    /// stays true.
    static let oauthScopeIDs: [String: String] = [
        "account_settings": "account-settings.read",
        "workers_routes": "workers-routes.write",
        "workers_scripts": "workers-scripts.write",
        "workers_kv_storage": "workers-kv-storage.write",
        "workers_tail": "workers-tail.read",
        "workers_r2": "workers-r2.write",
        "d1": "d1.write",
        "zone_settings": "zone-settings.write",
        "dns": "dns.write",
        "zone_waf": "zone-waf.write",
        "bot_management": "bot-management.write",
        "response_compression": "response-compression.write",
        "analytics": "analytics.read",
        "challenge_widgets": "challenge-widgets.write",
        "email_routing_rule": "email-routing-rule.write",
        "email_routing_address": "email-routing-address.write",
        "zaraz": "zaraz.write",
        "registrar_domains": "registrar-domains.admin",
        "ai_search": "ai-search.write",
        "observability": "observability.write",
        "artifacts": "artifacts.write",
        "ai": "ai.read",
    ]

    /// The Artifacts permission group (#1266), for keeping a copy of a site in the owner's
    /// Cloudflare account. The registered OAuth client has allowed its scope, `artifacts.write`,
    /// since Dec 22, 2026, and the key was checked against the live token-creation form the same
    /// day. A sign-in made before this was requested reads as "Artifacts not available"
    /// (``ArtifactsGitAccess/isAvailable()``) until the owner signs in again: a refresh keeps the
    /// scopes of the first sign-in.
    public static let artifactsPermissionGroup: (key: String, type: String) = ("artifacts", "edit")

    /// The Observability permission group (#2095). "Observability Write" alone covers all three
    /// objects ``WorkerIssuesAutomationProvisioner`` makes (notification webhook, notification
    /// policy, Workers Issues automation), per Cloudflare's API schema. The key was checked
    /// against the live token-creation form on Dec 17, 2026 (#2536). Its OAuth scope is
    /// `observability.write`.
    public static let observabilityPermissionGroup: (key: String, type: String) = ("observability", "edit")

    /// The OAuth `scope` string: the OAuth scope ID of every permission group above that has one
    /// (see `oauthScopeIDs`), in the same order, space-joined per OAuth's multi-scope convention.
    /// The registered OAuth client must allow every one of these, or Cloudflare refuses the whole
    /// sign-in.
    public static var oauthScope: String {
        permissionGroups.compactMap { oauthScopeIDs[$0.key] }.joined(separator: " ")
    }

    /// The dashboard deep link that pre-fills the whole template: name, all accounts/zones (the
    /// one token must cover every site the owner deploys), and ``permissionGroups`` encoded as a
    /// JSON array in a query param. Built with `URLComponents` so that JSON payload is
    /// percent-escaped rather than hand-assembled. See the type-level note for what happens if
    /// Cloudflare stops honoring these undocumented params.
    public static var createTokenURL: URL {
        let permissions = "[" + permissionGroups
            .map { #"{"key":"\#($0.key)","type":"\#($0.type)"}"# }
            .joined(separator: ",") + "]"
        var components = URLComponents(string: "https://dash.cloudflare.com/profile/api-tokens")!
        components.queryItems = [
            URLQueryItem(name: "name", value: tokenName),
            URLQueryItem(name: "accountId", value: "*"),
            URLQueryItem(name: "zoneId", value: "all"),
            URLQueryItem(name: "permissionGroupKeys", value: permissions),
        ]
        return components.url!
    }
}
