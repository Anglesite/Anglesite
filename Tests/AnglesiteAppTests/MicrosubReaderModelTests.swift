// Tests/AnglesiteAppTests/MicrosubReaderModelTests.swift
import Testing
import Foundation
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The Reader's owner-facing failure copy (#2292): a specific alert title, a summary that says
/// what to do, the thrown error under Show Details, and a Try Again that really reloads.
@Suite("MicrosubReaderModel")
@MainActor
struct MicrosubReaderModelTests {
    /// Flips a fake Microsub endpoint between failing and answering. The transport runs one
    /// request at a time in these tests, so a plain flag is enough.
    final class FailureSwitch: @unchecked Sendable {
        var failing = true
    }

    private static func makeSite() throws -> (site: CurrentSite, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("microsub-reader-model-test-\(UUID().uuidString)")
        let config = root.appendingPathComponent("Config")
        let source = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "DOMAIN=reader.example\n".write(
            to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let site = CurrentSite(
            id: "site-1", name: "Test Reader", packageURL: root,
            sourceDirectory: source, configDirectory: config)
        return (site, root)
    }

    /// A signed-in session in the store, so `configure(site:)` restores a Microsub client.
    private static func signedInStore() throws -> InMemorySecretStore {
        let store = InMemorySecretStore()
        try store.writeIndieAuthAccessToken("token", siteID: "site-1")
        try store.writeIndieAuthDPoPKeyPair(DPoPKeyPair(), siteID: "site-1")
        return store
    }

    private static func microsubTransport(_ failureSwitch: FailureSwitch) -> MicrosubClient.Transport {
        { request in
            if failureSwitch.failing {
                let http = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (Data("microsub boom".utf8), http)
            }
            let action = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "action" }?.value
            let body = action == "channels"
                ? #"{"channels":[{"uid":"c1","name":"Following"}]}"#
                : #"{"items":[],"paging":{}}"#
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), http)
        }
    }

    @Test("signing in before the site has a public URL names the next step and has no details")
    func startSignInWithoutSiteURL() async {
        let model = MicrosubReaderModel(secretStore: InMemorySecretStore())

        await model.startSignIn()

        #expect(model.errorTitle == "Couldn't Start Sign-In")
        #expect(model.errorMessage == "This site has no known public URL yet. Publish it at least once, then try again.")
        #expect(model.errorMessageDetail == nil)
        #expect(model.errorRetry == nil)
        #expect(model.signInState == .signedOut)

        model.dismissError()
        #expect(model.errorMessage == nil)
    }

    @Test("a failed sign-in start keeps the thrown error under Show Details only")
    func startSignInFailureHasDetails() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MicrosubReaderModel(
            secretStore: InMemorySecretStore(),
            indieAuthClient: SiteIndieAuthClient(transport: { _ in throw URLError(.notConnectedToInternet) }))
        model.configure(site: site)

        await model.startSignIn()

        #expect(model.errorTitle == "Couldn't Start Sign-In")
        #expect(model.errorMessage == "Anglesite couldn't start signing in to your site. Nothing was changed. Try again.")
        #expect(model.errorMessageDetail != nil)
        #expect(model.errorRetry == nil)
        #expect(model.signInState == .signedOut)
    }

    /// Choosing Website ▸ Reader… again doesn't reload a pane that's already showing, so the
    /// alert's Try Again is the retry, and it must really load again (#2326 review).
    @Test("a failed channel load offers Try Again, and Try Again loads the channels")
    func channelLoadFailureRetries() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let failureSwitch = FailureSwitch()
        let model = MicrosubReaderModel(
            secretStore: try Self.signedInStore(), microsubTransport: Self.microsubTransport(failureSwitch))
        model.configure(site: site)

        await model.loadChannels()

        #expect(model.errorTitle == "Couldn't Load Your Channels")
        #expect(model.errorMessage == "Anglesite couldn't load your Reader channels. The feeds you follow are unchanged. Click Try Again.")
        #expect(model.errorMessageDetail?.contains("microsub boom") == true)
        #expect(model.errorRetry != nil)

        failureSwitch.failing = false
        await model.retryAfterError()

        #expect(model.errorMessage == nil)
        #expect(model.errorRetry == nil)
        #expect(model.channels.map(\.id) == ["c1"])
    }

    /// `follow()` loads channels first when there are none. If that load fails, its alert —
    /// with details and Try Again — must stay, not be replaced by the "no channel" guard
    /// (#2326 review).
    @Test("following when the channel load fails keeps the channel-load failure")
    func followKeepsChannelLoadFailure() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MicrosubReaderModel(
            secretStore: try Self.signedInStore(), microsubTransport: Self.microsubTransport(FailureSwitch()))
        model.configure(site: site)
        model.followURLText = "https://feeds.example/blog"

        await model.follow()

        #expect(model.errorTitle == "Couldn't Load Your Channels")
        #expect(model.errorMessageDetail?.contains("microsub boom") == true)
        #expect(model.followURLText == "https://feeds.example/blog")
    }
}
