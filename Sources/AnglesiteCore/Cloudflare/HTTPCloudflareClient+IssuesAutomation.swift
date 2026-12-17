import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The Cloudflare calls that point a Worker's Workers Issues at the error-report relay (#2095).
///
/// Three account objects make up what the dashboard calls one "automation":
/// 1. a Notifications **webhook destination** — the relay's hook URL, with the site's secret, which
///    Cloudflare sends back in the `cf-webhook-auth` header;
/// 2. a Notifications **policy** of alert type `workers_observability_real_time_issue` that sends
///    to that destination;
/// 3. a Workers Issues **automation** that fires the policy for one Worker (`service`) after an
///    issue's first occurrence.
///
/// Shapes are from Cloudflare's published OpenAPI schema (`cloudflare/api-schemas`, read
/// 2026-12-17). The automations endpoint is marked beta there. A webhook destination's URL and
/// secret can't be changed after creation (its `PUT` takes only a name), so a new secret means a
/// new destination.
public protocol WorkerIssuesAutomationAPI: Sendable {
    /// The token's first visible account — the one `wrangler deploy` publishes to.
    func accountID(apiToken: String) async throws -> String
    /// Creates a generic webhook destination and returns its id.
    func createNotificationWebhook(
        accountID: String, name: String, url: URL, secret: String, apiToken: String
    ) async throws -> String
    /// Deletes a webhook destination. One that's already gone counts as deleted.
    func deleteNotificationWebhook(accountID: String, id: String, apiToken: String) async throws
    /// Creates a `workers_observability_real_time_issue` policy that sends to `webhookID`, and
    /// returns its id.
    func createIssuesNotificationPolicy(
        accountID: String, name: String, webhookID: String, apiToken: String
    ) async throws -> String
    /// Deletes a notification policy. One that's already gone counts as deleted.
    func deleteNotificationPolicy(accountID: String, id: String, apiToken: String) async throws
    /// Creates a Workers Issues automation for `workerName` that fires `policyID` after an issue's
    /// first occurrence, and returns its id.
    func createIssueAutomation(
        accountID: String, name: String, policyID: String, workerName: String, apiToken: String
    ) async throws -> String
    /// Deletes a Workers Issues automation. One that's already gone counts as deleted.
    func deleteIssueAutomation(accountID: String, id: String, apiToken: String) async throws
}

private struct CFCreatedID: Decodable, Sendable { let id: String }

extension HTTPCloudflareClient: WorkerIssuesAutomationAPI {
    private func alertingPath(_ accountID: String, _ rest: String) -> String {
        "/accounts/\(Self.pathComponent(accountID))/alerting/v3/\(rest)"
    }

    private func automationsPath(_ accountID: String) -> String {
        "/accounts/\(Self.pathComponent(accountID))/workers/observability/issues/automations"
    }

    /// `POST …/alerting/v3/destinations/webhooks`.
    public func createNotificationWebhook(
        accountID: String, name: String, url: URL, secret: String, apiToken: String
    ) async throws -> String {
        struct Body: Encodable, Sendable { let name: String; let url: String; let secret: String }
        return try await core.post(
            alertingPath(accountID, "destinations/webhooks"),
            body: Body(name: name, url: url.absoluteString, secret: secret),
            apiToken: apiToken, as: CFCreatedID.self
        ).id
    }

    /// `DELETE …/alerting/v3/destinations/webhooks/{id}`.
    public func deleteNotificationWebhook(accountID: String, id: String, apiToken: String) async throws {
        try await delete(alertingPath(accountID, "destinations/webhooks/\(Self.pathComponent(id))"), apiToken: apiToken)
    }

    /// `POST …/alerting/v3/policies`.
    public func createIssuesNotificationPolicy(
        accountID: String, name: String, webhookID: String, apiToken: String
    ) async throws -> String {
        struct Webhook: Encodable, Sendable { let id: String }
        struct Mechanisms: Encodable, Sendable { let webhooks: [Webhook] }
        struct Body: Encodable, Sendable {
            let name: String
            let alert_type: String
            let enabled: Bool
            let mechanisms: Mechanisms
        }
        return try await core.post(
            alertingPath(accountID, "policies"),
            body: Body(
                name: name, alert_type: "workers_observability_real_time_issue", enabled: true,
                mechanisms: Mechanisms(webhooks: [Webhook(id: webhookID)])),
            apiToken: apiToken, as: CFCreatedID.self
        ).id
    }

    /// `DELETE …/alerting/v3/policies/{id}`.
    public func deleteNotificationPolicy(accountID: String, id: String, apiToken: String) async throws {
        try await delete(alertingPath(accountID, "policies/\(Self.pathComponent(id))"), apiToken: apiToken)
    }

    /// `POST …/workers/observability/issues/automations`. Unlike the alerting endpoints, this one
    /// takes camelCase fields and wraps its result as `{"automation": {…}}`.
    public func createIssueAutomation(
        accountID: String, name: String, policyID: String, workerName: String, apiToken: String
    ) async throws -> String {
        struct Body: Encodable, Sendable {
            let name: String
            let policyId: String
            let service: String
            let afterOccurrences: Int
            let enabled: Bool
        }
        struct Result: Decodable, Sendable { let automation: CFCreatedID }
        return try await core.post(
            automationsPath(accountID),
            body: Body(name: name, policyId: policyID, service: workerName, afterOccurrences: 1, enabled: true),
            apiToken: apiToken, as: Result.self
        ).automation.id
    }

    /// `DELETE …/workers/observability/issues/automations/{id}`.
    public func deleteIssueAutomation(accountID: String, id: String, apiToken: String) async throws {
        try await delete(automationsPath(accountID) + "/\(Self.pathComponent(id))", apiToken: apiToken)
    }

    /// `DELETE path`, treating 404 as already deleted. 401/403 map to
    /// ``CloudflareError/unauthorized`` and any other non-2xx to ``CloudflareError/http(status:)``.
    private func delete(_ path: String, apiToken: String) async throws {
        guard let url = core.url(path) else { throw CloudflareError.malformedResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (_, http) = try await core.perform(request, apiToken: apiToken)
        switch http.statusCode {
        case 200..<300, 404: return
        case 401, 403: throw CloudflareError.unauthorized
        default: throw CloudflareError.http(status: http.statusCode)
        }
    }
}
