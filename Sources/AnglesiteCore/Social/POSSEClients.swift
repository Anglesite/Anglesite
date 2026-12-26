import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Injectable HTTP seam for the POSSE clients: a closure instead of `URLSession` directly, so
/// tests can stub platform responses without any network. Returns `HTTPURLResponse` (not
/// `URLResponse`) so callers never re-downcast; `POSSESyndicationCommand.defaultTransport` is
/// the production implementation.
public typealias POSSEHTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Failures from the direct-post POSSE clients. Each case carries the platform name so the
/// syndication log line can say *which* social account failed — one pass posts to several.
public enum POSSEClientError: Error, Equatable, LocalizedError, Sendable {
    /// The configured base/PDS URL couldn't produce a valid API endpoint.
    case invalidEndpoint
    /// The platform returned a non-2xx status for the post.
    case rejected(platform: String, status: Int)
    /// The platform answered 2xx but the body didn't decode to the expected shape.
    case invalidResponse(platform: String)

    /// Owner-readable message; surfaced in the debug pane via the syndication error log.
    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "The social account endpoint is invalid."
        case .rejected(let platform, let status): "\(platform) rejected the post (HTTP \(status))."
        case .invalidResponse(let platform): "\(platform) returned an invalid response."
        }
    }
}

/// Posts a status to a Mastodon (or Mastodon-API-compatible) server via `POST /api/v1/statuses`.
public enum MastodonPOSSEClient {
    private struct StatusResponse: Decodable { let url: URL }

    /// Publishes `post` (truncated to Mastodon's 500-character limit) and returns the status's
    /// public URL for the `syndication:` write-back.
    ///
    /// Duplicate protection relies on Mastodon's `Idempotency-Key` header: a retry after a
    /// crash re-sends the same key and the server returns the original status instead of
    /// creating a second one — see ``POSSEStableKey`` for how callers derive a stable key.
    ///
    /// - Throws: ``POSSEClientError`` for a bad endpoint, non-2xx status, or undecodable body.
    public static func post(
        _ post: POSSEPost,
        credentials: POSSECredentials.Mastodon,
        idempotencyKey: String,
        transport: POSSEHTTPTransport
    ) async throws -> URL {
        guard let endpoint = URL(string: "/api/v1/statuses", relativeTo: credentials.baseURL)?.absoluteURL else {
            throw POSSEClientError.invalidEndpoint
        }
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "status", value: post.text(limit: 500))]
        guard let encoded = components.percentEncodedQuery?.data(using: .utf8) else {
            throw POSSEClientError.invalidResponse(platform: "Mastodon")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = encoded
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            throw POSSEClientError.rejected(platform: "Mastodon", status: response.statusCode)
        }
        guard let result = try? JSONDecoder().decode(StatusResponse.self, from: data) else {
            throw POSSEClientError.invalidResponse(platform: "Mastodon")
        }
        return result.url
    }
}

/// Posts to Bluesky over the AT Protocol XRPC API: opens a session (see
/// ``AtprotoPutRecordClient/createSession(credentials:transport:)``), then creates an
/// `app.bsky.feed.post` record with a link facet and an external-card embed for the canonical URL.
public enum BlueskyPOSSEClient {
    private struct ByteSlice: Encodable { let byteStart: Int; let byteEnd: Int }
    private struct LinkFeature: Encodable {
        let type = "app.bsky.richtext.facet#link"
        let uri: URL
        enum CodingKeys: String, CodingKey { case type = "$type"; case uri }
    }
    private struct Facet: Encodable { let index: ByteSlice; let features: [LinkFeature] }
    private struct External: Encodable {
        let uri: URL
        let title: String
        let description: String
        let thumb: AtprotoPutRecordClient.BlobRef?
    }
    private struct Embed: Encodable {
        let type = "app.bsky.embed.external"
        let external: External
        enum CodingKeys: String, CodingKey { case type = "$type"; case external }
    }
    private struct PostRecord: Encodable {
        let type = "app.bsky.feed.post"
        let text: String
        let createdAt: String
        let facets: [Facet]
        let embed: Embed
        enum CodingKeys: String, CodingKey { case type = "$type"; case text, createdAt, facets, embed }
    }
    private struct CreateRecordRequest: Encodable {
        let repo: String
        let collection = "app.bsky.feed.post"
        let rkey: String
        let record: PostRecord
    }
    private struct CreateRecordResponse: Decodable { let uri: String }

    /// Publishes `post` (truncated to Bluesky's 300-character limit) and returns the post's
    /// public `bsky.app` URL for the `syndication:` write-back.
    ///
    /// Duplicate protection uses a caller-supplied deterministic `rkey` instead of an
    /// idempotency header (AT Protocol has none): a 409 conflict means the record already
    /// exists from an earlier attempt, so the client reconstructs and returns its stable
    /// public URL rather than failing — a crash-retry can never double-post.
    ///
    /// - Parameters:
    ///   - post: The source-derived copy to publish.
    ///   - credentials: The PDS origin and the account, by app password or Bluesky sign-in.
    ///   - recordKey: Deterministic record key, a TID (see `ATProtoRecordKey`); the same input
    ///     must always yield the same key or the 409-dedupe guarantee breaks.
    ///   - now: The record's `createdAt`; injected for test determinism.
    ///   - thumb: The post's cover image, already uploaded to the same PDS (see
    ///     ``AtprotoPutRecordClient/uploadBlob(data:mimeType:pdsURL:session:transport:)``), or
    ///     `nil` to post a plain link card. Uploading is the caller's job — this method only
    ///     embeds an already-resolved blob ref, so a failed upload never risks the post itself
    ///     (#1484).
    ///   - transport: HTTP seam (see ``POSSEHTTPTransport``).
    /// - Throws: ``POSSEClientError`` for a bad endpoint, non-2xx status (other than the
    ///   handled 409), or undecodable body.
    public static func post(
        _ post: POSSEPost,
        credentials: POSSECredentials.Bluesky,
        recordKey: String,
        now: Date,
        thumb: AtprotoPutRecordClient.BlobRef? = nil,
        transport: POSSEHTTPTransport
    ) async throws -> URL {
        let session = try await AtprotoPutRecordClient.createSession(credentials: credentials, transport: transport)
        let text = post.text(limit: 300)
        let link = post.canonicalURL.absoluteString
        guard let linkRange = text.range(of: link, options: .backwards) else {
            throw POSSEClientError.invalidResponse(platform: "Bluesky")
        }
        let byteStart = text.utf8.distance(from: text.utf8.startIndex, to: linkRange.lowerBound.samePosition(in: text.utf8) ?? text.utf8.startIndex)
        let byteEnd = byteStart + link.utf8.count
        let record = PostRecord(
            text: text,
            createdAt: ISO8601DateFormatter().string(from: now),
            facets: [Facet(index: ByteSlice(byteStart: byteStart, byteEnd: byteEnd), features: [LinkFeature(uri: post.canonicalURL)])],
            embed: Embed(external: External(uri: post.canonicalURL, title: post.title, description: post.summary, thumb: thumb))
        )
        let body = CreateRecordRequest(repo: session.did, rkey: recordKey, record: record)
        do {
            let response: CreateRecordResponse = try await AtprotoPutRecordClient.jsonRequest(
                path: "/xrpc/com.atproto.repo.createRecord",
                baseURL: credentials.pdsURL,
                body: body,
                session: session,
                transport: transport
            )
            guard let returnedKey = response.uri.split(separator: "/").last else {
                throw POSSEClientError.invalidResponse(platform: "Bluesky")
            }
            return publicURL(profile: session.profile, recordKey: String(returnedKey))
        } catch POSSEClientError.rejected(_, 409) {
            // A deterministic rkey makes a retry after a crash idempotent. Conflict means the
            // record already exists, so reconstruct its stable public URL.
            return publicURL(profile: session.profile, recordKey: recordKey)
        }
    }

    private static func publicURL(profile: String, recordKey: String) -> URL {
        if let url = URL(string: "https://bsky.app/profile/\(profile)/post/\(recordKey)") {
            return url
        }
        guard let fallback = URL(string: "https://bsky.app") else {
            fatalError("Static Bluesky URL is invalid")
        }
        return fallback
    }
}

/// Writes arbitrary records to a Bluesky-compatible PDS over `com.atproto.repo.putRecord` —
/// create-or-update, unlike `BlueskyPOSSEClient`'s `createRecord`. Used by
/// `StandardSitePublishCommand` for `site.standard.publication`/`site.standard.document`: with a
/// caller-supplied deterministic `rkey` (see `ATProtoRecordKey`), re-publishing after any crash or
/// content edit converges on the same record instead of erroring or duplicating, so there's no
/// 409-conflict special case to handle the way `BlueskyPOSSEClient.post` does.
public enum AtprotoPutRecordClient {
    private struct SessionRequest: Encodable { let identifier: String; let password: String }
    private struct SessionResponse: Decodable { let accessJwt: String; let did: String; let handle: String? }
    private struct PutRecordRequest<Record: Encodable>: Encodable {
        let repo: String
        let collection: String
        let rkey: String
        let record: Record
    }
    private struct PutRecordResponse: Decodable { let uri: String }

    /// The repo DID the record was written under, and the record's resulting at-URI.
    public struct Result: Equatable, Sendable {
        public let did: String
        public let uri: String
    }

    /// A `com.atproto.repo.strongRef` — an at-URI paired with its content hash. Used both as
    /// ``getRecord(collection:repo:rkey:pdsURL:session:transport:)``'s return shape and as the
    /// `site.standard.document` `bskyPostRef` field's value (v1.1, #1234): a strong reference
    /// tying a document to the Bluesky post it was cross-posted as.
    public struct StrongRef: Codable, Equatable, Sendable {
        public let uri: String
        public let cid: String

        /// Memberwise initializer.
        public init(uri: String, cid: String) {
            self.uri = uri
            self.cid = cid
        }
    }

    /// An uploaded blob's server-assigned reference, embeddable in a record field typed `blob`
    /// (`site.standard.publication`'s `icon`, `site.standard.document`'s `coverImage`). Mirrors
    /// the shape `com.atproto.repo.uploadBlob` returns verbatim, so it round-trips through
    /// ``uploadBlob(data:mimeType:pdsURL:session:transport:)`` and back into a record's JSON
    /// without any translation.
    public struct BlobRef: Codable, Equatable, Sendable {
        let type = "blob"
        public let ref: Link
        public let mimeType: String
        public let size: Int

        public struct Link: Codable, Equatable, Sendable {
            public let link: String
            enum CodingKeys: String, CodingKey { case link = "$link" }

            /// Memberwise initializer.
            public init(link: String) { self.link = link }
        }

        enum CodingKeys: String, CodingKey {
            case type = "$type"
            case ref, mimeType, size
        }

        /// Memberwise initializer, for tests constructing an expected value; production instances
        /// come from ``uploadBlob(data:mimeType:pdsURL:session:transport:)``'s decoded response.
        public init(ref: Link, mimeType: String, size: Int) {
            self.ref = ref
            self.mimeType = mimeType
            self.size = size
        }
    }

    /// An authenticated PDS session, reusable across multiple ``putRecord(collection:rkey:record:pdsURL:session:transport:)``
    /// calls — callers writing a batch of records (e.g. ``StandardSitePublishCommand``) should
    /// call ``createSession(credentials:transport:)`` once per run rather than once per record,
    /// since with an app password every call is a fresh login against the PDS.
    public struct Session: Sendable {
        /// How each request carries the session.
        enum Authorization: Sendable {
            case bearer(String)
            case dpop(ATProtoDPoPAuthorizer)
        }

        public let did: String
        /// The account's name in a `bsky.app` address: its handle when the PDS has just reported
        /// it, else its DID. A DID address works too, and still works after a handle change.
        let profile: String
        let authorization: Authorization

        /// Sends `request` as this session's account.
        func send(_ request: URLRequest, transport: POSSEHTTPTransport) async throws -> (Data, HTTPURLResponse) {
            switch authorization {
            case .bearer(let accessJwt):
                var request = request
                request.setValue("Bearer \(accessJwt)", forHTTPHeaderField: "Authorization")
                return try await transport(request)
            case .dpop(let authorizer):
                return try await authorizer.send(request, transport: transport)
            }
        }
    }

    /// Opens a session for `credentials`: logs in via `com.atproto.server.createSession` with an
    /// app password, or readies the stored Bluesky sign-in. Reuse the returned ``Session`` across
    /// every ``putRecord(collection:rkey:record:pdsURL:session:transport:)`` call in a batch
    /// instead of calling ``put(collection:rkey:record:credentials:transport:)`` per record — that
    /// convenience method opens a new one every time.
    ///
    /// - Throws: ``POSSEClientError`` for a bad endpoint, non-2xx status, or undecodable body;
    ///   ``ATProtoOAuthError/sessionExpired`` when the owner must sign in to Bluesky again,
    ///   or ``ATProtoOAuthError/storedSignInUnreadable(_:)``.
    public static func createSession(
        credentials: POSSECredentials.Bluesky,
        transport: POSSEHTTPTransport
    ) async throws -> Session {
        switch credentials.authentication {
        case .appPassword(let password):
            let session: SessionResponse = try await jsonRequest(
                path: "/xrpc/com.atproto.server.createSession",
                baseURL: credentials.pdsURL,
                body: SessionRequest(identifier: credentials.identifier, password: password),
                session: nil,
                transport: transport
            )
            return Session(
                did: session.did, profile: session.handle ?? session.did, authorization: .bearer(session.accessJwt))
        case .oauth(let account):
            // Refreshes the token if it is due, so a pass that can't publish says so once, up
            // front, like a failed app password login.
            _ = try await account.session()
            return Session(
                did: account.did, profile: account.did, authorization: .dpop(ATProtoDPoPAuthorizer(account: account)))
        case .unavailable(let error):
            throw error
        }
    }

    /// Writes `record` to `collection` at `rkey` in `session`'s repo, using an already-authenticated
    /// ``Session`` (see ``createSession(credentials:transport:)``) — no login per call.
    ///
    /// - Throws: ``POSSEClientError`` for a bad endpoint, non-2xx status, or undecodable body.
    public static func putRecord<Record: Encodable>(
        collection: String,
        rkey: String,
        record: Record,
        pdsURL: URL,
        session: Session,
        transport: POSSEHTTPTransport
    ) async throws -> Result {
        let body = PutRecordRequest(repo: session.did, collection: collection, rkey: rkey, record: record)
        let response: PutRecordResponse = try await jsonRequest(
            path: "/xrpc/com.atproto.repo.putRecord",
            baseURL: pdsURL,
            body: body,
            session: session,
            transport: transport
        )
        return Result(did: session.did, uri: response.uri)
    }

    /// Fetches `collection`/`rkey` from `repo` via `com.atproto.repo.getRecord`, returning its
    /// current at-URI + cid, or `nil` when the record doesn't exist (a 404 is the expected,
    /// non-error outcome — e.g. ``StandardSitePublishCommand``'s `bskyPostRef` linkage (v1.1,
    /// #1234) looks up a Bluesky post that may not have been cross-posted yet).
    ///
    /// - Throws: ``POSSEClientError`` for a bad endpoint, a non-2xx/404 status, or an undecodable
    ///   body.
    public static func getRecord(
        collection: String,
        repo: String,
        rkey: String,
        pdsURL: URL,
        session: Session,
        transport: POSSEHTTPTransport
    ) async throws -> StrongRef? {
        var components = URLComponents(url: pdsURL, resolvingAgainstBaseURL: true)
        components?.path = "/xrpc/com.atproto.repo.getRecord"
        components?.queryItems = [
            URLQueryItem(name: "repo", value: repo),
            URLQueryItem(name: "collection", value: collection),
            URLQueryItem(name: "rkey", value: rkey)
        ]
        guard let endpoint = components?.url else { throw POSSEClientError.invalidEndpoint }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        let (data, response) = try await session.send(request, transport: transport)
        if response.statusCode == 404 { return nil }
        guard (200..<300).contains(response.statusCode) else {
            throw POSSEClientError.rejected(platform: "Bluesky", status: response.statusCode)
        }
        struct GetRecordResponse: Decodable { let uri: String; let cid: String }
        guard let decoded = try? JSONDecoder().decode(GetRecordResponse.self, from: data) else {
            throw POSSEClientError.invalidResponse(platform: "Bluesky")
        }
        return StrongRef(uri: decoded.uri, cid: decoded.cid)
    }

    /// Deletes `collection`/`rkey` from `session`'s repo via `com.atproto.repo.deleteRecord` —
    /// used by ``StandardSitePublishCommand``'s unpublish pass (v1.1, #1234) for documents whose
    /// source post no longer exists. Idempotent server-side: deleting an already-absent record
    /// still returns 2xx, so callers don't need to check existence first.
    ///
    /// - Throws: ``POSSEClientError`` for a bad endpoint, non-2xx status, or undecodable body.
    public static func deleteRecord(
        collection: String,
        rkey: String,
        pdsURL: URL,
        session: Session,
        transport: POSSEHTTPTransport
    ) async throws {
        struct DeleteRecordRequest: Encodable { let repo: String; let collection: String; let rkey: String }
        guard let endpoint = URL(string: "/xrpc/com.atproto.repo.deleteRecord", relativeTo: pdsURL)?.absoluteURL else {
            throw POSSEClientError.invalidEndpoint
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(
            DeleteRecordRequest(repo: session.did, collection: collection, rkey: rkey)
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.send(request, transport: transport)
        guard (200..<300).contains(response.statusCode) else {
            throw POSSEClientError.rejected(platform: "Bluesky", status: response.statusCode)
        }
    }

    /// Uploads raw bytes via `com.atproto.repo.uploadBlob`, returning the server-assigned
    /// ``BlobRef`` to embed in a record's `blob`-typed field (`site.standard.publication.icon`,
    /// `site.standard.document.coverImage` — v1.1, #1234). The PDS enforces its own size ceiling;
    /// callers are expected to pre-check against the lexicon's stated limit (1 MB for both fields)
    /// before calling this, since a rejected upload here is reported as a generic HTTP failure.
    ///
    /// - Throws: ``POSSEClientError`` for a bad endpoint, non-2xx status, or undecodable body.
    public static func uploadBlob(
        data: Data,
        mimeType: String,
        pdsURL: URL,
        session: Session,
        transport: POSSEHTTPTransport
    ) async throws -> BlobRef {
        guard let endpoint = URL(string: "/xrpc/com.atproto.repo.uploadBlob", relativeTo: pdsURL)?.absoluteURL else {
            throw POSSEClientError.invalidEndpoint
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        let (responseData, response) = try await session.send(request, transport: transport)
        guard (200..<300).contains(response.statusCode) else {
            throw POSSEClientError.rejected(platform: "Bluesky", status: response.statusCode)
        }
        struct UploadBlobResponse: Decodable { let blob: BlobRef }
        guard let decoded = try? JSONDecoder().decode(UploadBlobResponse.self, from: responseData) else {
            throw POSSEClientError.invalidResponse(platform: "Bluesky")
        }
        return decoded.blob
    }

    /// Convenience for a single record write: ``createSession(credentials:transport:)`` followed by
    /// ``putRecord(collection:rkey:record:pdsURL:session:transport:)``. Writing more than one record
    /// in the same run (e.g. a publication plus its documents) should call those two directly and
    /// reuse the session instead — this logs in fresh every time it's called.
    ///
    /// - Throws: ``POSSEClientError`` for a bad endpoint, non-2xx status, or undecodable body.
    public static func put<Record: Encodable>(
        collection: String,
        rkey: String,
        record: Record,
        credentials: POSSECredentials.Bluesky,
        transport: POSSEHTTPTransport
    ) async throws -> Result {
        let session = try await createSession(credentials: credentials, transport: transport)
        return try await putRecord(
            collection: collection, rkey: rkey, record: record,
            pdsURL: credentials.pdsURL, session: session, transport: transport
        )
    }

    /// POSTs `body` and decodes the answer, for this client and ``BlueskyPOSSEClient``. `session`
    /// is `nil` only for the login itself.
    fileprivate static func jsonRequest<Body: Encodable, Response: Decodable>(
        path: String,
        baseURL: URL,
        body: Body,
        session: Session?,
        transport: POSSEHTTPTransport
    ) async throws -> Response {
        guard let endpoint = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw POSSEClientError.invalidEndpoint
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = if let session {
            try await session.send(request, transport: transport)
        } else {
            try await transport(request)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw POSSEClientError.rejected(platform: "Bluesky", status: response.statusCode)
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw POSSEClientError.invalidResponse(platform: "Bluesky")
        }
        return decoded
    }
}

/// Derives the deterministic identifiers both clients use for duplicate protection
/// (Mastodon's `Idempotency-Key`, and with `ATProtoRecordKey` Bluesky's `rkey`): the same site +
/// canonical URL + platform must always map to the same key so a crash-retry is recognized as the
/// same post.
public enum POSSEStableKey {
    /// Portable FNV-1a hash used only for deterministic idempotency identifiers, not security.
    public static func make(_ value: String) -> String {
        String(hash(value), radix: 16)
    }

    /// The hash that ``make(_:)`` writes in hex.
    static func hash(_ value: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}
