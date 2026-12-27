import Foundation

/// The site's single ActivityPub actor, as V-4.1 (#363) composed it into the template Worker.
///
/// One actor per site, at a permanently fixed IRI path. The WebFinger-visible *handle*
/// (`preferredUsername`) is owner-configurable (#1239, design doc
/// `2026-08-04-fediverse-handle-design.md`) via `.site-config`'s `AP_USERNAME` — see
/// `DeployCoordinator.resolveActivityPubUsername` — but the IRI path never changes: follows,
/// signatures, and caches all bind to it. It is `/users/site`, except for a site that already had
/// an actor when it came to Anglesite, which names that actor's address in ``slugKey`` (#2684).
/// `DeployCoordinator.activityPubActorAddressProblem` stops a publish that would change it.
public enum ActivityPubActor {
    /// The last part of the actor's address when `.site-config` names none. Must stay in step with
    /// `DEFAULT_ACTOR_SLUG` in `Resources/Template/worker/worker.ts`; `ActivityPubActorTests`
    /// locks the pair together, since nothing else would catch a rename. Independent of the
    /// owner-configurable handle (`AP_USERNAME`) — see this type's doc comment.
    public static let defaultSlug = "site"

    /// The `.site-config` key for the last part of an older actor's address, and the name of the
    /// Worker var it becomes.
    public static let slugKey = "AP_ACTOR_SLUG"

    /// The `.site-config` key that keeps an older actor's shared inbox at `/inbox`, and the name of
    /// the Worker var it becomes.
    public static let sharedInboxKey = "AP_SHARED_INBOX"

    /// The `.site-config` key for the actor's join date, and the name of the Worker var it becomes.
    /// A publish writes it for a new actor (``SocialWorkerProvisionTarget``). The owner of an older
    /// one can add the line by hand, because nothing on Cloudflare says how old it is.
    public static let publishedKey = "AP_PUBLISHED"

    /// ``slugKey``'s value as written, `nil` when unset or blank. Not validated: the Worker serves
    /// no actor for an unusable value, which is safer than one at the wrong address.
    public static func configuredSlug(siteDirectory: URL) -> String? {
        value(of: slugKey, siteDirectory: siteDirectory)
    }

    /// The last part of the site's actor address.
    public static func slug(siteDirectory: URL) -> String {
        guard let slug = configuredSlug(siteDirectory: siteDirectory),
            DeployCoordinator.isValidActivityPubUsername(slug)
        else { return defaultSlug }
        return slug
    }

    /// Whether other servers can still deliver to the site's `/inbox`.
    public static func keepsSharedInbox(siteDirectory: URL) -> Bool {
        value(of: sharedInboxKey, siteDirectory: siteDirectory)?.lowercased() == "true"
    }

    /// `https://<site>/users/<slug>` — the actor document, and the URL a Mastodon user pastes into
    /// search to find this site (until WebFinger ships, #366).
    ///
    /// - Parameters:
    ///   - siteURL: The site's public origin.
    ///   - siteDirectory: The site's `Source/`, whose `.site-config` can name an older address.
    public static func actorURL(siteURL: URL, siteDirectory: URL) -> URL {
        actorURL(siteURL: siteURL, slug: slug(siteDirectory: siteDirectory))
    }

    /// The actor's address for a known `slug`.
    static func actorURL(siteURL: URL, slug: String) -> URL {
        siteURL
            .appendingPathComponent("users")
            .appendingPathComponent(slug)
    }

    /// ``publishedKey``'s value as written, `nil` when unset or blank. The Worker shows no date for
    /// one that it can't read.
    public static func published(siteDirectory: URL) -> String? {
        value(of: publishedKey, siteDirectory: siteDirectory)
    }

    private static func value(of key: String, siteDirectory: URL) -> String? {
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        let value = WebsiteAnalyticsAsset.configValue(key, in: config)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}

// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin platforms
// (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The `OrderedCollection` head of the followers collection.
public struct FollowersCollection: Sendable, Equatable {
    /// The server-reported follower count — what the pane displays without fetching a single
    /// page. Paging itself follows `next` links and never counts against this.
    public let totalItems: Int
    /// `nil` when `totalItems == 0` — `@dwk/activitypub` omits `first` entirely for an empty
    /// collection, which is how the genuine empty state is detected without a second request.
    public let firstPage: URL?

    /// Memberwise init, public so tests can build fixture heads without a decoder round trip.
    public init(totalItems: Int, firstPage: URL?) {
        self.totalItems = totalItems
        self.firstPage = firstPage
    }
}

/// One `OrderedCollectionPage` of follower actor IRIs, newest follower first.
public struct FollowersPage: Sendable, Equatable {
    /// Follower actor IRIs on this page, in the server's newest-first order (preserved, not
    /// re-sorted — the client has nothing better to sort by than the server's own recency).
    public let items: [URL]
    /// `nil` on the last page. Paging follows this link rather than counting against
    /// `totalItems`, so the client never needs to know the server's page size.
    public let next: URL?

    /// Memberwise init, public so tests can build fixture pages without a decoder round trip.
    public init(items: [URL], next: URL?) {
        self.items = items
        self.next = next
    }
}

/// Failures reading the followers collection, shaped so the Fediverse pane can render them
/// directly — which is why bodies are pre-truncated (see
/// `ActivityPubFollowersClient.maximumErrorBodyCharacters`) rather than passed through raw.
public enum ActivityPubFollowersError: Error, Equatable, Sendable {
    /// Non-2xx, or a transport failure (`status: 0`). `503` means ActivityPub isn't provisioned
    /// for this site; `404` means the Worker isn't deployed. The pane distinguishes them.
    case requestFailed(status: Int, body: String)
    /// 2xx, but the body didn't decode as the expected AS2 shape. Carries the decoder's own
    /// description — diagnostic text for the Debug pane, not owner-facing copy.
    case decodingFailed(String)
}

/// Reads one site's public ActivityPub followers collection.
///
/// Mirrors `MicrosubClient`'s injectable-`Transport` shape so it unit-tests without real
/// networking — but deliberately carries no auth layer at all. Unlike Microsub, this collection
/// is served unauthenticated straight from the actor's Durable Object, so there is no bearer
/// token, no DPoP proof, and no nonce retry here.
public struct ActivityPubFollowersClient: Sendable {
    /// Injectable network seam: takes the fully-formed request, returns body + response. Tests
    /// substitute a canned closure; production uses ``defaultTransport``.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// The `Accept` AS2 requires; Fediverse servers content-negotiate on it and will serve HTML
    /// to a client that doesn't send it.
    static let acceptHeader =
        "application/activity+json, application/ld+json; profile=\"https://www.w3.org/ns/activitystreams\""

    /// A failure body becomes model state and then UI text, so it can't be unbounded: an
    /// origin-served nginx/Cloudflare error page is routinely tens of kilobytes and can be
    /// megabytes, and all of it would be retained by the model and pushed into a non-scrolling
    /// `Text`. Nothing past the first few hundred characters is ever diagnostic anyway.
    static let maximumErrorBodyCharacters = 400

    private let collectionURL: URL
    private let transport: Transport

    /// Creates a client for one site's collection.
    ///
    /// - Parameters:
    ///   - actorURL: the site's actor, from `ActivityPubActor`. The followers URL is derived from
    ///     it, so callers never construct (and can never mistype) collection URLs themselves.
    ///   - transport: injectable for tests; defaults to ``defaultTransport``, the capped
    ///     HTTPS-enforcing production path.
    public init(
        actorURL: URL,
        transport: @escaping Transport = ActivityPubFollowersClient.defaultTransport
    ) {
        self.init(collectionURL: actorURL.appendingPathComponent("followers"), transport: transport)
    }

    /// Reads the site's `following` collection, which has the same shape (#2671): the accounts that
    /// accepted this site's follow. One that hasn't answered yet isn't on it.
    static func following(actorURL: URL, transport: @escaping Transport) -> ActivityPubFollowersClient {
        ActivityPubFollowersClient(
            collectionURL: actorURL.appendingPathComponent("following"), transport: transport)
    }

    private init(collectionURL: URL, transport: @escaping Transport) {
        self.collectionURL = collectionURL
        self.transport = transport
    }

    /// The collection head: how many followers there are, and where page 1 lives.
    public func collection() async throws -> FollowersCollection {
        struct DTO: Decodable {
            let totalItems: Int
            let first: String?
        }
        let dto: DTO = try await fetch(collectionURL)
        return FollowersCollection(
            totalItems: dto.totalItems, firstPage: dto.first.flatMap(URL.init(string:)))
    }

    /// Every member, page by page.
    ///
    /// Stops at a page that adds nothing new, in case a server keeps sending `next` links.
    func allMembers() async throws -> Set<String> {
        var members: Set<String> = []
        var next = try await collection().firstPage
        while let url = next {
            let page = try await page(at: url)
            let before = members.count
            members.formUnion(page.items.map(\.absoluteString))
            next = members.count > before ? page.next : nil
        }
        return members
    }

    /// One page. Pass `FollowersCollection.firstPage`, then each returned `next` in turn.
    public func page(at url: URL) async throws -> FollowersPage {
        struct DTO: Decodable {
            let orderedItems: [String]?
            let next: String?
        }
        let dto: DTO = try await fetch(url)
        return FollowersPage(
            items: (dto.orderedItems ?? []).compactMap(URL.init(string:)),
            next: dto.next.flatMap(URL.init(string:)))
    }

    private func fetch<Response: Decodable>(_ url: URL) async throws -> Response {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.acceptHeader, forHTTPHeaderField: "Accept")
        request.timeoutInterval = NetworkTimeouts.activityPubFollowersRequest

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await transport(request)
        } catch {
            throw ActivityPubFollowersError.requestFailed(
                status: 0, body: Self.truncated(error.localizedDescription))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ActivityPubFollowersError.requestFailed(
                status: http.statusCode, body: Self.truncatedBody(data))
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw ActivityPubFollowersError.decodingFailed("\(error)")
        }
    }

    /// Decodes at most ``maximumErrorBodyCharacters``' worth of a failure body. The `Data` is
    /// sliced *before* decoding so a multi-megabyte error page is never materialized as a
    /// `String` at all; `String(decoding:as:)` repairs the UTF-8 sequence the slice may have cut
    /// in half rather than returning `nil` and losing the diagnostic entirely.
    static func truncatedBody(_ data: Data) -> String {
        // 4 bytes per character is UTF-8's worst case, so this prefix can't drop a character the
        // limit would have kept.
        truncated(String(decoding: data.prefix(maximumErrorBodyCharacters * 4), as: UTF8.self))
    }

    static func truncated(_ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maximumErrorBodyCharacters else { return trimmed }
        return trimmed.prefix(maximumErrorBodyCharacters) + "…"
    }

    /// Production transport: a plain `URLSession` request. The collection needs no credentials.
    public static let defaultTransport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
