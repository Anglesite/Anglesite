import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct CFEmailRouting: Decodable, Sendable { let enabled: Bool? }

private struct CFEmailDestination: Decodable, Sendable {
    let email: String
    /// The date the mailbox's owner confirmed it; absent or `null` until then.
    let verified: String?
    var destination: EmailDestination {
        EmailDestination(email: email, isVerified: verified?.isEmpty == false)
    }
}

private struct CFEmailRule: Codable, Sendable {
    struct Matcher: Codable, Sendable {
        let type: String
        let field: String?
        let value: String?
    }
    struct Action: Codable, Sendable {
        let type: String
        let value: [String]?
    }
    let name: String?
    let enabled: Bool?
    let matchers: [Matcher]?
    let actions: [Action]?
}

private struct CFZoneAccount: Decodable, Sendable { let account: CFAccount }

// MARK: - EmailRoutingProviding conformance

/// Endpoints: https://developers.cloudflare.com/api/resources/email_routing/. The zone calls need
/// Zone Settings Write and Email Routing Rules Write; the mailbox calls need Email Routing
/// Addresses Write. `AnglesiteTokenTemplate` asks for all three.
extension HTTPCloudflareClient: EmailRoutingProviding {
    public func emailRoutingState(zoneID: String, apiToken: String) async throws -> EmailRoutingState {
        let routing = try await core.get("/zones/\(zoneID)/email/routing", apiToken: apiToken, as: CFEmailRouting.self)
        return EmailRoutingState(isEnabled: routing.enabled ?? false)
    }

    public func enableEmailRouting(zoneID: String, apiToken: String) async throws {
        struct Body: Encodable, Sendable {}
        let (data, http) = try await core.send(
            method: "POST", "/zones/\(zoneID)/email/routing/dns", body: Body(), apiToken: apiToken,
            passthroughStatuses: [400, 409, 422])
        let envelope = try? JSONDecoder().decode(CFEnvelope<CFEmpty>.self, from: data)
        if envelope?.errors?.contains(where: { $0.code == 2008 }) == true {
            throw EmailRoutingError.otherMailServers
        }
        guard (200..<300).contains(http.statusCode) else {
            guard let message = envelope?.errors?.first?.message else {
                throw CloudflareError.http(status: http.statusCode)
            }
            throw CloudflareError.api(message: message)
        }
        guard let envelope else { throw CloudflareError.malformedResponse }
        guard envelope.success else {
            throw CloudflareError.api(message: envelope.errors?.first?.message ?? "request failed")
        }
    }

    public func emailRoutingRules(zoneID: String, apiToken: String) async throws -> [EmailRoutingRule] {
        try await core.paginated(
            "/zones/\(zoneID)/email/routing/rules?per_page=50", apiToken: apiToken, as: CFEmailRule.self
        ).map { rule in
            EmailRoutingRule(
                address: rule.matchers?.first { $0.type == "literal" && $0.field == "to" }?.value,
                destinations: (rule.actions ?? []).filter { $0.type == "forward" }.flatMap { $0.value ?? [] },
                isEnabled: rule.enabled ?? true)
        }
    }

    public func addEmailForwardingRule(
        zoneID: String, address: String, destination: String, apiToken: String
    ) async throws {
        try await core.mutate(
            method: "POST", "/zones/\(zoneID)/email/routing/rules",
            body: CFEmailRule(
                name: "Anglesite: \(address)", enabled: true,
                matchers: [.init(type: "literal", field: "to", value: address)],
                actions: [.init(type: "forward", value: [destination])]),
            apiToken: apiToken)
    }

    public func emailDestinations(zoneID: String, apiToken: String) async throws -> [EmailDestination] {
        let accountID = try await accountID(ofZone: zoneID, apiToken: apiToken)
        return try await core.paginated(
            "/accounts/\(accountID)/email/routing/addresses?per_page=50", apiToken: apiToken,
            as: CFEmailDestination.self
        ).map(\.destination)
    }

    public func addEmailDestination(
        _ email: String, zoneID: String, apiToken: String
    ) async throws -> EmailDestination {
        struct Body: Encodable, Sendable { let email: String }
        let accountID: String
        do {
            accountID = try await self.accountID(ofZone: zoneID, apiToken: apiToken)
        } catch {
            throw CloudflareRequestNotSent(underlying: error)
        }
        return try await core.post(
            "/accounts/\(accountID)/email/routing/addresses", body: Body(email: email),
            apiToken: apiToken, as: CFEmailDestination.self
        ).destination
    }

    /// The account that owns the zone. A sign-in can see several accounts, and a mailbox added to
    /// another one doesn't work for this zone's rules.
    private func accountID(ofZone zoneID: String, apiToken: String) async throws -> String {
        try await core.get("/zones/\(zoneID)", apiToken: apiToken, as: CFZoneAccount.self).account.id
    }
}
