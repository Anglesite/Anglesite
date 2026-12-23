import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Checks, on the live site and the old server, that a move can't fail or lose followers (#2671).
///
/// Mastodon refuses a move to an account that doesn't list the old one in `alsoKnownAs`, and each
/// follower's server checks the same list again. So the move page opens only after these pass.
struct MastodonMoveChecker: Sendable {
    typealias Transport = MastodonAccountClient.Transport

    /// Why the owner can't start the move yet.
    enum Problem: Error, Equatable, Sendable {
        /// The site's handle doesn't lead to the site's actor.
        case handleNotFound
        /// The site's actor can't be read, or can't take a follow.
        case siteCannotAcceptFollows(String)
        /// The live site doesn't list the old account.
        case oldAccountNotListed
        /// The live site refuses the app's own key, so it couldn't follow anyone.
        case keyRefused
        /// The old account already moved to some other account.
        case movedElsewhere(String)
        /// The old server can't be read.
        case oldServerUnreachable(String)

        /// Whether another publish can put it right.
        var publishingMayHelp: Bool {
            switch self {
            case .handleNotFound, .siteCannotAcceptFollows, .oldAccountNotListed, .keyRefused: true
            case .movedElsewhere, .oldServerUnreachable: false
            }
        }
    }

    /// The old server answers questions about the account only to people who are signed in there.
    struct PrivateServer: Error {}

    /// Where the old account is.
    enum MoveState: Equatable, Sendable {
        case notMoved
        /// It moved to this site.
        case movedHere
        case movedElsewhere(String)
    }

    let siteHandle: String
    let siteActor: URL
    let oldActor: String
    let username: String
    /// The site's publish key. `nil` on a Mac that has never published the site: ``moveState()``
    /// works without it, and ``siteProblem()`` reports it.
    let publishToken: String?
    let client: MastodonAccountClient
    let transport: Transport

    /// Runs every check. `nil` means that the owner can start the move.
    func problem() async -> Problem? {
        if let problem = await siteProblem() { return problem }
        do {
            if case .movedElsewhere(let other) = try await moveState() { return .movedElsewhere(other) }
            return nil
        } catch is PrivateServer {
            // The account was read while the owner was signed in, and Mastodon itself refuses to
            // move an account a second time.
            return nil
        } catch {
            return .oldServerUnreachable("\(error)")
        }
    }

    /// The checks on the live site alone.
    func siteProblem() async -> Problem? {
        let resolver = CommunityActorResolver(transport: transport)
        guard (try? await resolver.resolveActorID(siteHandle)) == siteActor.absoluteString else {
            return .handleNotFound
        }
        do {
            let actor = try await fetchActor(siteActor)
            guard actor.id == siteActor.absoluteString, actor.inbox?.isEmpty == false,
                  actor.publicKey?.publicKeyPem?.isEmpty == false
            else { return .siteCannotAcceptFollows("the actor has no inbox or key") }
            guard actor.alsoKnownAs.contains(oldActor) else { return .oldAccountNotListed }
        } catch {
            return .siteCannotAcceptFollows("\(error)")
        }
        guard let publishToken else { return .keyRefused }
        do {
            // Reads the owner-only list of requests. It changes nothing, and answers only when the
            // site holds the same key as the app.
            _ = try await CommunityMembershipClient(
                ownActorURL: siteActor, publishToken: publishToken, transport: transport).listFollowRequests()
        } catch CommunityMembershipError.requestFailed(let status, _) where [401, 403, 404].contains(status) {
            return .keyRefused
        } catch {
            return .siteCannotAcceptFollows("\(error)")
        }
        return nil
    }

    /// Asks the old server where the account is.
    ///
    /// Some servers answer the account lookup only to people who are signed in. Their actor
    /// document says the same thing in `movedTo`.
    ///
    /// - Throws: ``PrivateServer`` when the server refuses both without a sign-in.
    func moveState() async throws -> MoveState {
        do {
            guard let target = try await client.lookUp(username: username).moved else { return .notMoved }
            if let uri = target.uri { return state(movedTo: uri) }
            return "@\(target.acct)".caseInsensitiveCompare(siteHandle) == .orderedSame
                ? .movedHere : .movedElsewhere(target.acct)
        } catch let lookUpError {
            try Task.checkCancellation()
            guard let url = URL(string: oldActor) else { throw lookUpError }
            do {
                return try await fetchActor(url).movedTo.map(state(movedTo:)) ?? .notMoved
            } catch CommunityActorResolverError.requestFailed(401, _), CommunityActorResolverError.requestFailed(403, _) {
                if case MastodonAccountError.requestFailed(let status, _) = lookUpError, [401, 403].contains(status) {
                    throw PrivateServer()
                }
                throw lookUpError
            } catch {
                throw lookUpError
            }
        }
    }

    private func state(movedTo actor: String) -> MoveState {
        actor == siteActor.absoluteString ? .movedHere : .movedElsewhere(actor)
    }

    private struct ActorDocument: Decodable {
        struct Key: Decodable { let publicKeyPem: String? }
        let id: String?
        let inbox: String?
        let publicKey: Key?
        let alsoKnownAs: [String]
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
    }

    private func fetchActor(_ url: URL) async throws -> ActorDocument {
        var request = URLRequest(url: url)
        // The answer from before the publish would fail the check.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(ActivityPubFollowersClient.acceptHeader, forHTTPHeaderField: "Accept")
        request.timeoutInterval = ActorProfileFetcher.timeout
        let (data, http) = try await transport(request)
        guard (200..<300).contains(http.statusCode) else {
            throw CommunityActorResolverError.requestFailed(
                status: http.statusCode, body: String(decoding: data.prefix(400), as: UTF8.self))
        }
        return try JSONDecoder().decode(ActorDocument.self, from: data)
    }
}
