import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One site's Bluesky sign-in: component 5 of
/// `docs/superpowers/specs/2026-08-20-atproto-oauth-dpop-par-design.md`.
///
/// Stored whole, as one entry of the site's ``SecretStore``, not as one entry per token. atproto
/// retires a refresh token when it is used, so a crash between two separate writes could leave the
/// retired one paired with a new access token or another sign-in's key. A single write is either
/// the old sign-in or the new one.
public struct ATProtoOAuthSession: Codable, Equatable, Sendable {
    /// The credentials, all bound to `dpopKey`: none of them works without a proof signed by it.
    struct Tokens: Codable, Equatable, Sendable {
        let accessToken: String
        let refreshToken: String?
        let expiresAt: Date?
        /// ``DPoPKeyPair/persistedRepresentation``.
        let dpopKey: Data
    }

    /// The account's permanent ID.
    public let did: String
    /// The account's handle when the owner signed in, for display only: it can change.
    public let handle: String?
    /// The account's server, the only one that ever gets the access token.
    public let pdsURL: URL
    let issuer: String
    let tokenEndpoint: URL
    let revocationEndpoint: URL?
    /// `nil` once the server has ended the sign-in. The rest stays, so the app can name the
    /// account that needs signing in again.
    var tokens: Tokens?

    /// Whether the server ended this sign-in, so the owner has to sign in again.
    public var needsSignIn: Bool { tokens == nil }

    /// What to call the account in the app.
    public var displayName: String { handle ?? did }
}

extension ATProtoOAuthSession: CustomStringConvertible, CustomDebugStringConvertible {
    /// Names the account only, so a log line that interpolates a session never holds its tokens.
    public var description: String { "ATProtoOAuthSession(\(did)\(needsSignIn ? ", ended" : ""))" }
    public var debugDescription: String { description }
}

public extension SecretStore {
    /// The site's Bluesky sign-in, or `nil` when there is none.
    ///
    /// - Throws: ``ATProtoOAuthError/storedSignInUnreadable(_:)`` for an entry that isn't a sign-in
    ///   this version understands, or the store's own error.
    func readATProtoOAuthSession(siteID: String) throws -> ATProtoOAuthSession? {
        guard let text = try read(account: SecretAccounts.atprotoOAuthSession(siteID: siteID)) else { return nil }
        do {
            return try JSONDecoder().decode(ATProtoOAuthSession.self, from: Data(text.utf8))
        } catch {
            // Not `error`: a decoding error can quote the entry, which holds the tokens.
            throw ATProtoOAuthError.storedSignInUnreadable("the entry is damaged")
        }
    }

    /// Whether the site's Bluesky steps are skipped until the owner signs in again: the server
    /// ended the sign-in, or its entry is damaged. An error of the store itself doesn't count,
    /// because signing in again wouldn't fix it.
    func needsBlueskySignIn(siteID: String) -> Bool {
        do {
            return try readATProtoOAuthSession(siteID: siteID)?.needsSignIn ?? false
        } catch {
            return error is ATProtoOAuthError
        }
    }

    /// Stores the site's Bluesky sign-in, replacing any existing one. Go through
    /// ``ATProtoOAuthSessions``, which keeps a refresh in progress from undoing the write.
    internal func writeATProtoOAuthSession(_ session: ATProtoOAuthSession, siteID: String) throws {
        let data = try JSONEncoder().encode(session)
        try write(String(decoding: data, as: UTF8.self), account: SecretAccounts.atprotoOAuthSession(siteID: siteID))
    }

    /// Removes the site's Bluesky sign-in from this device.
    internal func clearATProtoOAuthSession(siteID: String) throws {
        try delete(account: SecretAccounts.atprotoOAuthSession(siteID: siteID))
    }
}

/// Keeps stored Bluesky sign-ins usable: refreshes the short-lived access token, saves what the
/// server returns, and records when the server has ended a sign-in.
///
/// An actor with one ``shared`` instance, for the same reason as ``GitHubOAuthTokenSource``: a
/// refresh token works once, and an atproto server may end the whole sign-in when it sees one
/// twice. Three publish passes and any number of open sites use these sign-ins, so for each site
/// one refresh runs at a time and everyone else waits for it.
public actor ATProtoOAuthSessions {
    public static let shared = ATProtoOAuthSessions()

    /// Refresh this long before the real expiry, so a token doesn't expire on its way to the server.
    static let refreshLeeway: TimeInterval = 60

    private let client: ATProtoOAuthClient
    private let now: @Sendable () -> Date
    private var refreshes: [String: Task<ATProtoOAuthSession, any Error>] = [:]

    public init(client: ATProtoOAuthClient = ATProtoOAuthClient(), now: (@Sendable () -> Date)? = nil) {
        self.client = client
        self.now = now ?? { Date() }
    }

    /// The site's sign-in with an access token that should work now, refreshed first if need be.
    ///
    /// - Parameter rejectedAccessToken: The access token the server has just refused, if any. It is
    ///   refreshed whatever its expiry says, unless another caller has replaced it already.
    /// - Throws: ``ATProtoOAuthError/sessionExpired`` when there is no sign-in or the server has
    ///   ended it. Any other error leaves the stored sign-in as it was.
    func validSession(
        siteID: String, in store: any SecretStore, rejectedAccessToken: String? = nil
    ) async throws -> ATProtoOAuthSession {
        // An actor is re-entrant across `await`, so the single flight needs an explicit task.
        if let refresh = refreshes[siteID] { return try await refresh.value }
        guard let session = try store.readATProtoOAuthSession(siteID: siteID), let tokens = session.tokens else {
            throw ATProtoOAuthError.sessionExpired
        }
        let expiresSoon = tokens.expiresAt.map { $0 <= now().addingTimeInterval(Self.refreshLeeway) } ?? false
        guard expiresSoon || tokens.accessToken == rejectedAccessToken else { return session }

        // Its own task, so cancelling the caller can't drop the new refresh token after the server
        // has retired the old one.
        let refresh = Task { try await self.refresh(session, tokens: tokens, siteID: siteID, in: store) }
        refreshes[siteID] = refresh
        defer { refreshes[siteID] = nil }
        return try await refresh.value
    }

    private func refresh(
        _ session: ATProtoOAuthSession, tokens: ATProtoOAuthSession.Tokens, siteID: String, in store: any SecretStore
    ) async throws -> ATProtoOAuthSession {
        var updated = session
        do {
            guard let refreshToken = tokens.refreshToken, let key = DPoPKeyPair(persistedRepresentation: tokens.dpopKey)
            else { throw ATProtoOAuthError.sessionExpired }
            let response = try await client.refresh(
                refreshToken: refreshToken, tokenEndpoint: session.tokenEndpoint, dpopKeyPair: key)
            guard response.sub == nil || response.sub == session.did else { throw ATProtoOAuthError.accountMismatch }
            updated.tokens = .init(response, dpopKey: tokens.dpopKey, replacing: refreshToken, issuedAt: now())
        } catch ATProtoOAuthError.sessionExpired {
            updated.tokens = nil
        }
        // The owner may have disconnected or signed in again meanwhile. That choice stands.
        guard try store.readATProtoOAuthSession(siteID: siteID)?.tokens == tokens else {
            throw ATProtoOAuthError.sessionExpired
        }
        try store.writeATProtoOAuthSession(updated, siteID: siteID)
        guard !updated.needsSignIn else { throw ATProtoOAuthError.sessionExpired }
        return updated
    }

    /// Stores a new sign-in for the site, replacing any existing one.
    public func save(_ session: ATProtoOAuthSession, siteID: String, in store: any SecretStore) throws {
        try store.writeATProtoOAuthSession(session, siteID: siteID)
    }

    /// Disconnects the site: forgets the sign-in here, then asks the server to end it. The local
    /// half is what the owner asked for, so it doesn't wait for the server.
    /// - Returns: The request to the server, when there is one, for a caller that wants its end.
    @discardableResult
    public func remove(siteID: String, from store: any SecretStore) throws -> Task<Void, Never>? {
        let session: ATProtoOAuthSession?
        do {
            session = try store.readATProtoOAuthSession(siteID: siteID)
        } catch ATProtoOAuthError.storedSignInUnreadable {
            session = nil  // Nothing to end at the server, but the owner can still remove it.
        }
        try store.clearATProtoOAuthSession(siteID: siteID)
        return session.flatMap { discard($0) }
    }

    /// Asks the server to end a sign-in that isn't stored here (any more).
    /// - Returns: The request, when the server takes one.
    @discardableResult
    public func discard(_ session: ATProtoOAuthSession) -> Task<Void, Never>? {
        guard let tokens = session.tokens, let endpoint = session.revocationEndpoint,
              let key = DPoPKeyPair(persistedRepresentation: tokens.dpopKey) else { return nil }
        let client = client
        return Task {
            await client.revoke(
                token: tokens.refreshToken ?? tokens.accessToken, revocationEndpoint: endpoint, dpopKeyPair: key)
        }
    }
}

extension ATProtoOAuthSession.Tokens {
    /// The tokens in `response`. A server that returns no new refresh token keeps the old one.
    init(
        _ response: ATProtoOAuthTokenResponse, dpopKey: Data, replacing refreshToken: String? = nil, issuedAt: Date
    ) {
        self.init(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken ?? refreshToken,
            expiresAt: response.expiresIn.map { issuedAt.addingTimeInterval(TimeInterval($0)) },
            dpopKey: dpopKey)
    }
}

/// A site's Bluesky sign-in as a publish pass uses it: where to find the tokens, never the tokens
/// themselves, which can change in the middle of a pass.
public struct ATProtoOAuthAccount: Sendable, Equatable {
    let siteID: String
    let did: String
    private let store: any SecretStore
    private let sessions: ATProtoOAuthSessions

    init(siteID: String, did: String, store: any SecretStore, sessions: ATProtoOAuthSessions) {
        self.siteID = siteID
        self.did = did
        self.store = store
        self.sessions = sessions
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.siteID == rhs.siteID && lhs.did == rhs.did
    }

    func session(rejectedAccessToken: String? = nil) async throws -> ATProtoOAuthSession {
        let session = try await sessions.validSession(
            siteID: siteID, in: store, rejectedAccessToken: rejectedAccessToken)
        // The owner switched accounts while this pass was running. Its records are the old one's.
        guard session.did == did else { throw ATProtoOAuthError.accountMismatch }
        return session
    }
}

/// Sends a pass's requests to the owner's PDS with a DPoP proof on each one (RFC 9449 §7), in
/// place of the app password session's bearer header.
actor ATProtoDPoPAuthorizer {
    private let account: ATProtoOAuthAccount
    /// The PDS's latest nonce. Reused on every request, so only the first one of a pass is sent twice.
    private var nonce: String?

    init(account: ATProtoOAuthAccount) {
        self.account = account
    }

    /// Sends `request`, answering the server's nonce challenge and refreshing a refused access
    /// token, each at most once per access token.
    func send(_ request: URLRequest, transport: POSSEHTTPTransport) async throws -> (Data, HTTPURLResponse) {
        var session = try await account.session()
        var hasRefreshed = false
        var hasAnsweredChallenge = false
        while true {
            let (signed, accessToken) = try sign(request, with: session)
            let (data, response) = try await transport(signed)
            let challenge = DPoPNonceChallenge.nonce(in: data, response: response)
            if let latest = response.value(forHTTPHeaderField: "DPoP-Nonce"), !latest.isEmpty { nonce = latest }
            if challenge != nil {
                guard !hasAnsweredChallenge else { return (data, response) }
                hasAnsweredChallenge = true
            } else if response.statusCode == 401, !hasRefreshed {
                session = try await account.session(rejectedAccessToken: accessToken)
                hasRefreshed = true
                hasAnsweredChallenge = false
            } else {
                return (data, response)
            }
        }
    }

    private func sign(_ request: URLRequest, with session: ATProtoOAuthSession) throws -> (URLRequest, String) {
        guard let tokens = session.tokens, let key = DPoPKeyPair(persistedRepresentation: tokens.dpopKey) else {
            throw ATProtoOAuthError.sessionExpired
        }
        // The access token goes to the account's own server and nowhere else, whatever URL a
        // caller built.
        guard let url = request.url, var target = URLComponents(url: url, resolvingAgainstBaseURL: true),
              url.scheme == "https", url.host == session.pdsURL.host, url.port == session.pdsURL.port
        else { throw POSSEClientError.invalidEndpoint }
        // `htu` is the request URL without query and fragment (RFC 9449 §4.2).
        target.query = nil
        target.fragment = nil
        guard let htu = target.string else { throw POSSEClientError.invalidEndpoint }
        var signed = request
        signed.setValue("DPoP \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        signed.setValue(
            try key.proof(
                htm: request.httpMethod ?? "GET", htu: htu, accessToken: tokens.accessToken, nonce: nonce),
            forHTTPHeaderField: "DPoP")
        return (signed, tokens.accessToken)
    }
}
