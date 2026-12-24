import Foundation

/// The Cloudflare objects Anglesite made so one site's Worker issues reach the relay (#2095):
/// see ``WorkerIssuesAutomationAPI`` for what each one is. Kept in `Config/settings.plist` with the
/// relay registration, so a later publish can replace them and turning the feature off can remove
/// them.
public struct WorkerIssuesCloudflareAutomation: Sendable, Codable, Equatable {
    public var accountID: String
    public var webhookID: String
    public var policyID: String
    public var automationID: String
    /// The relay hook the webhook destination sends to.
    public var hookURL: URL
    /// Whether these objects deliver with the site's current secret and hook. `false` once the
    /// relay rotated the secret (or moved the hook) and Anglesite couldn't replace them yet: the
    /// ids are kept only so a later publish can remove them, and the setup guide shows meanwhile.
    public var current: Bool

    public init(
        accountID: String, webhookID: String, policyID: String, automationID: String, hookURL: URL,
        current: Bool = true
    ) {
        self.accountID = accountID
        self.webhookID = webhookID
        self.policyID = policyID
        self.automationID = automationID
        self.hookURL = hookURL
        self.current = current
    }

    /// The same objects, marked as no longer delivering with the current secret.
    public var stale: Self {
        var copy = self
        copy.current = false
        return copy
    }
}

/// What ``WorkerIssuesAutomationProvisioner`` needs from outside: a Cloudflare token and the API.
public struct WorkerIssuesAutomationDependencies: Sendable {
    /// The Cloudflare token, or `nil` when the owner isn't signed in.
    public var apiToken: @Sendable () async -> String?
    public var api: any WorkerIssuesAutomationAPI

    public init(apiToken: @escaping @Sendable () async -> String?, api: any WorkerIssuesAutomationAPI) {
        self.apiToken = apiToken
        self.api = api
    }

    /// Production wiring: the token the deploy uses (``CloudflareAPICredentials``), read from
    /// `secrets` — pass a store that never prompts for background publishes.
    public static func live(secrets: any SecretStore) -> Self {
        Self(
            apiToken: { try? await CloudflareAPICredentials.resolve(secretStore: secrets) },
            api: HTTPCloudflareClient())
    }
}

/// Makes, replaces and removes the Cloudflare automation that sends a site's Worker issues to the
/// relay (#2095), so the owner doesn't have to do it by hand in the dashboard. Runs after
/// ``WorkerIssuesReconciler`` on every publish and follows its outcome:
///
/// - **Registered** with no automation yet, or with a new secret or hook: create the webhook
///   destination, policy and automation (removing the old ones first). A destination's secret
///   can't be changed in place, so a rotated secret always means new objects.
/// - **Registered** and nothing changed: leave them alone.
/// - **Revoked**: remove them.
///
/// When the token can't manage alerts (Cloudflare answers 401/403), or there's no token, the
/// one-time dashboard step in the site's Workers settings stays as the fallback. Never fails the
/// publish.
public enum WorkerIssuesAutomationProvisioner {
    public enum Outcome: Equatable, Sendable {
        /// Nothing to do, or nothing changed.
        case unchanged
        /// Created for the first time.
        case created
        /// Replaced because the relay gave a new secret or hook.
        case replaced
        /// Removed because the feature was turned off.
        case removed
        /// The owner already set up the automation by hand for the current secret.
        case ownerManaged
        /// The Cloudflare sign-in can't manage alerts.
        case needsPermission
        /// Something the step needs is missing (no sign-in, no Worker name, no secret).
        case notReady(String)
        case failed(String)
    }

    public struct Result: Equatable, Sendable {
        public var outcome: Outcome
        /// The objects that exist after this step, as far as Anglesite knows. Objects that no
        /// longer match the current secret or hook come back with `current == false`, kept only so
        /// a later publish can remove them.
        public var automation: WorkerIssuesCloudflareAutomation?

        public init(outcome: Outcome, automation: WorkerIssuesCloudflareAutomation?) {
            self.outcome = outcome
            self.automation = automation
        }
    }

    /// Brings the Cloudflare automation in line with `relayOutcome`.
    ///
    /// - Parameters:
    ///   - relayOutcome: what ``WorkerIssuesReconciler`` did with the relay on this publish.
    ///   - existing: what an earlier publish made, from the site's saved state.
    ///   - ownerConfirmed: whether the owner finished the dashboard step by hand for the secret
    ///     the site had before this publish. When they did and the secret didn't change, nothing
    ///     is made, so the Worker doesn't get two automations.
    ///   - siteID: the site's UUID, which names its relay secret in `secrets`.
    ///   - workerName: the Worker's script name (`Config/cloudflare.config.ts`'s `name`).
    ///   - secrets: where the relay secret is read; pass a store that never prompts for background
    ///     publishes.
    ///   - dependencies: the Cloudflare token and API.
    public static func sync(
        relayOutcome: WorkerIssuesReconciler.Outcome,
        existing: WorkerIssuesCloudflareAutomation?,
        ownerConfirmed: Bool,
        siteID: String,
        workerName: String?,
        secrets: any SecretStore,
        dependencies: WorkerIssuesAutomationDependencies
    ) async -> Result {
        switch relayOutcome {
        case .registered(let hookURL, _, let rotated):
            if let existing, existing.current, !rotated, existing.hookURL == hookURL {
                return Result(outcome: .unchanged, automation: existing)
            }
            // From here on, anything already there no longer delivers: keep its ids (for removal
            // on a later publish) but never report it as current.
            let existing = existing?.stale
            if existing == nil, ownerConfirmed, !rotated {
                return Result(outcome: .ownerManaged, automation: nil)
            }
            guard let workerName, !workerName.isEmpty else {
                return Result(outcome: .notReady("Config/cloudflare.config.ts names no Worker"), automation: existing)
            }
            let secret: String?
            do {
                secret = try secrets.read(account: SecretAccounts.workerIssuesWebhookSecret(siteID: siteID))
            } catch {
                return Result(outcome: .notReady("the keychain couldn't be read without asking"), automation: existing)
            }
            guard let secret, !secret.isEmpty else {
                return Result(outcome: .notReady("the site has no relay secret"), automation: existing)
            }
            guard let apiToken = await dependencies.apiToken() else {
                return Result(outcome: .notReady("not signed in to Cloudflare"), automation: existing)
            }
            if let existing {
                // The old destination carries the old secret, so it can't be reused.
                do {
                    try await remove(existing, api: dependencies.api, apiToken: apiToken)
                } catch {
                    return Result(outcome: failure(error), automation: existing)
                }
            }
            do {
                let made = try await create(
                    hookURL: hookURL, secret: secret, workerName: workerName,
                    api: dependencies.api, apiToken: apiToken)
                return Result(outcome: existing == nil ? .created : .replaced, automation: made)
            } catch {
                return Result(outcome: failure(error), automation: nil)
            }

        case .revoked, .inactive:
            guard let existing = existing?.stale else { return Result(outcome: .unchanged, automation: nil) }
            // On any failure the ids come back, so the caller can keep them and retry the removal
            // on the next publish rather than leave the objects in the owner's account.
            guard let apiToken = await dependencies.apiToken() else {
                return Result(outcome: .notReady("not signed in to Cloudflare"), automation: existing)
            }
            do {
                try await remove(existing, api: dependencies.api, apiToken: apiToken)
                return Result(outcome: .removed, automation: nil)
            } catch {
                return Result(outcome: failure(error), automation: existing)
            }

        case .proofNotPublished, .noHostname, .secretStoreUnavailable, .failed:
            return Result(outcome: .unchanged, automation: existing)
        }
    }

    /// Debug-pane text for an outcome; `nil` when there's nothing worth saying.
    public static func logMessage(for outcome: Outcome) -> String? {
        switch outcome {
        case .unchanged, .ownerManaged:
            return nil
        case .created:
            return "Worker error reports: set up the Cloudflare automation that sends this Worker's issues to the relay."
        case .replaced:
            return "Worker error reports: replaced the Cloudflare automation to use the relay's new secret."
        case .removed:
            return "Worker error reports: removed the Cloudflare automation."
        case .needsPermission:
            return "Worker error reports: the Cloudflare sign-in can't manage alerts, so finish the one-time automation step in the site's Workers settings."
        case .notReady(let reason):
            return "Worker error reports: couldn't set up the Cloudflare automation (\(reason)); finish the one-time step in the site's Workers settings."
        case .failed(let reason):
            return "Worker error reports: the Cloudflare automation step failed (\(reason)); finish the one-time step in the site's Workers settings."
        }
    }

    /// Folds a result into the relay state that ``WorkerIssuesReconciler/apply(_:to:)`` produced.
    /// A current automation Anglesite made counts as the dashboard step done, so the guide goes
    /// away. A stale one, or losing Anglesite's automation, brings the guide back. When Anglesite
    /// never made one (the owner did the step by hand), the reconciler's value stands.
    public static func apply(_ result: Result, to state: WorkerIssuesRelayState?) -> WorkerIssuesRelayState? {
        guard var state else { return nil }
        let wasManaged = state.cloudflareAutomation != nil
        state.cloudflareAutomation = result.automation
        if let automation = result.automation {
            state.automationConfirmed = automation.current
        } else if wasManaged {
            state.automationConfirmed = false
        }
        return state
    }

    /// What to keep in ``SiteSettings/workerIssuesCloudflareCleanup`` after a publish: objects
    /// still in the owner's account once the relay state is gone (reports off and the removal
    /// couldn't finish). While the relay state exists, its own ids cover them.
    public static func cleanup(after result: Result, relayState: WorkerIssuesRelayState?) -> WorkerIssuesCloudflareAutomation? {
        relayState == nil ? result.automation?.stale : nil
    }

    static func name(workerName: String) -> String { "Anglesite error reports: \(workerName)" }

    /// Creates destination → policy → automation. If a later step fails, removes what the earlier
    /// steps made, so a retry on the next publish starts clean.
    static func create(
        hookURL: URL, secret: String, workerName: String,
        api: any WorkerIssuesAutomationAPI, apiToken: String
    ) async throws -> WorkerIssuesCloudflareAutomation {
        let accountID = try await api.accountID(apiToken: apiToken)
        let name = name(workerName: workerName)
        let webhookID = try await api.createNotificationWebhook(
            accountID: accountID, name: name, url: hookURL, secret: secret, apiToken: apiToken)
        let policyID: String
        do {
            policyID = try await api.createIssuesNotificationPolicy(
                accountID: accountID, name: name, webhookID: webhookID, apiToken: apiToken)
        } catch {
            try? await api.deleteNotificationWebhook(accountID: accountID, id: webhookID, apiToken: apiToken)
            throw error
        }
        do {
            let automationID = try await api.createIssueAutomation(
                accountID: accountID, name: name, policyID: policyID, workerName: workerName, apiToken: apiToken)
            return WorkerIssuesCloudflareAutomation(
                accountID: accountID, webhookID: webhookID, policyID: policyID,
                automationID: automationID, hookURL: hookURL)
        } catch {
            try? await api.deleteNotificationPolicy(accountID: accountID, id: policyID, apiToken: apiToken)
            try? await api.deleteNotificationWebhook(accountID: accountID, id: webhookID, apiToken: apiToken)
            throw error
        }
    }

    /// Removes automation → policy → destination, trying all three before rethrowing the first
    /// error. Objects already gone count as removed.
    static func remove(
        _ automation: WorkerIssuesCloudflareAutomation, api: any WorkerIssuesAutomationAPI, apiToken: String
    ) async throws {
        var firstError: (any Error)?
        do {
            try await api.deleteIssueAutomation(
                accountID: automation.accountID, id: automation.automationID, apiToken: apiToken)
        } catch { firstError = firstError ?? error }
        do {
            try await api.deleteNotificationPolicy(
                accountID: automation.accountID, id: automation.policyID, apiToken: apiToken)
        } catch { firstError = firstError ?? error }
        do {
            try await api.deleteNotificationWebhook(
                accountID: automation.accountID, id: automation.webhookID, apiToken: apiToken)
        } catch { firstError = firstError ?? error }
        if let firstError { throw firstError }
    }

    static func failure(_ error: any Error) -> Outcome {
        switch error {
        case CloudflareError.unauthorized: return .needsPermission
        case CloudflareError.http(let status): return .failed("HTTP \(status)")
        case CloudflareError.api(let message): return .failed(message)
        case CloudflareError.malformedResponse: return .failed("Cloudflare's answer couldn't be read")
        default: return .failed("Cloudflare couldn't be reached")
        }
    }
}
