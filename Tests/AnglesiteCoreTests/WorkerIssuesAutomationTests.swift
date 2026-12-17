import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore
import AnglesiteTestSupport

/// #2095: Anglesite makes the Cloudflare automation that sends a site's Worker issues to the relay
/// — the three API calls on `HTTPCloudflareClient`, and `WorkerIssuesAutomationProvisioner`'s
/// create / keep / replace / remove decisions.
@Suite("WorkerIssuesAutomation") struct WorkerIssuesAutomationTests {
    static let siteID = "0f8fad5b-d9cb-469f-a165-70867728950e"
    static let hook = URL(string: "https://relay.test/hook/abc")!
    static let newHook = URL(string: "https://relay.test/hook/def")!
    static let expiry = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: HTTP client

    @Test("creating the webhook destination posts its name, URL and secret")
    func createsWebhookDestination() async throws {
        let spy = TransportSpy()
        let client = HTTPCloudflareClient(transport: spyTransport(
            ["/alerting/v3/destinations/webhooks": (201, #"{"success":true,"errors":[],"result":{"id":"wh1"}}"#)], spy: spy))
        let id = try await client.createNotificationWebhook(
            accountID: "acct", name: "n", url: Self.hook, secret: "s3cret", apiToken: "t")
        #expect(id == "wh1")
        let request = try #require(spy.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/client/v4/accounts/acct/alerting/v3/destinations/webhooks")
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["url"] as? String == Self.hook.absoluteString)
        #expect(body["secret"] as? String == "s3cret")
        #expect(body["name"] as? String == "n")
    }

    @Test("the notification policy uses the Workers Issues alert type and the webhook")
    func createsPolicy() async throws {
        let spy = TransportSpy()
        let client = HTTPCloudflareClient(transport: spyTransport(
            ["/alerting/v3/policies": (200, #"{"success":true,"errors":[],"result":{"id":"pol1"}}"#)], spy: spy))
        let id = try await client.createIssuesNotificationPolicy(accountID: "acct", name: "n", webhookID: "wh1", apiToken: "t")
        #expect(id == "pol1")
        let body = try #require(JSONSerialization.jsonObject(with: spy.requests.first?.httpBody ?? Data()) as? [String: Any])
        #expect(body["alert_type"] as? String == "workers_observability_real_time_issue")
        #expect(body["enabled"] as? Bool == true)
        let webhooks = (body["mechanisms"] as? [String: Any])?["webhooks"] as? [[String: Any]]
        #expect(webhooks?.first?["id"] as? String == "wh1")
    }

    @Test("the issue automation names the Worker, the policy and one occurrence")
    func createsAutomation() async throws {
        let spy = TransportSpy()
        let client = HTTPCloudflareClient(transport: spyTransport(
            ["/workers/observability/issues/automations": (200, #"{"success":true,"errors":[],"result":{"automation":{"id":"auto1","service":"site"}}}"#)],
            spy: spy))
        let id = try await client.createIssueAutomation(
            accountID: "acct", name: "n", policyID: "pol1", workerName: "site", apiToken: "t")
        #expect(id == "auto1")
        let request = try #require(spy.requests.first)
        #expect(request.url?.path == "/client/v4/accounts/acct/workers/observability/issues/automations")
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["policyId"] as? String == "pol1")
        #expect(body["service"] as? String == "site")
        #expect(body["afterOccurrences"] as? Int == 1)
        #expect(body["enabled"] as? Bool == true)
        #expect(Set(body.keys) == ["name", "policyId", "service", "afterOccurrences", "enabled"])
    }

    @Test("deleting something already gone counts as deleted")
    func deleteToleratesNotFound() async throws {
        let spy = TransportSpy()
        let client = HTTPCloudflareClient(transport: spyTransport(
            ["/workers/observability/issues/automations/auto1": (404, #"{"success":false}"#)], spy: spy))
        try await client.deleteIssueAutomation(accountID: "acct", id: "auto1", apiToken: "t")
        #expect(spy.requests.first?.httpMethod == "DELETE")
    }

    @Test("a token without the permission reads as unauthorized")
    func forbiddenIsUnauthorized() async {
        let client = HTTPCloudflareClient(transport: fakeTransport(
            ["/alerting/v3/destinations/webhooks": (403, #"{"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}"#)]))
        await #expect(throws: CloudflareError.unauthorized) {
            _ = try await client.createNotificationWebhook(accountID: "a", name: "n", url: Self.hook, secret: "s", apiToken: "t")
        }
        await #expect(throws: CloudflareError.unauthorized) {
            try await client.deleteNotificationWebhook(accountID: "a", id: "wh1", apiToken: "t")
        }
    }

    // MARK: Provisioner

    /// Scripted ``WorkerIssuesAutomationAPI`` that records each call.
    final class FakeAPI: WorkerIssuesAutomationAPI, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [String] = []
        var failOn: String?
        var failure: any Error = CloudflareError.unauthorized
        private var counter = 0

        /// Records `call`, then fails if it matches `failOn`, else hands out the next id
        /// (`id1`, `id2`, … across the create and delete calls, not `accountID`).
        private func record(_ call: String, makesID: Bool = true) throws -> String {
            lock.lock(); defer { lock.unlock() }
            calls.append(call)
            if let failOn, call.hasPrefix(failOn) { throw failure }
            guard makesID else { return "" }
            counter += 1
            return "id\(counter)"
        }

        func accountID(apiToken: String) async throws -> String { _ = try record("account", makesID: false); return "acct" }
        func createNotificationWebhook(accountID: String, name: String, url: URL, secret: String, apiToken: String) async throws -> String {
            try record("createWebhook \(url.absoluteString) \(secret)")
        }
        func deleteNotificationWebhook(accountID: String, id: String, apiToken: String) async throws { _ = try record("deleteWebhook \(id)", makesID: false) }
        func createIssuesNotificationPolicy(accountID: String, name: String, webhookID: String, apiToken: String) async throws -> String {
            try record("createPolicy \(webhookID)")
        }
        func deleteNotificationPolicy(accountID: String, id: String, apiToken: String) async throws { _ = try record("deletePolicy \(id)", makesID: false) }
        func createIssueAutomation(accountID: String, name: String, policyID: String, workerName: String, apiToken: String) async throws -> String {
            try record("createAutomation \(policyID) \(workerName)")
        }
        func deleteIssueAutomation(accountID: String, id: String, apiToken: String) async throws { _ = try record("deleteAutomation \(id)", makesID: false) }
    }

    static func secrets(withSecret secret: String? = "s3cret") -> InMemorySecretStore {
        let store = InMemorySecretStore()
        if let secret { try? store.write(secret, account: SecretAccounts.workerIssuesWebhookSecret(siteID: siteID)) }
        return store
    }

    static func deps(_ api: FakeAPI, token: String? = "tok") -> WorkerIssuesAutomationDependencies {
        WorkerIssuesAutomationDependencies(apiToken: { token }, api: api)
    }

    static let existing = WorkerIssuesCloudflareAutomation(
        accountID: "acct", webhookID: "oldWH", policyID: "oldPol", automationID: "oldAuto", hookURL: hook)

    static func sync(
        _ outcome: WorkerIssuesReconciler.Outcome,
        existing: WorkerIssuesCloudflareAutomation? = nil,
        ownerConfirmed: Bool = false,
        workerName: String? = "site",
        secrets: InMemorySecretStore = WorkerIssuesAutomationTests.secrets(),
        api: FakeAPI,
        token: String? = "tok"
    ) async -> WorkerIssuesAutomationProvisioner.Result {
        await WorkerIssuesAutomationProvisioner.sync(
            relayOutcome: outcome, existing: existing, ownerConfirmed: ownerConfirmed,
            siteID: siteID, workerName: workerName, secrets: secrets, dependencies: deps(api, token: token))
    }

    @Test("a first registration creates destination, policy and automation in order")
    func firstRegistrationCreatesAll() async {
        let api = FakeAPI()
        let result = await Self.sync(.registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: true), api: api)
        #expect(result.outcome == .created)
        #expect(api.calls == [
            "account", "createWebhook \(Self.hook.absoluteString) s3cret", "createPolicy id1", "createAutomation id2 site",
        ])
        #expect(result.automation == WorkerIssuesCloudflareAutomation(
            accountID: "acct", webhookID: "id1", policyID: "id2", automationID: "id3", hookURL: Self.hook))
    }

    @Test("a renewal with the same secret and hook changes nothing")
    func renewalKeepsAutomation() async {
        let api = FakeAPI()
        let result = await Self.sync(
            .registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: false), existing: Self.existing, api: api)
        #expect(result == .init(outcome: .unchanged, automation: Self.existing))
        #expect(api.calls.isEmpty)
    }

    @Test("a rotated secret removes the old objects and makes new ones")
    func rotationReplaces() async {
        let api = FakeAPI()
        let result = await Self.sync(
            .registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: true), existing: Self.existing, api: api)
        #expect(result.outcome == .replaced)
        #expect(Array(api.calls.prefix(3)) == ["deleteAutomation oldAuto", "deletePolicy oldPol", "deleteWebhook oldWH"])
        #expect(result.automation?.automationID == "id3")
    }

    @Test("a new hook URL also replaces the objects")
    func newHookReplaces() async {
        let api = FakeAPI()
        let result = await Self.sync(
            .registered(hookURL: Self.newHook, expiresAt: Self.expiry, secretRotated: false), existing: Self.existing, api: api)
        #expect(result.outcome == .replaced)
        #expect(result.automation?.hookURL == Self.newHook)
    }

    @Test("an automation the owner made by hand is left alone")
    func ownerManagedIsLeftAlone() async {
        let api = FakeAPI()
        let result = await Self.sync(
            .registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: false), ownerConfirmed: true, api: api)
        #expect(result == .init(outcome: .ownerManaged, automation: nil))
        #expect(api.calls.isEmpty)
    }

    @Test("a token without the permission falls back to the dashboard step and leaves nothing behind")
    func missingPermissionRollsBack() async {
        let api = FakeAPI()
        api.failOn = "createAutomation"
        let result = await Self.sync(.registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: true), api: api)
        #expect(result == .init(outcome: .needsPermission, automation: nil))
        #expect(Array(api.calls.suffix(2)) == ["deletePolicy id2", "deleteWebhook id1"])
    }

    @Test("a failed policy step removes the destination it made")
    func failedPolicyRollsBack() async {
        let api = FakeAPI()
        api.failOn = "createPolicy"
        api.failure = CloudflareError.http(status: 500)
        let result = await Self.sync(.registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: true), api: api)
        #expect(result == .init(outcome: .failed("HTTP 500"), automation: nil))
        #expect(api.calls.last == "deleteWebhook id1")
    }

    @Test("missing sign-in, Worker name or secret makes nothing")
    func notReady() async {
        let registered = WorkerIssuesReconciler.Outcome.registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: true)
        let noToken = FakeAPI()
        let noWorker = FakeAPI()
        let noSecret = FakeAPI()
        let results = [
            await Self.sync(registered, api: noToken, token: nil),
            await Self.sync(registered, workerName: nil, api: noWorker),
            await Self.sync(registered, secrets: Self.secrets(withSecret: nil), api: noSecret),
        ]
        for result in results {
            guard case .notReady = result.outcome else {
                Issue.record("expected notReady, got \(result.outcome)")
                continue
            }
            #expect(result.automation == nil)
        }
        #expect(noToken.calls.isEmpty && noWorker.calls.isEmpty && noSecret.calls.isEmpty)
    }

    @Test("turning reports off removes automation, policy and destination")
    func revokeRemoves() async {
        let api = FakeAPI()
        let result = await Self.sync(.revoked, existing: Self.existing, api: api)
        #expect(result == .init(outcome: .removed, automation: nil))
        #expect(api.calls == ["deleteAutomation oldAuto", "deletePolicy oldPol", "deleteWebhook oldWH"])
    }

    @Test("after a rotation, an automation that couldn't be replaced never counts as set up")
    func staleAutomationShowsTheGuide() async {
        let rotated = WorkerIssuesReconciler.Outcome.registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: true)
        let confirmed = WorkerIssuesRelayState(
            hookURL: Self.hook, expiresAt: Self.expiry, automationConfirmed: true, cloudflareAutomation: Self.existing)

        let refused = FakeAPI()
        refused.failOn = "deleteAutomation"
        let noToken = FakeAPI()
        let results = [
            await Self.sync(rotated, existing: Self.existing, api: refused),
            await Self.sync(rotated, existing: Self.existing, api: noToken, token: nil),
        ]
        for result in results {
            #expect(result.automation?.current == false)
            #expect(result.automation?.automationID == "oldAuto")
            let folded = WorkerIssuesAutomationProvisioner.apply(
                result, to: WorkerIssuesReconciler.apply(rotated, to: confirmed))
            #expect(folded?.automationConfirmed == false)
            #expect(folded?.cloudflareAutomation?.current == false)
        }
    }

    @Test("a new hook that couldn't be applied brings the guide back too")
    func staleHookShowsTheGuide() async {
        let moved = WorkerIssuesReconciler.Outcome.registered(hookURL: Self.newHook, expiresAt: Self.expiry, secretRotated: false)
        let confirmed = WorkerIssuesRelayState(
            hookURL: Self.hook, expiresAt: Self.expiry, automationConfirmed: true, cloudflareAutomation: Self.existing)
        let result = await Self.sync(moved, existing: Self.existing, api: FakeAPI(), token: nil)
        let folded = WorkerIssuesAutomationProvisioner.apply(result, to: WorkerIssuesReconciler.apply(moved, to: confirmed))
        #expect(folded?.automationConfirmed == false)
    }

    @Test("a stale automation is replaced on the next publish, not kept")
    func staleIsReplacedLater() async {
        let api = FakeAPI()
        let result = await Self.sync(
            .registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: false),
            existing: Self.existing.stale, api: api)
        #expect(result.outcome == .replaced)
        #expect(result.automation?.current == true)
        #expect(api.calls.first == "deleteAutomation oldAuto")
    }

    @Test("objects that couldn't be removed when reports went off are kept for another try")
    func failedRevokeKeepsIDs() async {
        let refused = FakeAPI()
        refused.failOn = "deletePolicy"
        let noToken = FakeAPI()
        let results = [
            await Self.sync(.revoked, existing: Self.existing, api: refused),
            await Self.sync(.revoked, existing: Self.existing, api: noToken, token: nil),
        ]
        for result in results {
            #expect(result.automation?.automationID == "oldAuto")
            // Reports are off, so the relay state is gone: the ids move to the cleanup slot.
            let relayState = WorkerIssuesAutomationProvisioner.apply(result, to: WorkerIssuesReconciler.apply(.revoked, to: nil))
            #expect(relayState == nil)
            #expect(WorkerIssuesAutomationProvisioner.cleanup(after: result, relayState: relayState)?.automationID == "oldAuto")
        }
        // The next publish, still off, removes them and clears the slot.
        let retry = FakeAPI()
        let removed = await Self.sync(.inactive, existing: Self.existing.stale, api: retry)
        #expect(removed == .init(outcome: .removed, automation: nil))
        #expect(WorkerIssuesAutomationProvisioner.cleanup(after: removed, relayState: nil) == nil)
        #expect(retry.calls == ["deleteAutomation oldAuto", "deletePolicy oldPol", "deleteWebhook oldWH"])
    }

    @Test("turning reports back on replaces a leftover instead of adding a second automation")
    func reenableReplacesLeftover() async {
        let api = FakeAPI()
        let result = await Self.sync(
            .registered(hookURL: Self.hook, expiresAt: Self.expiry, secretRotated: true),
            existing: Self.existing.stale, api: api)
        #expect(result.outcome == .replaced)
        #expect(Array(api.calls.prefix(3)) == ["deleteAutomation oldAuto", "deletePolicy oldPol", "deleteWebhook oldWH"])
    }

    @Test("a relay failure leaves the automation as it was")
    func relayFailureKeepsAutomation() async {
        let api = FakeAPI()
        let result = await Self.sync(.failed(.network), existing: Self.existing, api: api)
        #expect(result == .init(outcome: .unchanged, automation: Self.existing))
        #expect(api.calls.isEmpty)
    }

    @Test("a made automation hides the dashboard step; losing it brings the step back")
    func applyFoldsIntoState() {
        let state = WorkerIssuesRelayState(hookURL: Self.hook, expiresAt: Self.expiry, automationConfirmed: false)
        let made = WorkerIssuesAutomationProvisioner.apply(.init(outcome: .created, automation: Self.existing), to: state)
        #expect(made?.automationConfirmed == true)
        #expect(made?.cloudflareAutomation == Self.existing)

        let lost = WorkerIssuesAutomationProvisioner.apply(.init(outcome: .needsPermission, automation: nil), to: made)
        #expect(lost?.automationConfirmed == false)
        #expect(lost?.cloudflareAutomation == nil)

        let byHand = WorkerIssuesRelayState(hookURL: Self.hook, expiresAt: Self.expiry, automationConfirmed: true)
        #expect(WorkerIssuesAutomationProvisioner.apply(.init(outcome: .ownerManaged, automation: nil), to: byHand) == byHand)
        #expect(WorkerIssuesAutomationProvisioner.apply(.init(outcome: .created, automation: Self.existing), to: nil) == nil)
    }

    @Test("state saved before this change still decodes")
    func oldStateDecodes() throws {
        let json = #"{"hookURL":"https://relay.test/hook/abc","expiresAt":0,"automationConfirmed":true}"#
        let state = try JSONDecoder().decode(WorkerIssuesRelayState.self, from: Data(json.utf8))
        #expect(state.cloudflareAutomation == nil)
        #expect(state.automationConfirmed)
    }

    @Test("log lines never carry the secret")
    func logMessagesAreSecretFree() {
        let outcomes: [WorkerIssuesAutomationProvisioner.Outcome] = [
            .created, .replaced, .removed, .needsPermission, .notReady("x"), .failed("y"),
        ]
        for outcome in outcomes {
            #expect(!(WorkerIssuesAutomationProvisioner.logMessage(for: outcome) ?? "").contains("s3cret"))
        }
    }
}
