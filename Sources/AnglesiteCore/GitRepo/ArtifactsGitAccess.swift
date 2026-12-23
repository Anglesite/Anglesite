import Foundation

/// A git password for one Artifacts repository, or why there isn't one. Tied to the remote it was
/// made for, so it can't be sent anywhere else.
struct ArtifactsGitSecret: Sendable, Equatable {
    /// The repository the password opens.
    let remote: ArtifactsRemote
    /// The password, or text for the log that says what to do.
    let result: Result<String, Failure>

    /// Why no password could be made, phrased for the log.
    struct Failure: Error, Equatable { let text: String }
}

/// Access to the owner's Cloudflare Artifacts (#1266) with the Cloudflare sign-in the app already
/// has. Whether to offer it, and a git password for each push or fetch: Artifacts doesn't take the
/// Cloudflare token itself for git, so every operation gets its own token that lasts 15 minutes.
/// Nothing is stored.
public struct ArtifactsGitAccess: Sendable {
    /// Resolves the Cloudflare API token, or `nil` when the owner isn't signed in.
    public typealias CloudflareToken = @Sendable () async throws -> String?

    let client: HTTPArtifactsClient
    let cloudflareToken: CloudflareToken
    /// The account a token publishes to — the same one a deploy uses.
    let accountID: @Sendable (_ cloudflareToken: String) async throws -> String

    /// The production configuration: the stored Cloudflare sign-in and the live API.
    public static let live = ArtifactsGitAccess(
        client: HTTPArtifactsClient(),
        cloudflareToken: { try await CloudflareAPICredentials.resolve() },
        accountID: { try await HTTPCloudflareClient().accountID(apiToken: $0) })

    /// Tests pass a client with a scripted transport.
    public init(
        client: HTTPArtifactsClient, cloudflareToken: @escaping CloudflareToken,
        accountID: @escaping @Sendable (_ cloudflareToken: String) async throws -> String
    ) {
        self.client = client
        self.cloudflareToken = cloudflareToken
        self.accountID = accountID
    }

    /// Whether the owner's Cloudflare sign-in can store a site, and if not, what would help.
    public enum Status: Sendable, Equatable {
        /// The sign-in can use Artifacts.
        case available
        /// No usable Cloudflare sign-in on this Mac.
        case signedOut
        /// Cloudflare refused the sign-in: it was made before the app asked for Artifacts, or the
        /// account doesn't allow it. Signing in again fixes the first.
        case notAllowed
        /// No clear answer from Cloudflare. Signing in again wouldn't help. Carries text for the log.
        case unreachable(String)
    }

    /// Asks Cloudflare whether the stored sign-in can use Artifacts.
    public func status() async -> Status {
        guard let token = try? await cloudflareToken(), !token.isEmpty else { return .signedOut }
        do {
            try await client.checkAccess(accountID: try await accountID(token), token: token)
            return .available
        } catch ArtifactsAPIError.unauthorized, CloudflareError.unauthorized {
            return .notAllowed
        } catch let error as ArtifactsAPIError {
            return .unreachable(ArtifactsRepoFailure.message(for: error))
        } catch {
            return .unreachable("Couldn't find the Cloudflare account: \(error)")
        }
    }

    /// True when ``status()`` is `.available`.
    public func isAvailable() async -> Bool { await status() == .available }

    /// Makes a password for `remote`. Never throws: the failure travels with the secret, so the
    /// git operation can report it like any other credential problem.
    func secret(for remote: ArtifactsRemote, scope: HTTPArtifactsClient.TokenScope) async -> ArtifactsGitSecret {
        func failed(_ text: String) -> ArtifactsGitSecret { .init(remote: remote, result: .failure(.init(text: text))) }
        let token: String?
        do { token = try await cloudflareToken() } catch {
            return failed("couldn't read the Cloudflare sign-in: \(error)")
        }
        guard let token, !token.isEmpty else {
            return failed("\(remote.remoteURL) needs a Cloudflare sign-in — sign in to Cloudflare at the next Publish Site, then try again.")
        }
        do {
            return .init(remote: remote, result: .success(try await client.createToken(for: remote, scope: scope, token: token)))
        } catch ArtifactsAPIError.unauthorized {
            return failed("Cloudflare refused access to \(remote.remoteURL) — sign out of Cloudflare in Settings, sign in again at the next Publish Site, then try again.")
        } catch ArtifactsAPIError.network {
            return failed("couldn't reach Cloudflare — check your internet connection, then try again.")
        } catch {
            return failed("Cloudflare didn't give access to \(remote.remoteURL): \(ArtifactsRepoFailure.message(for: error))")
        }
    }
}

/// Text and ``RepoPublishFailureKind`` for each ``ArtifactsAPIError``.
enum ArtifactsRepoFailure {
    static func kind(for error: Error) -> RepoPublishFailureKind {
        switch error as? ArtifactsAPIError {
        case .unauthorized: .tokenRejected
        case .nameAlreadyExists: .nameTaken
        // As for GitHub: these can come after Cloudflare made the repository.
        case .network, .malformedResponse: .mayHaveCreated
        case .http(let status) where status >= 500: .mayHaveCreated
        case .http, .api: .hostRefused
        case nil: .other
        }
    }

    static func message(for error: Error) -> String {
        switch error as? ArtifactsAPIError {
        case .network: "Couldn’t reach Cloudflare. Check your connection and try again."
        case .unauthorized: "Cloudflare didn’t accept the sign-in for storing this site."
        case .nameAlreadyExists: "This Cloudflare account already has a copy with this name."
        case .http(let status): "Cloudflare returned an unexpected error (HTTP \(status))."
        case .api(let message): message
        case .malformedResponse: "Cloudflare returned an unexpected response."
        case nil: "\(error)"
        }
    }
}
