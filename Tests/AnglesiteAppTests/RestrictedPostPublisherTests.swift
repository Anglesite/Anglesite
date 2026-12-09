import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteAppCore
import AnglesiteCore
import AnglesiteIOS

/// `RestrictedPostPublisher` (#1566): the Mac composer's only Micropub-write path — creates a
/// restricted post directly via `MicropubClient`, never touching `Source/` or git. Injectable
/// `makeMicropubClient`, same faked-seam style as `TypedEntryEditorModelCMSModeTests`.
@Suite(.serialized)
struct RestrictedPostPublisherTests {
    private nonisolated static let endpoint = URL(string: "https://owner.example/micropub")!

    private nonisolated static func response(_ code: Int, headers: [String: String]? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: endpoint, statusCode: code, httpVersion: nil, headerFields: headers)!
    }

    @Test("isAvailable is true when the factory resolves a client")
    func isAvailableTrueWhenResolvable() async {
        let publisher = RestrictedPostPublisher(makeMicropubClient: { _, _ in
            MicropubClient(endpoint: Self.endpoint, accessToken: "tok", dpopKeyPair: DPoPKeyPair(),
                transport: { _ in (Data(), Self.response(200)) })
        })
        let available = await publisher.isAvailable(siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        #expect(available)
    }

    @Test("isAvailable is false when the factory resolves no session")
    func isAvailableFalseWhenUnresolvable() async {
        let publisher = RestrictedPostPublisher(makeMicropubClient: { _, _ in nil })
        let available = await publisher.isAvailable(siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        #expect(!available)
    }

    @Test("createPost sends a create with visibility: contacts and status: published")
    func createPostSendsContactsVisibility() async throws {
        nonisolated(unsafe) var capturedProperties: [String: [Any]]?
        let publisher = RestrictedPostPublisher(makeMicropubClient: { _, _ in
            MicropubClient(endpoint: Self.endpoint, accessToken: "tok", dpopKeyPair: DPoPKeyPair(),
                transport: { request in
                    let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                    capturedProperties = body?["properties"] as? [String: [Any]]
                    return (Data(), Self.response(201, headers: ["Location": "https://owner.example/2026/my-post"]))
                })
        })
        let outcome = await publisher.createPost(
            title: "Hello", body: "Body text", siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        #expect(outcome == .success)
        let properties = try #require(capturedProperties)
        #expect(properties["visibility"] as? [String] == ["contacts"])
        #expect(properties["post-status"] as? [String] == ["published"])
        #expect(properties["content"] as? [String] == ["Body text"])
    }

    @Test("createPost reports failed when no session resolves")
    func createPostFailedWhenUnresolvable() async {
        let publisher = RestrictedPostPublisher(makeMicropubClient: { _, _ in nil })
        let outcome = await publisher.createPost(
            title: "Hello", body: "Body", siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        guard case .failed = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
    }

    @Test("createPost surfaces a distinct message on 401")
    func createPostReauthMessage() async {
        let publisher = RestrictedPostPublisher(makeMicropubClient: { _, _ in
            MicropubClient(endpoint: Self.endpoint, accessToken: "tok", dpopKeyPair: DPoPKeyPair(),
                transport: { _ in (Data(), Self.response(401)) })
        })
        let outcome = await publisher.createPost(
            title: "Hello", body: "Body", siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        guard case .failed(let reason) = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
        #expect(reason.localizedCaseInsensitiveContains("sign in"))
    }

    @Test("a plain request failure says the site didn't accept the post, with the status only in detail")
    func createPostRequestFailedMessage() async {
        let publisher = RestrictedPostPublisher(makeMicropubClient: { _, _ in
            MicropubClient(endpoint: Self.endpoint, accessToken: "tok", dpopKeyPair: DPoPKeyPair(),
                transport: { _ in (Data("invalid h-entry".utf8), Self.response(400)) })
        })
        let outcome = await publisher.createPost(
            title: "Hello", body: "Body", siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        guard case .contentFailed(let failure) = outcome else {
            Issue.record("expected .contentFailed, got \(outcome)")
            return
        }
        // The exact sentence, not just "some failure": a plain 400 (invalid mf2, an unrecognized
        // property value, etc.) is a real, user-reachable outcome of this feature (#2292).
        #expect(failure.summary == "Your site didn't accept this post. Your post is still in this window. Check the post, then try again.")
        #expect(!failure.summary.contains("HTTP"))
        #expect(!failure.summary.contains("MicropubError"))
        // The status and the site's answer go under Show Details.
        #expect(failure.detail?.contains("HTTP 400") == true)
        #expect(failure.detail?.contains("invalid h-entry") == true)
    }

    @Test("a 5xx and an unreachable site each get owner copy with no code in the summary")
    func createPostTransportFailureMessages() async {
        let serverError = RestrictedPostPublisher(makeMicropubClient: { _, _ in
            MicropubClient(endpoint: Self.endpoint, accessToken: "tok", dpopKeyPair: DPoPKeyPair(),
                transport: { _ in (Data(), Self.response(503)) })
        })
        let serverOutcome = await serverError.createPost(
            title: "Hello", body: "Body", siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        guard case .contentFailed(let serverFailure) = serverOutcome else {
            Issue.record("expected .contentFailed, got \(serverOutcome)")
            return
        }
        // A 5xx can come after the site stored the post: the copy sends the owner to check first.
        #expect(serverFailure.summary == "Your site's server had a problem. Your post is still in this window. In a few minutes, check your site's posts before you publish it again.")
        #expect(serverFailure.detail?.contains("HTTP 503") == true)

        let offline = RestrictedPostPublisher(makeMicropubClient: { _, _ in
            MicropubClient(endpoint: Self.endpoint, accessToken: "tok", dpopKeyPair: DPoPKeyPair(),
                transport: { _ in throw URLError(.notConnectedToInternet) })
        })
        let offlineOutcome = await offline.createPost(
            title: "Hello", body: "Body", siteID: "site-1", sourceDirectory: URL(filePath: "/tmp/site"))
        guard case .contentFailed(let offlineFailure) = offlineOutcome else {
            Issue.record("expected .contentFailed, got \(offlineOutcome)")
            return
        }
        #expect(offlineFailure.summary == "Anglesite couldn't reach your site. Your post is still in this window. Check your connection, then try again.")
    }

    @Test("an unreadable answer to a create says the post may already be published")
    func createPostUnconfirmedMessage() {
        let failure = RestrictedPostPublisher.failure(for: .decodingFailed("create response had no Location header"))
        #expect(failure.summary == "Anglesite couldn't confirm that your site published this post. Your post is still in this window. Check your site's posts before you publish it again.")
        #expect(failure.detail?.contains("no Location header") == true)
    }
}
