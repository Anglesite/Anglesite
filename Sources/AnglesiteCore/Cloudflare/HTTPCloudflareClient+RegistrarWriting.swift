import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct CFRegistrarRegisterRequest: Encodable, Sendable {
    let domain_name: String
    /// Always sent. Without it Cloudflare uses the extension's minimum term, which is two years for
    /// `.ai`, and charges for both while the app shows the price of one (#2791 review).
    let years: Int
    let auto_renew: Bool
}
private struct CFRegistrarUpdateRequest: Encodable, Sendable {
    let auto_renew: Bool
}
/// Shared by the immediate register and update response bodies and the poll
/// (`registration-status`, `update-status`) response bodies — unlike search/check, both report a bare `state` field directly on `result`, confirmed
/// against the live API docs (no `domains`-style wrapper here).
private struct CFRegistrarRegistrationState: Decodable, Sendable {
    let state: String
}

// MARK: - CloudflareRegistrarWriting conformance

extension HTTPCloudflareClient: CloudflareRegistrarWriting {
    /// `POST /accounts/{id}/registrar/registrations`. See
    /// ``CloudflareRegistrarWriting/registerDomain(name:autoRenew:apiToken:)``.
    public func registerDomain(name: String, autoRenew: Bool, apiToken: String) async throws -> RegistrarRegistrationOutcome {
        try await startWorkflow(
            method: "POST", body: CFRegistrarRegisterRequest(domain_name: name, years: 1, auto_renew: autoRenew),
            domain: name, statusResource: "registration-status",
            failure: "Cloudflare reported the registration failed.", apiToken: apiToken
        ) { accountID in
            "/accounts/\(accountID)/registrar/registrations"
        }
    }

    /// `PATCH /accounts/{id}/registrar/registrations/{domain}`, which accepts `auto_renew` only.
    /// See ``CloudflareRegistrarWriting/setAutoRenew(domain:enabled:apiToken:)``.
    public func setAutoRenew(domain: String, enabled: Bool, apiToken: String) async throws -> RegistrarRegistrationOutcome {
        try await startWorkflow(
            method: "PATCH", body: CFRegistrarUpdateRequest(auto_renew: enabled),
            domain: domain, statusResource: "update-status",
            failure: "Cloudflare reported the renewal change failed.", apiToken: apiToken
        ) { accountID in
            Self.registrationPath(accountID: accountID, domain: domain)
        }
    }

    /// Sends a request that starts a Registrar workflow, and resolves it to one outcome.
    ///
    /// Reuses `core.send(method:_:body:apiToken:)` for request construction and 401/403/non-2xx
    /// mapping (201 and 202 both already fall inside `send`'s 200..<300 success range) rather
    /// than duplicating that logic a third time alongside `core.mutate`/`core.post` — the only
    /// thing this call needs beyond `send` is branching on which 2xx status came back.
    private func startWorkflow<Body: Encodable & Sendable>(
        method: String, body: Body, domain: String, statusResource: String, failure: String,
        apiToken: String, path: (String) -> String
    ) async throws -> RegistrarRegistrationOutcome {
        // A failed account lookup means the request was never sent: say so, so the app
        // doesn't warn that the purchase may have gone through (#2454 review).
        let accountID: String
        do {
            accountID = try await core.resolveAccountID(apiToken: apiToken)
        } catch {
            throw CloudflareRequestNotSent(underlying: error)
        }
        let (data, http) = try await core.send(
            method: method, path(accountID), body: body, apiToken: apiToken)
        // Cloudflare accepted the request (2xx). An error from here on — an unreadable body, a
        // failed poll — doesn't mean nothing was bought or changed (#2454 review).
        do {
            if http.statusCode == 202 {
                return try await pollStatus(
                    Self.registrationPath(accountID: accountID, domain: domain) + "/" + statusResource,
                    failure: failure, apiToken: apiToken)
            }
            return Self.outcome(forState: try Self.decodeState(from: data), failure: failure)
        } catch {
            throw CloudflareWriteUnconfirmed(underlying: error)
        }
    }

    private static func decodeState(from data: Data) throws -> String {
        let env: CFEnvelope<CFRegistrarRegistrationState>
        do {
            env = try JSONDecoder().decode(CFEnvelope<CFRegistrarRegistrationState>.self, from: data)
        } catch {
            throw CloudflareError.malformedResponse
        }
        guard env.success, let state = env.result?.state else {
            throw CloudflareError.api(message: env.errors?.first?.message ?? "missing registration state")
        }
        return state
    }

    private static func outcome(forState state: String, failure: String) -> RegistrarRegistrationOutcome {
        switch state {
        case "succeeded": return .succeeded
        case "action_required": return .actionRequired
        case "blocked": return .blocked
        case "failed": return .failed(reason: failure)
        default: return .stillProcessing
        }
    }

    /// Polls the workflow's status `path` every 2.5s, up to 6 times (~15s total — matching the API's own
    /// "synchronous in most cases (10s timeout)" framing with one poll's margin past it). Resolves
    /// to `.stillProcessing` if `state` never leaves `in_progress` in that window. No task survives
    /// past this method returning — there is no background/long-lived polling.
    private func pollStatus(
        _ path: String, failure: String, apiToken: String
    ) async throws -> RegistrarRegistrationOutcome {
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(2500))
            let state = try await core.get(path, apiToken: apiToken, as: CFRegistrarRegistrationState.self)
            let outcome = Self.outcome(forState: state.state, failure: failure)
            if case .stillProcessing = outcome { continue }
            return outcome
        }
        return .stillProcessing
    }
}
