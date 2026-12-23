import Foundation
// URLSession types live in FoundationNetworking on non-Darwin platforms.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Failure taxonomy for the Cloudflare Artifacts REST API, mirroring `GitHubRepoAPIError` so
/// `ArtifactsRepoProvider` can map cases to owner-facing messages the same way.
public enum ArtifactsAPIError: Error, Equatable, Sendable {
    /// The request never got an HTTP response (offline, DNS, TLS).
    case network
    /// 401/403 — the token lacks Artifacts access.
    case unauthorized(status: Int)
    /// The namespace already holds a repository with this name (409, or Cloudflare's code 10201).
    case nameAlreadyExists
    /// Any other non-2xx status without a message from Cloudflare.
    case http(status: Int)
    /// Cloudflare refused the request and said why; carries its first error message verbatim.
    case api(message: String)
    /// A 2xx reply that didn't decode, or that names a remote outside the account and namespace it was asked for.
    case malformedResponse
}

/// Cloudflare Artifacts REST client (#1266). Paths and shapes follow Cloudflare's published API
/// schema (`/accounts/{account_id}/artifacts/namespaces/…`, read Dec 22, 2026). Creates and deletes
/// remote repositories and makes git tokens for them; wiring `origin` and pushing is
/// `ArtifactsRepoProvider`'s job, matching the `HTTPGitHubClient` split.
public struct HTTPArtifactsClient: Sendable {
    /// What a git token may do.
    public enum TokenScope: String, Sendable {
        /// Clone and fetch.
        case read
        /// Clone, fetch and push.
        case write
    }

    private let baseURL: URL
    private let transport: CloudflareTransport

    /// Creates a client. Both parameters exist for tests — production callers take the defaults.
    public init(
        baseURL: URL = URL(string: "https://api.cloudflare.com/client/v4")!,
        transport: @escaping CloudflareTransport = HTTPCloudflareClient.defaultTransport
    ) {
        self.baseURL = baseURL
        self.transport = transport
    }

    /// Creates an empty repository. Artifacts has no public repositories: every read needs a token.
    ///
    /// The reply also carries a git token. It isn't returned, because a push makes its own
    /// short-lived one (``createToken(for:scope:lifetime:token:)``).
    ///
    /// - Parameters:
    ///   - remote: The account, namespace and name to create.
    ///   - defaultBranch: The branch a clone checks out.
    ///   - token: A Cloudflare API token that can edit Artifacts on the account.
    /// - Returns: The remote Cloudflare says it created, always in the same account and namespace.
    /// - Throws: ``ArtifactsAPIError``.
    public func createRepo(_ remote: ArtifactsRemote, defaultBranch: String, token: String) async throws -> ArtifactsRemote {
        struct Body: Encodable {
            let name: String
            let defaultBranch: String
            enum CodingKeys: String, CodingKey { case name, defaultBranch = "default_branch" }
        }
        struct Result: Decodable { let remote: String }
        let data = try await send(
            path: "\(Self.path(remote))/repos", method: "POST",
            body: try JSONEncoder().encode(Body(name: remote.repo, defaultBranch: defaultBranch)), token: token)
        let result: Result = try Self.decodeEnvelope(data)
        // The site is pushed to this URL, so don't take a place that wasn't asked for.
        guard let created = ArtifactsRemote(remoteURL: result.remote),
              created.accountID == remote.accountID, created.namespace == remote.namespace else {
            throw ArtifactsAPIError.malformedResponse
        }
        return created
    }

    /// Deletes a repository. Only for one this app just created and couldn't fill.
    /// - Throws: ``ArtifactsAPIError``.
    public func deleteRepo(_ remote: ArtifactsRemote, token: String) async throws {
        _ = try await send(path: "\(Self.path(remote))/repos/\(remote.repo)", method: "DELETE", body: nil, token: token)
    }

    /// Makes a git token for one repository and returns the part git sends as a password.
    ///
    /// - Parameters:
    ///   - remote: The repository the token works for; it opens no other.
    ///   - scope: Read, or read and write.
    ///   - lifetime: Seconds until the token stops working (Cloudflare takes 60 or more).
    ///   - token: A Cloudflare API token that can edit Artifacts on the account.
    /// - Throws: ``ArtifactsAPIError``.
    public func createToken(for remote: ArtifactsRemote, scope: TokenScope, lifetime: Int = 900, token: String) async throws -> String {
        struct Body: Encodable { let repo: String, scope: String, ttl: Int }
        struct Result: Decodable { let plaintext: String }
        let data = try await send(
            path: "\(Self.path(remote))/tokens", method: "POST",
            body: try JSONEncoder().encode(Body(repo: remote.repo, scope: scope.rawValue, ttl: lifetime)), token: token)
        let result: Result = try Self.decodeEnvelope(data)
        // `<secret>?expires=<unix seconds>`: HTTP Basic wants the secret alone.
        let secret = result.plaintext.components(separatedBy: "?expires=")[0]
        guard !secret.isEmpty else { throw ArtifactsAPIError.malformedResponse }
        return secret
    }

    /// True when the token can use Artifacts on the account. Strict on purpose: only a 2xx
    /// `success: true` envelope counts, so a token without the Artifacts permission and an outage
    /// both read as unavailable (`CloudflareCapabilityProber`'s permissive not-401/403 rule would
    /// get this wrong). Advisory like all probes — callers may re-probe.
    ///
    /// - Parameters:
    ///   - accountID: The Cloudflare account to probe.
    ///   - token: A Cloudflare API token to probe with.
    /// - Returns: `true` when a 2xx `success: true` envelope came back; `false` for any other
    ///   outcome, including a transport failure or non-2xx status — this never throws.
    public func probeAvailability(accountID: String, token: String) async -> Bool {
        (try? await checkAccess(accountID: accountID, token: token)) != nil
    }

    /// The same check as ``probeAvailability(accountID:token:)``, for a caller that needs to know
    /// why not: throws the `ArtifactsAPIError`.
    func checkAccess(accountID: String, token: String) async throws {
        struct Namespace: Decodable {}
        let data = try await send(
            path: "accounts/\(accountID)/artifacts/namespaces?limit=1", method: "GET", body: nil, token: token)
        let _: [Namespace] = try Self.decodeEnvelope(data)
    }

    private static func path(_ remote: ArtifactsRemote) -> String {
        "accounts/\(remote.accountID)/artifacts/namespaces/\(remote.namespace)"
    }

    /// Sends one authenticated request; maps transport/status failures to `ArtifactsAPIError`.
    private func send(path: String, method: String, body: Data?, token: String) async throws -> Data {
        guard let url = URL(string: baseURL.absoluteString + "/" + path) else {
            throw ArtifactsAPIError.malformedResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await transport(request)
        } catch {
            throw ArtifactsAPIError.network
        }
        if (200..<300).contains(http.statusCode) { return data }
        let failure = (try? JSONDecoder().decode(Failure.self, from: data))?.errors?.first
        switch http.statusCode {
        case 401, 403: throw ArtifactsAPIError.unauthorized(status: http.statusCode)
        case 409: throw ArtifactsAPIError.nameAlreadyExists
        case 400..<500 where failure != nil: throw Self.error(for: failure!)
        default: throw ArtifactsAPIError.http(status: http.statusCode)
        }
    }

    /// Unwraps Cloudflare's `{success, errors, result}` envelope; `success: false` becomes the
    /// error its first message describes.
    private static func decodeEnvelope<T: Decodable>(_ data: Data) throws -> T {
        guard let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            throw ArtifactsAPIError.malformedResponse
        }
        guard envelope.success, let result = envelope.result else {
            guard let first = envelope.errors?.first else {
                throw ArtifactsAPIError.api(message: "Cloudflare returned an unexpected response.")
            }
            throw error(for: first)
        }
        return result
    }

    private static func error(for message: APIMessage) -> ArtifactsAPIError {
        message.code == 10201 ? .nameAlreadyExists : .api(message: message.message)
    }

    private struct APIMessage: Decodable {
        let code: Int?
        let message: String
    }

    private struct Failure: Decodable { let errors: [APIMessage]? }

    private struct Envelope<R: Decodable>: Decodable {
        let success: Bool
        let errors: [APIMessage]?
        let result: R?
    }
}
