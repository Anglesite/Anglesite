import Foundation

/// Portable seam for storing small user secrets (API tokens) — seam 1 of the cross-platform
/// port design (docs/superpowers/specs/2026-07-08-cross-platform-swift-port-design.md §5).
///
/// Implementations: `KeychainStore` (Darwin, SecItem generic passwords); a libsecret/Secret
/// Service store arrives with the Linux MVP; Windows gets Credential Manager. Platforms
/// without a native implementation yet use `UnavailableSecretStore`, which reads as "nothing
/// stored" and refuses writes — features degrade capability-flagged, never by silently
/// dropping a secret.
///
/// Semantics all implementations must uphold (mirrored from `KeychainStore`, the reference
/// implementation, and pinned by its test suite):
/// - `read` returns `nil` (not an error) when no entry exists.
/// - `write("")` deletes the entry, so an empty write round-trips as `read → nil`.
/// - `delete` of a missing entry is a no-op, not an error.
/// - `withoutUserInteraction` never blocks on a user prompt; a read that would need one throws.
/// - Values are secrets: implementations and callers must never log them.
public protocol SecretStore: Sendable {
    /// Returns the stored secret for `account`, or `nil` if no entry exists.
    func read(account: String) throws -> String?
    /// Writes `value` for `account`, replacing any existing entry. An empty `value` deletes.
    func write(_ value: String, account: String) throws
    /// Removes the stored entry for `account`. No-op if no entry exists.
    func delete(account: String) throws
    /// The same store, addressing the same entries, whose operations never wait on the user.
    ///
    /// Background work — anything the user didn't just click — must read secrets through this
    /// face (#1717): where the platform store would otherwise raise an authorization dialog (the
    /// macOS login-keychain "Anglesite wants to use your confidential information…" prompt, for an
    /// item this binary isn't on the ACL of), the operation fails instead, and the caller treats
    /// that as "not readable right now", not as "no secret". A store that can never prompt returns
    /// `self` — the protocol extension's default.
    var withoutUserInteraction: any SecretStore { get }
}

public extension SecretStore {
    /// Default for stores that never prompt: the same store.
    var withoutUserInteraction: any SecretStore { self }
}

/// Well-known account keys, shared across platform stores so the Settings UI, deploy path,
/// and onboarding all address the same slot regardless of backend.
public enum SecretAccounts {
    /// The Cloudflare API token used by `wrangler deploy`.
    public static let cloudflareToken = "cloudflare-api-token"
    /// The GitHub personal access token used for in-process git pushes (#653) and the GitHub
    /// REST API (#654). The app owns this credential: the old `gh auth login` flow left the
    /// token with `gh`, which the sandboxed app can neither spawn nor read.
    public static let gitHubToken = "github-token"
    /// Bearer token for the user's deployed Sandbox Control Worker (#66/#71) — the credential
    /// `HTTPSandboxControlClient` sends on `start`/`status`/`stop`. Distinct from
    /// `cloudflareToken` (a Cloudflare *API* token): this one is minted for the Control Worker
    /// during remote-runtime onboarding and never reaches api.cloudflare.com.
    public static let sandboxControlToken = "sandbox-control-token"

    /// The relay-issued webhook secret for one site's Workers Issues automation (#2095). Site-scoped
    /// like the POSSE slots below; the relay stores only its hash.
    public static func workerIssuesWebhookSecret(siteID: String) -> String {
        "worker-issues:\(siteID):webhook-secret"
    }

    /// The per-site domain-proof key for the Workers Issues relay (#2095 slice 5,
    /// `WorkerIssuesProof`). Only its hash is ever published or sent anywhere but the relay.
    public static func workerIssuesProofKey(siteID: String) -> String {
        "worker-issues:\(siteID):proof-key"
    }

    /// Site-scoped POSSE token slots. Account names include the stable site UUID so credentials
    /// never leak across two packages configured for different social accounts.
    public static func mastodonAccessToken(siteID: String) -> String {
        "posse:\(siteID):mastodon-access-token"
    }

    /// The Bluesky app password for the site's POSSE syndication — same site-scoped naming as
    /// ``mastodonAccessToken(siteID:)``, so two packages configured for different Bluesky
    /// accounts can never read each other's credential.
    public static func blueskyAppPassword(siteID: String) -> String {
        "posse:\(siteID):bluesky-app-password"
    }

    /// The ActivityPub actor's signing keypair (PKCS#8 PEM, private half only — the public half
    /// is re-derived on demand). App-generated once per site by `ActivityPubKeyProvisioning`
    /// (#363) and never regenerated: a rotated key breaks federation trust with existing
    /// followers, unlike the opaque tokens above which can be rotated freely.
    public static func activityPubPrivateKeyPem(siteID: String) -> String {
        "activitypub:\(siteID):private-key-pem"
    }

    /// Bearer token gating `@dwk/activitypub`'s owner-only publish endpoint
    /// (`POST <actor>/outbox`), which this app's Micropub-to-ActivityPub fan-out calls
    /// internally. App-generated random bytes, distinct from `activityPubPrivateKeyPem` — unlike
    /// the signing key, rotating this has no federation-trust consequence, but it still must
    /// never be a hardcoded constant (this endpoint's fan-out caller and target both live in the
    /// open-source template shipped to every site).
    public static func activityPubPublishToken(siteID: String) -> String {
        "activitypub:\(siteID):publish-token"
    }

    /// The Solid-OIDC OP's ES256 signing key (a private JWK, RFC 7518 §6.2.2), generated once per
    /// site by `SolidOidcKeyProvisioning` and never regenerated: rotating it would invalidate
    /// every access token `@dwk/solid-pod` has already accepted the corresponding JWKS entry for.
    public static func solidOidcSigningKeyJWK(siteID: String) -> String {
        "solid-oidc:\(siteID):signing-key-jwk"
    }

    /// Cloudflare OAuth credential slots (#1204) — four keys stored/cleared as one unit via
    /// ``SecretStore/readCloudflareOAuthCredential()``/``SecretStore/writeCloudflareOAuthCredential(_:)``/
    /// ``SecretStore/clearCloudflareOAuthCredential()``. Distinct from `cloudflareToken` (the legacy pasted
    /// custom token, kept read-only for existing users — see the design doc's Migration section).
    public static let cloudflareOAuthAccessToken = "cloudflare-oauth-access-token"
    public static let cloudflareOAuthRefreshToken = "cloudflare-oauth-refresh-token"
    public static let cloudflareOAuthExpiresAt = "cloudflare-oauth-expires-at"
    public static let cloudflareOAuthTokenEndpoint = "cloudflare-oauth-token-endpoint"
    /// All four OAuth slots, in the order they are cleared.
    public static let cloudflareOAuthSlots = [
        cloudflareOAuthAccessToken, cloudflareOAuthRefreshToken, cloudflareOAuthExpiresAt, cloudflareOAuthTokenEndpoint,
    ]

    /// GitHub App sign-in slots (#2310) — three keys stored/cleared as one unit via
    /// ``SecretStore/readGitHubOAuthCredential()``/``SecretStore/writeGitHubOAuthCredential(_:)``/
    /// ``SecretStore/clearGitHubOAuthCredential()``. Distinct from `gitHubToken` (the pasted
    /// personal access token, kept as a fallback for owners who connected before the sign-in).
    public static let gitHubOAuthAccessToken = "github-oauth-access-token"
    public static let gitHubOAuthRefreshToken = "github-oauth-refresh-token"
    public static let gitHubOAuthExpiresAt = "github-oauth-expires-at"

    /// The pepper `@dwk/webdav` mixes into its app-password hashing (`WEBDAV_PEPPER`). App-
    /// generated random bytes; unlike the signing key above, rotating this only invalidates
    /// existing app passwords (the user re-mints them), not a federation-trust relationship, but
    /// it's still generated once and persisted rather than regenerated per deploy.
    public static func webdavPepper(siteID: String) -> String {
        "webdav:\(siteID):pepper"
    }

    /// An EmDash site's `EMDASH_ENCRYPTION_KEY` (#2103), generated once by
    /// `EmDashWorkerConfig.encryptionKey(siteID:secretStore:)`.
    public static func emdashEncryptionKey(siteID: String) -> String {
        "emdash:\(siteID):encryption-key"
    }

    /// The site's own IndieAuth-issued DPoP-bound access token (V-4.3, #365) — what
    /// `MicrosubClient` presents to the site's deployed `/microsub` endpoint. Deliberately
    /// separate from `cloudflareToken`: this credential is minted by the site itself during
    /// `SiteIndieAuthClient` sign-in and never reaches api.cloudflare.com.
    public static func indieAuthAccessToken(siteID: String) -> String {
        "indieauth:\(siteID):access-token"
    }

    /// The raw private-key bytes (`DPoPKeyPair.persistedRepresentation`) bound to
    /// `indieAuthAccessToken`'s `cnf.jkt` — every resource request must sign its DPoP proof with
    /// this same key pair, so it's persisted alongside the token rather than regenerated per call.
    public static func indieAuthDPoPKey(siteID: String) -> String {
        "indieauth:\(siteID):dpop-key"
    }

    /// The AutoAuth token the Microsub reader presents when fetching a followed feed that gates
    /// its content behind IndieAuth (#1891 — storage slice 1 of #1571's outbound-authenticated-
    /// fetch follow-up). ``PrivateFeedSignIn`` writes it; nothing sends it to the reader yet. Keyed by both the site doing
    /// the following and the specific feed URL, so tokens for two different friends' feeds, or the
    /// same feed followed from two site packages, never collide. Distinct from
    /// ``indieAuthAccessToken(siteID:)``, which is the reader's own sign-in session with its
    /// *own* site's IndieAuth server, not a credential for fetching someone else's.
    public static func microsubFeedAutoAuthToken(siteID: String, feedURL: String) -> String {
        "microsub-autoauth:\(siteID):\(feedURL)"
    }

    /// The IndieAuth token the iOS Micropub posting client presents to the site's `/micropub`
    /// endpoint (#868). A distinct entry from ``indieAuthAccessToken(siteID:)`` (the Mac
    /// reader's Microsub credential): the two flows request different scopes and sign in
    /// independently, so one signing out or expiring must never clobber the other.
    public static func micropubAccessToken(siteID: String) -> String {
        "micropub:\(siteID):access-token"
    }

    /// The DPoP key pair bound to ``micropubAccessToken(siteID:)``'s `cnf.jkt` — same
    /// persist-alongside-the-token reasoning as ``indieAuthDPoPKey(siteID:)``.
    public static func micropubDPoPKey(siteID: String) -> String {
        "micropub:\(siteID):dpop-key"
    }

    /// Bearer token for a `.remote` ACP agent connection, keyed by the connection's `id` — there
    /// can be many connections, so this is a function, not a single constant like
    /// `cloudflareToken`/`gitHubToken`.
    public static func acpAgentToken(id: UUID) -> String {
        "acp-agent-token-\(id.uuidString)"
    }

    /// The raw private-key bytes (`DevicePairingKeyPair.persistedRepresentation`) for this
    /// device's Anywhere-runtime pairing identity (#1208 P2) — generated once per device, not
    /// per site.
    public static let devicePairingKey = "device-pairing-key"

    /// The API key for the single configured `ExternalLLMBackend` endpoint (#1482). Global, not
    /// per-connection — unlike `acpAgentToken(id:)`, there is only ever one external-LLM config.
    public static let externalLLMAPIKey = "external-llm-api-key"

    /// The site's atproto OAuth DPoP-bound access token (#1890) — minted by the site's own PDS
    /// authorization server, distinct from ``blueskyAppPassword(siteID:)`` (the credential this
    /// mechanism is meant to eventually replace, per the design doc's migration section).
    public static func atprotoOAuthAccessToken(siteID: String) -> String {
        "atproto-oauth:\(siteID):access-token"
    }

    /// The atproto OAuth refresh token. atproto rotates refresh tokens on every use — the value
    /// stored here must always be overwritten immediately with the newly-issued token, never the
    /// one that was just consumed.
    public static func atprotoOAuthRefreshToken(siteID: String) -> String {
        "atproto-oauth:\(siteID):refresh-token"
    }

    /// The raw private-key bytes (`DPoPKeyPair.persistedRepresentation`) bound to
    /// ``atprotoOAuthAccessToken(siteID:)``'s `cnf.jkt` — every resource request and refresh must
    /// sign its DPoP proof with this same key pair, so it's persisted alongside the tokens rather
    /// than regenerated per call. Same pattern as ``indieAuthDPoPKey(siteID:)``/``micropubDPoPKey(siteID:)``.
    public static func atprotoOAuthDPoPKey(siteID: String) -> String {
        "atproto-oauth:\(siteID):dpop-key"
    }
}

/// A stored Cloudflare OAuth credential: the access token used as a Cloudflare API bearer token,
/// its optional refresh token, expiry (when the server reported one), and the token endpoint URL
/// needed to refresh later without re-running OIDC discovery.
public struct CloudflareOAuthCredential: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let tokenEndpoint: URL

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?, tokenEndpoint: URL) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenEndpoint = tokenEndpoint
    }
}

/// A stored GitHub App user access token (#2310): the bearer token for git pushes and the GitHub
/// REST API, its refresh token and expiry when the App's tokens expire.
public struct GitHubOAuthCredential: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

public extension SecretStore {
    /// Read the Cloudflare API token under the shared account key.
    func readCloudflareToken() throws -> String? {
        try read(account: SecretAccounts.cloudflareToken)
    }

    /// Store the Cloudflare API token under the shared account key. Empty string clears.
    func writeCloudflareToken(_ token: String) throws {
        try write(token, account: SecretAccounts.cloudflareToken)
    }

    /// Clear the Cloudflare API token slot.
    func clearCloudflareToken() throws {
        try delete(account: SecretAccounts.cloudflareToken)
    }

    /// The GitHub token every GitHub caller uses (git pushes, repository creation, security
    /// alerts): the signed-in App token when there is one (#2310), else the pasted personal access
    /// token. Synchronous, so it can't refresh an expired App token; ``GitHubOAuthTokenSource``
    /// refreshes it before a publish.
    func readGitHubToken() throws -> String? {
        if let credential = try readGitHubOAuthCredential() { return credential.accessToken }
        return try readGitHubPersonalAccessToken()
    }

    /// Read only the pasted GitHub personal access token — what Settings ▸ Advanced ▸ Credentials
    /// shows and edits.
    func readGitHubPersonalAccessToken() throws -> String? {
        try read(account: SecretAccounts.gitHubToken)
    }

    /// Read the stored GitHub App sign-in, or `nil` when there is none.
    func readGitHubOAuthCredential() throws -> GitHubOAuthCredential? {
        guard let accessToken = try read(account: SecretAccounts.gitHubOAuthAccessToken), !accessToken.isEmpty
        else { return nil }
        let refreshToken = try read(account: SecretAccounts.gitHubOAuthRefreshToken).flatMap { $0.isEmpty ? nil : $0 }
        let expiresAt = try read(account: SecretAccounts.gitHubOAuthExpiresAt)
            .flatMap(Double.init)
            .map(Date.init(timeIntervalSince1970:))
        return GitHubOAuthCredential(accessToken: accessToken, refreshToken: refreshToken, expiresAt: expiresAt)
    }

    /// Store a GitHub App sign-in, replacing any existing one. The access token is written last:
    /// it is the slot ``readGitHubOAuthCredential()`` keys on, so a write that fails part-way
    /// leaves no access token paired with another sign-in's refresh token.
    func writeGitHubOAuthCredential(_ credential: GitHubOAuthCredential) throws {
        try delete(account: SecretAccounts.gitHubOAuthAccessToken)
        try write(credential.refreshToken ?? "", account: SecretAccounts.gitHubOAuthRefreshToken)
        try write(
            credential.expiresAt.map { String($0.timeIntervalSince1970) } ?? "",
            account: SecretAccounts.gitHubOAuthExpiresAt)
        try write(credential.accessToken, account: SecretAccounts.gitHubOAuthAccessToken)
    }

    /// Clear the GitHub App sign-in's three slots together. Tries every slot, then throws the
    /// first error.
    func clearGitHubOAuthCredential() throws {
        var firstError: (any Error)?
        for account in [
            SecretAccounts.gitHubOAuthAccessToken,
            SecretAccounts.gitHubOAuthRefreshToken,
            SecretAccounts.gitHubOAuthExpiresAt,
        ] {
            do { try delete(account: account) } catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
    }

    /// Store the GitHub personal access token under the shared account key. Empty string clears.
    func writeGitHubToken(_ token: String) throws {
        try write(token, account: SecretAccounts.gitHubToken)
    }

    /// Clear the GitHub personal access token slot.
    func clearGitHubToken() throws {
        try delete(account: SecretAccounts.gitHubToken)
    }

    /// Read the external LLM endpoint's API key under the shared account key.
    func readExternalLLMAPIKey() throws -> String? {
        try read(account: SecretAccounts.externalLLMAPIKey)
    }

    /// Store the external LLM endpoint's API key under the shared account key. Empty string clears.
    func writeExternalLLMAPIKey(_ key: String) throws {
        try write(key, account: SecretAccounts.externalLLMAPIKey)
    }

    /// Clear the external LLM endpoint's API key slot.
    func clearExternalLLMAPIKey() throws {
        try delete(account: SecretAccounts.externalLLMAPIKey)
    }

    /// Read the bearer token for a `.remote` ACP agent connection.
    func readACPAgentToken(id: UUID) throws -> String? {
        try read(account: SecretAccounts.acpAgentToken(id: id))
    }

    /// Store the bearer token for a `.remote` ACP agent connection. Empty string clears.
    func writeACPAgentToken(_ token: String, id: UUID) throws {
        try write(token, account: SecretAccounts.acpAgentToken(id: id))
    }

    /// Clear the bearer token for a `.remote` ACP agent connection.
    func clearACPAgentToken(id: UUID) throws {
        try delete(account: SecretAccounts.acpAgentToken(id: id))
    }

    /// Read the site's IndieAuth access token (V-4.3, #365).
    func readIndieAuthAccessToken(siteID: String) throws -> String? {
        try read(account: SecretAccounts.indieAuthAccessToken(siteID: siteID))
    }

    /// Store the site's IndieAuth access token. Empty string clears.
    func writeIndieAuthAccessToken(_ token: String, siteID: String) throws {
        try write(token, account: SecretAccounts.indieAuthAccessToken(siteID: siteID))
    }

    /// Read the DPoP key pair bound to the site's IndieAuth session, if any. `nil` when unset or
    /// the stored bytes no longer decode as a P-256 private key.
    func readIndieAuthDPoPKeyPair(siteID: String) throws -> DPoPKeyPair? {
        guard let base64 = try read(account: SecretAccounts.indieAuthDPoPKey(siteID: siteID)),
              let data = Data(base64Encoded: base64) else { return nil }
        return DPoPKeyPair(persistedRepresentation: data)
    }

    /// Store the DPoP key pair bound to the site's IndieAuth session.
    func writeIndieAuthDPoPKeyPair(_ keyPair: DPoPKeyPair, siteID: String) throws {
        try write(
            keyPair.persistedRepresentation.base64EncodedString(),
            account: SecretAccounts.indieAuthDPoPKey(siteID: siteID)
        )
    }

    /// Clear the site's IndieAuth access token and its bound DPoP key pair together — a token
    /// without its key (or vice versa) can never produce a valid proof, so the two are always
    /// cleared as one unit rather than leaving either behind.
    func clearIndieAuthSession(siteID: String) throws {
        try delete(account: SecretAccounts.indieAuthAccessToken(siteID: siteID))
        try delete(account: SecretAccounts.indieAuthDPoPKey(siteID: siteID))
    }

    /// Read the site's Micropub-flow IndieAuth access token (#868).
    func readMicropubAccessToken(siteID: String) throws -> String? {
        try read(account: SecretAccounts.micropubAccessToken(siteID: siteID))
    }

    /// Store the site's Micropub-flow IndieAuth access token. Empty string clears.
    func writeMicropubAccessToken(_ token: String, siteID: String) throws {
        try write(token, account: SecretAccounts.micropubAccessToken(siteID: siteID))
    }

    /// Read the DPoP key pair bound to the site's Micropub session, if any. `nil` when unset
    /// or the stored bytes no longer decode as a P-256 private key.
    func readMicropubDPoPKeyPair(siteID: String) throws -> DPoPKeyPair? {
        guard let base64 = try read(account: SecretAccounts.micropubDPoPKey(siteID: siteID)),
              let data = Data(base64Encoded: base64) else { return nil }
        return DPoPKeyPair(persistedRepresentation: data)
    }

    /// Store the DPoP key pair bound to the site's Micropub session.
    func writeMicropubDPoPKeyPair(_ keyPair: DPoPKeyPair, siteID: String) throws {
        try write(
            keyPair.persistedRepresentation.base64EncodedString(),
            account: SecretAccounts.micropubDPoPKey(siteID: siteID)
        )
    }

    /// Clear the site's Micropub token and its bound DPoP key pair together — same one-unit
    /// reasoning as ``clearIndieAuthSession(siteID:)``.
    func clearMicropubSession(siteID: String) throws {
        try delete(account: SecretAccounts.micropubAccessToken(siteID: siteID))
        try delete(account: SecretAccounts.micropubDPoPKey(siteID: siteID))
    }

    /// Read the site's atproto OAuth access token (#1890).
    func readATProtoOAuthAccessToken(siteID: String) throws -> String? {
        try read(account: SecretAccounts.atprotoOAuthAccessToken(siteID: siteID))
    }

    /// Store the site's atproto OAuth access token. Empty string clears.
    func writeATProtoOAuthAccessToken(_ token: String, siteID: String) throws {
        try write(token, account: SecretAccounts.atprotoOAuthAccessToken(siteID: siteID))
    }

    /// Read the site's atproto OAuth refresh token.
    func readATProtoOAuthRefreshToken(siteID: String) throws -> String? {
        try read(account: SecretAccounts.atprotoOAuthRefreshToken(siteID: siteID))
    }

    /// Store the site's atproto OAuth refresh token — atproto rotates this on every refresh, so
    /// callers overwrite it immediately with the newly-issued value, never the one that was just
    /// consumed.
    func writeATProtoOAuthRefreshToken(_ token: String, siteID: String) throws {
        try write(token, account: SecretAccounts.atprotoOAuthRefreshToken(siteID: siteID))
    }

    /// Read the DPoP key pair bound to the site's atproto OAuth session, if any. `nil` when unset
    /// or the stored bytes no longer decode as a P-256 private key.
    func readATProtoOAuthDPoPKeyPair(siteID: String) throws -> DPoPKeyPair? {
        guard let base64 = try read(account: SecretAccounts.atprotoOAuthDPoPKey(siteID: siteID)),
              let data = Data(base64Encoded: base64) else { return nil }
        return DPoPKeyPair(persistedRepresentation: data)
    }

    /// Store the DPoP key pair bound to the site's atproto OAuth session.
    func writeATProtoOAuthDPoPKeyPair(_ keyPair: DPoPKeyPair, siteID: String) throws {
        try write(
            keyPair.persistedRepresentation.base64EncodedString(),
            account: SecretAccounts.atprotoOAuthDPoPKey(siteID: siteID))
    }

    /// Clear the site's atproto OAuth access token, refresh token, and bound DPoP key pair
    /// together — a partial session (a token without its key, or vice versa) can never produce a
    /// valid proof, so all three are always cleared as one unit, mirroring
    /// ``clearIndieAuthSession(siteID:)``/``clearMicropubSession(siteID:)``.
    func clearATProtoOAuthSession(siteID: String) throws {
        try delete(account: SecretAccounts.atprotoOAuthAccessToken(siteID: siteID))
        try delete(account: SecretAccounts.atprotoOAuthRefreshToken(siteID: siteID))
        try delete(account: SecretAccounts.atprotoOAuthDPoPKey(siteID: siteID))
    }

    /// Read the AutoAuth token stored for a followed feed, if any (#1891).
    func readMicrosubFeedAutoAuthToken(siteID: String, feedURL: String) throws -> String? {
        try read(account: SecretAccounts.microsubFeedAutoAuthToken(siteID: siteID, feedURL: feedURL))
    }

    /// Store the AutoAuth token for a followed feed. Empty string clears.
    func writeMicrosubFeedAutoAuthToken(_ token: String, siteID: String, feedURL: String) throws {
        try write(token, account: SecretAccounts.microsubFeedAutoAuthToken(siteID: siteID, feedURL: feedURL))
    }

    /// Clear the AutoAuth token stored for a followed feed.
    func clearMicrosubFeedAutoAuthToken(siteID: String, feedURL: String) throws {
        try delete(account: SecretAccounts.microsubFeedAutoAuthToken(siteID: siteID, feedURL: feedURL))
    }

    /// Read the stored Cloudflare OAuth credential, or `nil` if none is stored (or the stored
    /// token endpoint doesn't parse as a URL — a credential without one can never be refreshed).
    func readCloudflareOAuthCredential() throws -> CloudflareOAuthCredential? {
        guard let accessToken = try read(account: SecretAccounts.cloudflareOAuthAccessToken), !accessToken.isEmpty,
              let tokenEndpointString = try read(account: SecretAccounts.cloudflareOAuthTokenEndpoint),
              let tokenEndpoint = URL(string: tokenEndpointString)
        else { return nil }
        let refreshToken = try read(account: SecretAccounts.cloudflareOAuthRefreshToken)
        let expiresAt = try read(account: SecretAccounts.cloudflareOAuthExpiresAt)
            .flatMap(Double.init)
            .map(Date.init(timeIntervalSince1970:))
        return CloudflareOAuthCredential(
            accessToken: accessToken, refreshToken: refreshToken, expiresAt: expiresAt,
            tokenEndpoint: tokenEndpoint)
    }

    /// Store a Cloudflare OAuth credential, replacing any existing one.
    func writeCloudflareOAuthCredential(_ credential: CloudflareOAuthCredential) throws {
        try write(credential.accessToken, account: SecretAccounts.cloudflareOAuthAccessToken)
        try write(credential.refreshToken ?? "", account: SecretAccounts.cloudflareOAuthRefreshToken)
        try write(
            credential.expiresAt.map { String($0.timeIntervalSince1970) } ?? "",
            account: SecretAccounts.cloudflareOAuthExpiresAt)
        try write(credential.tokenEndpoint.absoluteString, account: SecretAccounts.cloudflareOAuthTokenEndpoint)
    }

    /// Clear the stored Cloudflare OAuth credential's four slots together — a partial credential
    /// (e.g. an access token with no matching endpoint) can never be resolved, so they're always
    /// cleared as one unit, mirroring ``clearIndieAuthSession(siteID:)``. Tries all four even when
    /// one fails, then throws the first error, so one bad slot never leaves a refresh token behind.
    func clearCloudflareOAuthCredential() throws {
        var firstError: (any Error)?
        for account in SecretAccounts.cloudflareOAuthSlots {
            do { try delete(account: account) } catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
    }

    // #1208 P2 — these two slots are the ones that must become shared between `Anglesite.app` and
    // its `AnglesiteRemote` login-item helper: today each process reaches them through a
    // `KeychainStore()` whose implicit access group is derived from its own bundle ID, so the two
    // mint and sign with *different* device identities and the QR code the Settings pane publishes
    // doesn't match what the helper signs with. Nothing changes here when that is fixed — this
    // extension is store-agnostic by design. The fix is at the three concrete construction sites
    // (`DevicePairingSettingsView.generateQRCode()`, `anglesite-remote-helper`'s
    // `helperSigningKey()`, and any future one), each of which swaps `KeychainStore()` for
    // `KeychainStore(accessGroup: KeychainStore.sharedPairingAccessGroup)` once both bundles carry
    // the group in a `keychain-access-groups` entitlement. Checklist:
    // `Resources/AnglesiteRemote.entitlements` ▸ manual portal step 2.

    /// Read this device's pairing key pair, if any. `nil` when unset or the stored bytes no
    /// longer decode as a P-256 private key.
    func readDevicePairingKeyPair() throws -> DevicePairingKeyPair? {
        guard let base64 = try read(account: SecretAccounts.devicePairingKey),
              let data = Data(base64Encoded: base64) else { return nil }
        return DevicePairingKeyPair(persistedRepresentation: data)
    }

    /// Store this device's pairing key pair.
    func writeDevicePairingKeyPair(_ keyPair: DevicePairingKeyPair) throws {
        try write(keyPair.persistedRepresentation.base64EncodedString(), account: SecretAccounts.devicePairingKey)
    }
}

/// Placeholder store for platforms without a native secret-store implementation yet
/// (Linux until the libsecret store lands). Reads report "nothing stored" so token
/// resolution falls through to environment variables; writes fail loudly rather than
/// pretending a secret was persisted.
public struct UnavailableSecretStore: SecretStore {
    /// Thrown by ``write(_:account:)`` for any non-empty value — a loud failure, so a feature
    /// can never believe it persisted a secret on a platform that has nowhere to keep one.
    public struct WriteUnsupported: Error {}

    /// Creates the placeholder store. Stateless; every instance behaves identically.
    public init() {}

    /// Always `nil`: reporting "nothing stored" (rather than throwing) lets token resolution
    /// fall through to environment variables on platforms without a native store.
    public func read(account: String) throws -> String? { nil }

    /// Throws ``WriteUnsupported`` for any non-empty value. An empty `value` succeeds: the
    /// protocol contract says empty-write means delete, and deleting from a store that holds
    /// nothing is a successful no-op — only *persisting* is unsupported.
    public func write(_ value: String, account: String) throws {
        if value.isEmpty { return }
        throw WriteUnsupported()
    }

    /// No-op: the store holds nothing, and the ``SecretStore`` contract makes deleting a
    /// missing entry a success, not an error.
    public func delete(account: String) throws {}
}

/// Composition-root factory for the platform's default secret store. Call sites in the
/// portable core depend on `any SecretStore` and use this only as their production default;
/// tests and the app shell inject concrete stores directly.
public enum PlatformSecretStore {
    /// Returns the best store this platform has: `KeychainStore` where the Security framework
    /// exists, otherwise ``UnavailableSecretStore`` — the `#if` lives here so portable call
    /// sites never carry platform conditionals themselves.
    public static func make() -> any SecretStore {
        #if canImport(Security)
        KeychainStore()
        #else
        UnavailableSecretStore()
        #endif
    }
}
