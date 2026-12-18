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
                       "challenge_widgets", "email_routing_rules", "email_routing_addresses",
                       "zaraz", "page_shield", "analytics", "registrar", "ai_search"] {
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
        #expect(permissions.contains(#""key":"registrar""#))
    }

    @Test("oauthScope space-joins every permission group key except token-only ones, no duplicates")
    func oauthScopeMatchesPermissionGroups() {
        let scopeKeys = AnglesiteTokenTemplate.oauthScope.split(separator: " ").map(String.init)
        let expected = AnglesiteTokenTemplate.permissionGroups.map(\.key)
            .filter { !AnglesiteTokenTemplate.tokenOnlyKeys.contains($0) }
        #expect(scopeKeys == expected)
        #expect(Set(scopeKeys).count == scopeKeys.count)
    }

    /// #1266 slices 1–2 must not touch the live token template: the dashboard prefill quietly
    /// skips a key it doesn't know, but the OAuth scope is built from the same list, and an
    /// unknown scope fails every sign-in. Slice 3 flips this by appending
    /// `artifactsPermissionGroup` to `permissionGroups` once verified.
    @Test("artifactsPermissionGroup is defined but not yet requested")
    func artifactsPermissionGroupIsDefinedButNotYetRequested() {
        #expect(AnglesiteTokenTemplate.artifactsPermissionGroup.type == "edit")
        #expect(!AnglesiteTokenTemplate.permissionGroups
            .contains { $0.key == AnglesiteTokenTemplate.artifactsPermissionGroup.key })
        #expect(!AnglesiteTokenTemplate.oauthScope
            .contains(AnglesiteTokenTemplate.artifactsPermissionGroup.key))
    }

    /// #2095 / #2536: the Observability key was verified against the live token form, so the
    /// template requests it. It stays out of the OAuth scope until the registered client lists it.
    @Test("observabilityPermissionGroup is in the token template but not the OAuth scope")
    func observabilityPermissionGroupIsRequestedByTokenOnly() throws {
        let group = AnglesiteTokenTemplate.observabilityPermissionGroup
        #expect(group.key == "observability")
        #expect(group.type == "edit")
        #expect(AnglesiteTokenTemplate.permissionGroups.contains { $0 == group })
        let components = try #require(URLComponents(url: AnglesiteTokenTemplate.createTokenURL,
                                                     resolvingAgainstBaseURL: false))
        let permissions = components.queryItems?.first { $0.name == "permissionGroupKeys" }?.value ?? ""
        #expect(permissions.contains(#"{"key":"observability","type":"edit"}"#))
        let scopeKeys = AnglesiteTokenTemplate.oauthScope.split(separator: " ").map(String.init)
        #expect(!scopeKeys.contains(group.key))
    }
}
