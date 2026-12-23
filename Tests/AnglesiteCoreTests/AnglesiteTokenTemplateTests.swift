import Testing
import Foundation
@testable import AnglesiteCore

struct AnglesiteTokenTemplateTests {
    @Test("the template keeps every permission the old Workers-deploy template had")
    func supersetOfDeployTemplate() {
        let keys = Set(AnglesiteTokenTemplate.permissionGroups.map(\.key))
        for legacy in ["workers_routes", "workers_scripts", "workers_kv_storage", "workers_tail", "workers_r2"] {
            #expect(keys.contains(legacy))
        }
    }

    @Test("the template covers the new integration surface")
    func coversNewServices() {
        let keys = Set(AnglesiteTokenTemplate.permissionGroups.map(\.key))
        for needed in ["d1", "zone_settings", "dns", "zone_waf", "response_compression",
                       "challenge_widgets", "email_routing_rule", "email_routing_address",
                       "zaraz", "page_shield", "analytics", "registrar_domains", "ai_search"] {
            #expect(keys.contains(needed), "missing permission group: \(needed)")
        }
    }

    /// #1853: `GET /accounts` (what `wrangler deploy` and this app's own account-id lookups both
    /// need to resolve which Cloudflare account to publish under) requires this permission — a
    /// token scoped only to the deploy set above authenticates but can't enumerate accounts.
    @Test("the template includes Account Settings: Read so a token can resolve its account")
    func includesAccountSettingsRead() {
        #expect(AnglesiteTokenTemplate.permissionGroups.contains { $0.key == "account_settings" && $0.type == "read" })
    }

    @Test("createTokenURL lands on the dashboard token page with name + permission pre-fill")
    func urlShape() throws {
        let components = try #require(URLComponents(url: AnglesiteTokenTemplate.createTokenURL,
                                                    resolvingAgainstBaseURL: false))
        #expect(components.host == "dash.cloudflare.com")
        #expect(components.path == "/profile/api-tokens")
        let items = components.queryItems ?? []
        #expect(items.contains { $0.name == "name" && $0.value == "Anglesite" })
        let permissions = items.first { $0.name == "permissionGroupKeys" }?.value ?? ""
        #expect(permissions.contains(#""key":"workers_scripts""#))
        #expect(permissions.contains(#"{"key":"registrar_domains","type":"admin"}"#))
    }

    /// Bot Fight Mode's endpoint accepts only the Bot Management permissions, and Harden turns the
    /// mode on, so Read isn't enough.
    @Test("Bot Management is requested with write access, for Bot Fight Mode")
    func botManagementIsRequested() {
        #expect(AnglesiteTokenTemplate.permissionGroups.contains { $0.key == "bot_management" && $0.type == "edit" })
        #expect(AnglesiteTokenTemplate.oauthScope.split(separator: " ").contains("bot-management.write"))
    }

    /// #2547: these keys filled in nothing on the live token form, so the prefill must not use them.
    @Test("the template doesn't use the keys the live token form dropped")
    func noDroppedKeys() {
        let keys = Set(AnglesiteTokenTemplate.permissionGroups.map(\.key))
        for dropped in ["email_routing_rules", "email_routing_addresses", "registrar"] {
            #expect(!keys.contains(dropped), "the token form drops \(dropped)")
        }
    }

    @Test("oauthScope space-joins each permission group's OAuth scope ID in order, no duplicates")
    func oauthScopeMatchesPermissionGroups() {
        let scopes = AnglesiteTokenTemplate.oauthScope.split(separator: " ").map(String.init)
        let expected = AnglesiteTokenTemplate.permissionGroups
            .compactMap { AnglesiteTokenTemplate.oauthScopeIDs[$0.key] }
        #expect(scopes == expected)
        #expect(Set(scopes).count == scopes.count)
    }

    /// #1826 / #2536: Cloudflare's OAuth scopes are dotted IDs (`workers-routes.write`), not the
    /// token form's keys. Sending `workers_routes` failed every sign-in with `invalid_scope`.
    @Test("oauthScope sends OAuth scope IDs, never token-form keys")
    func oauthScopeUsesOAuthVocabulary() {
        let scopes = AnglesiteTokenTemplate.oauthScope.split(separator: " ").map(String.init)
        #expect(scopes.contains("workers-routes.write"))
        #expect(scopes.contains("workers-tail.read"))
        #expect(scopes.contains("registrar-domains.admin"))
        for scope in scopes {
            #expect(scope.contains("."), "not an OAuth scope ID: \(scope)")
            #expect(!scope.contains("_"), "not an OAuth scope ID: \(scope)")
        }
    }

    /// Every OAuth scope ID maps a key that's actually in the template, and every key but
    /// `page_shield` (no matching OAuth scope) has one, so a new key can't skip the OAuth side.
    @Test("oauthScopeIDs covers every permission group except page_shield, and nothing else")
    func oauthScopeIDsCoverTheTemplate() {
        let keys = AnglesiteTokenTemplate.permissionGroups.map(\.key)
        #expect(Set(AnglesiteTokenTemplate.oauthScopeIDs.keys) == Set(keys).subtracting(["page_shield"]))
    }

    /// The ID was copied from Cloudflare's scope list on Dec 22, 2026 (named Workers AI Read there).
    /// Running a model needs no more than Read.
    @Test("Workers AI is requested with read access")
    func workersAIIsRequested() {
        #expect(AnglesiteTokenTemplate.permissionGroups.contains { $0.key == "ai" && $0.type == "read" })
        #expect(AnglesiteTokenTemplate.oauthScope.split(separator: " ").contains("ai.read"))
    }

    /// #1266: the registered OAuth client allows `artifacts.write`, and the live token form fills in
    /// the key, so both the token and sign-in request it.
    @Test("artifactsPermissionGroup is in the token template and the OAuth scope")
    func artifactsPermissionGroupIsRequested() throws {
        let group = AnglesiteTokenTemplate.artifactsPermissionGroup
        #expect(group.key == "artifacts")
        #expect(group.type == "edit")
        #expect(AnglesiteTokenTemplate.permissionGroups.contains { $0 == group })
        let components = try #require(URLComponents(url: AnglesiteTokenTemplate.createTokenURL,
                                                     resolvingAgainstBaseURL: false))
        let permissions = components.queryItems?.first { $0.name == "permissionGroupKeys" }?.value ?? ""
        #expect(permissions.contains(#"{"key":"artifacts","type":"edit"}"#))
        let scopes = AnglesiteTokenTemplate.oauthScope.split(separator: " ").map(String.init)
        #expect(scopes.contains("artifacts.write"))
    }

    /// #2095 / #2536: the Observability key was verified against the live token form, and its
    /// OAuth scope ID against Cloudflare's scope list, so both the token and sign-in request it.
    @Test("observabilityPermissionGroup is in the token template and the OAuth scope")
    func observabilityPermissionGroupIsRequested() throws {
        let group = AnglesiteTokenTemplate.observabilityPermissionGroup
        #expect(group.key == "observability")
        #expect(group.type == "edit")
        #expect(AnglesiteTokenTemplate.permissionGroups.contains { $0 == group })
        let components = try #require(URLComponents(url: AnglesiteTokenTemplate.createTokenURL,
                                                     resolvingAgainstBaseURL: false))
        let permissions = components.queryItems?.first { $0.name == "permissionGroupKeys" }?.value ?? ""
        #expect(permissions.contains(#"{"key":"observability","type":"edit"}"#))
        let scopes = AnglesiteTokenTemplate.oauthScope.split(separator: " ").map(String.init)
        #expect(scopes.contains("observability.write"))
    }
}
