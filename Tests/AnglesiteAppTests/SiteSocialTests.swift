import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A followers collection with one follower, that counts how often it is asked for.
private actor FollowersServer {
    private(set) var requests = 0

    func respond(to request: URLRequest) -> (Data, HTTPURLResponse) {
        requests += 1
        let isPage = request.url?.query?.contains("page") == true
        let body = isPage
            ? #"{"orderedItems":["https://friend.example/users/kim"]}"#
            : #"{"totalItems":1,"first":"https://example.com/followers?page=1","type":"OrderedCollection"}"#
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), http)
    }
}

/// What `SiteSocial` decides about the surfaces it owns, with no window behind it. What each surface
/// does is covered by the tests of its own model.
@Suite("The social side of an open site", .timeLimit(.minutes(1)))
@MainActor
struct SiteSocialTests {
    /// A site that was never published, so no surface has an address to ask on the network.
    private func withSite(
        isValid: Bool = true, siteURL: String? = nil,
        _ body: @MainActor (SiteSocial, SiteStore.Site) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("site-social-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("News.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "News")
        let site = SiteStore.Site(
            id: "news", name: "News", packageURL: packageURL, isValid: isValid, missingSentinels: [])
        if let siteURL {
            try "SITE_URL=\(siteURL)\n".write(
                to: site.sourceDirectory.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        }
        let social = SiteSocial()
        social.openSite = { site }
        social.reader = MicrosubReaderModel(secretStore: InMemorySecretStore())
        social.moderation = ModerationModel(secretStore: InMemorySecretStore())
        try await body(social, site)
        social.stop()
    }

    @Test("nothing about old accounts can start before the site has loaded")
    func beforeTheSiteLoads() async throws {
        try await withSite { social, _ in
            #expect(!social.canMoveFromMastodon)
            #expect(social.moveFromMastodonAction == nil)
            #expect(!social.canKeepOldPosts)
            #expect(!social.canOpenModeration)
        }
    }

    @Test("an open site can move from Mastodon and keep its old posts, and one with missing files can't")
    func openSite() async throws {
        try await withSite { social, site in
            await social.start(for: CurrentSite(site), windowIsOpen: true)
            #expect(social.canMoveFromMastodon)
            #expect(social.canKeepOldPosts)

            let action = try #require(social.moveFromMastodonAction)
            action()
            #expect(social.mastodonMove.isPresented)
        }
        try await withSite(isValid: false) { social, site in
            await social.start(for: CurrentSite(site), windowIsOpen: true)
            #expect(!social.canMoveFromMastodon)
            #expect(!social.canKeepOldPosts)
        }
    }

    @Test("a window that closed while its site loaded doesn't go on with a move from Mastodon")
    func closedWhileLoading() async throws {
        try await withSite { social, site in
            await social.start(for: CurrentSite(site), windowIsOpen: false)
            #expect(!social.mastodonMove.isConfigured)
            #expect(!social.canMoveFromMastodon)
        }
    }

    @Test("a published community can be moderated, and has no account of its owner to move to it")
    func community() async throws {
        try await withSite { social, site in
            await social.start(for: CurrentSite(site), windowIsOpen: true)

            var settings = SiteSettings()
            settings.communityActorURL = URL(string: "https://example.com/actor")
            await social.refresh(settings: settings)
            #expect(social.isHostedCommunity)
            #expect(social.canOpenModeration)
            #expect(!social.canMoveFromMastodon)
            #expect(social.canKeepOldPosts)

            await social.refresh(settings: nil)
            #expect(!social.canOpenModeration)
            #expect(social.canMoveFromMastodon)
        }
    }

    @Test("looking for contacts among the followers loads them once, though the owner never opened Followers")
    func contactsNeedFollowers() async throws {
        let server = FollowersServer()
        try await withSite(siteURL: "https://example.com") { social, site in
            social.followers = FollowersModel(
                fetcher: ActorProfileFetcher(transport: { _ in throw ActorProfileError.requestFailed(status: 500) }),
                avatarLoader: AvatarLoader(transport: { _ in throw AvatarLoadError.requestFailed(status: 500) }),
                followersTransport: { await server.respond(to: $0) },
                secretStore: InMemorySecretStore())
            social.followers.configure(site: CurrentSite(site))

            let friend = try #require(URL(string: "https://friend.example/users/kim"))
            #expect(await social.candidateFollowerURLsForContactsMatching() == [friend])
            let requests = await server.requests
            #expect(await social.candidateFollowerURLsForContactsMatching() == [friend])
            #expect(await server.requests == requests)
        }
    }
}
