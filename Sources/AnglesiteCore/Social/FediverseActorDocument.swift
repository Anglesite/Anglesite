import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The parts of an account's actor document that a move depends on (#2671, #2694).
struct FediverseActorDocument: Decodable, Sendable {
    struct Key: Decodable, Sendable { let publicKeyPem: String? }

    let id: String?
    let inbox: String?
    let publicKey: Key?
    /// The accounts that this one says are also its owner's.
    let alsoKnownAs: [String]
    /// The account that this one moved to.
    let movedTo: String?

    enum CodingKeys: String, CodingKey { case id, inbox, publicKey, alsoKnownAs, movedTo }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        inbox = try? container.decodeIfPresent(String.self, forKey: .inbox)
        publicKey = try? container.decodeIfPresent(Key.self, forKey: .publicKey)
        movedTo = try? container.decodeIfPresent(String.self, forKey: .movedTo)
        // JSON-LD writes a list of one as the bare value.
        alsoKnownAs = (try? container.decodeIfPresent([String].self, forKey: .alsoKnownAs))
            ?? (try? container.decodeIfPresent(String.self, forKey: .alsoKnownAs)).map { [$0] }
            ?? []
    }

    /// Reads the document at `url` as it is now, never from a cache.
    static func fetch(_ url: URL, transport: MastodonAccountClient.Transport) async throws -> Self {
        var request = URLRequest(url: url)
        // The answer from before a publish would fail the check.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(ActivityPubFollowersClient.acceptHeader, forHTTPHeaderField: "Accept")
        request.timeoutInterval = ActorProfileFetcher.timeout
        let (data, http) = try await transport(request)
        guard (200..<300).contains(http.statusCode) else {
            throw CommunityActorResolverError.requestFailed(
                status: http.statusCode, body: String(decoding: data.prefix(400), as: UTF8.self))
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
