import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let did = "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa"

/// Answers every request of a sign-in as `did` (`alice.example.com`). `ATProtoOAuthSignInTests`
/// covers the flow itself; here it only has to succeed or fail.
private actor FakeNetwork {
    private var answers: [String: String] = [
        "/dns-query": #"{"Status":0,"Answer":[{"type":16,"data":"\"did=\#(did)\""}]}"#,
        "/\(did)": ##"{"id":"\##(did)","alsoKnownAs":["at://alice.example.com"],"service":[{"id":"#atproto_pds","##
            + #""type":"AtprotoPersonalDataServer","serviceEndpoint":"https://pds.example.com"}]}"#,
        "/.well-known/oauth-protected-resource": #"{"authorization_servers":["https://auth.example.com"]}"#,
        "/.well-known/oauth-authorization-server": #"{"issuer":"https://auth.example.com","#
            + #""pushed_authorization_request_endpoint":"https://auth.example.com/par","#
            + #""authorization_endpoint":"https://auth.example.com/authorize","#
            + #""token_endpoint":"https://auth.example.com/token","#
            + #""require_pushed_authorization_requests":true,"client_id_metadata_document_supported":true,"#
            + #""authorization_response_iss_parameter_supported":true,"code_challenge_methods_supported":["S256"],"#
            + #""dpop_signing_alg_values_supported":["ES256"],"scopes_supported":["atproto"]}"#,
        "/par": #"{"request_uri":"urn:1","expires_in":299}"#,
        "/token": #"{"access_token":"access-1","refresh_token":"refresh-1","token_type":"DPoP","expires_in":3600,"#
            + #""sub":"\#(did)","scope":"atproto"}"#,
    ]
    private(set) var state: String?

    func set(_ path: String, _ body: String) { answers[path] = body }

    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        if url.path == "/par" {
            var form = URLComponents()
            form.percentEncodedQuery = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
            state = form.queryItems?.first { $0.name == "state" }?.value
        }
        let body = answers[url.path]
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil))
        return (Data((body ?? "").utf8), response)
    }

    func refusal(_ code: String) throws -> URL {
        let state = try #require(state)
        return try #require(URL(string: "https://auth.anglesite.dwk.io/atproto-callback?error=\(code)&state=\(state)"))
    }

    func callback() throws -> URL {
        let state = try #require(state)
        return try #require(URL(
            string: "https://auth.anglesite.dwk.io/atproto-callback?code=c&iss=https%3A%2F%2Fauth.example.com&state=\(state)"))
    }
}

/// The Social tab's Bluesky box (#1485). `.timeLimit`: see #1349.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct BlueskyAccountModelTests {
    private let store = InMemorySecretStore()
    private let network = FakeNetwork()
    private let logCenter = LogCenter()

    private func makeModel(
        environment: [String: String] = [:],
        timeout: Duration = .seconds(60),
        stallHintDelay: Duration = .seconds(60),
        present: ATProtoOAuthSignIn.Presenter? = nil
    ) -> BlueskyAccountModel {
        let network = network
        let transport: ATProtoOAuthClient.Transport = { try await network.respond($0) }
        let client = ATProtoOAuthClient(transport: transport)
        return BlueskyAccountModel(
            siteID: "site-a", configDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("no-site"),
            store: store, sessions: ATProtoOAuthSessions(client: client),
            credentials: POSSECredentialResolver.provider(secretStore: store, environment: environment),
            signInFlow: ATProtoOAuthSignIn(
                resolver: ATProtoIdentityResolver(transport: transport), client: client,
                metadataTransport: transport, present: present ?? { _ in try await network.callback() }),
            logCenter: logCenter, timeout: timeout, stallHintDelay: stallHintDelay)
    }

    private nonisolated static func neverReportsBack(_ url: URL) async throws -> URL {
        try await Task.sleep(for: .seconds(60)) // sleep-is-subject: a session that never reports back
        throw CancellationError()
    }

    private func signInAndWait(_ model: BlueskyAccountModel) async {
        model.signIn()
        while model.isSigningIn { await Task.yield() }
    }

    @Test func signingInStoresTheSessionAndNamesTheAccount() async throws {
        let model = makeModel()
        model.load()
        #expect(model.status == .notConnected)
        #expect(!model.isConnected)

        model.account = " @Alice.example.com "
        await signInAndWait(model)

        #expect(model.status == .connected(name: "alice.example.com"))
        #expect(model.failure == nil)
        #expect(model.account.isEmpty)
        #expect(try store.readATProtoOAuthSession(siteID: "site-a")?.did == did)
    }

    @Test func aNameThatIsNotAHandleIsRefusedWithoutAnyRequest() async {
        let model = makeModel(present: { _ in
            Issue.record("opened a sign-in window")
            throw CancellationError()
        })
        model.account = "alice"
        model.signIn()
        #expect(!model.isSigningIn)
        #expect(model.failure?.summary.contains("isn't a Bluesky handle") == true)
    }

    @Test func aFailureSaysWhatHappenedAndLogsTheReason() async {
        await network.set("/\(did)", "{}")
        let model = makeModel()
        model.account = "alice.example.com"
        await signInAndWait(model)

        #expect(model.status == .notConnected)
        #expect(model.failure?.summary.contains("alice.example.com") == true)
        #expect(model.failure?.detail != nil)
        while await logCenter.snapshot().isEmpty { await Task.yield() }
        #expect(await logCenter.snapshot().contains { $0.source == "bluesky-sign-in" })
    }

    @Test func cancelStopsTheSignInAndStoresNothing() async throws {
        let model = makeModel(stallHintDelay: .milliseconds(10), present: Self.neverReportsBack)
        model.account = "alice.example.com"
        model.signIn()
        while model.hint == nil { await Task.yield() }
        #expect(model.hint?.contains("Cancel") == true)

        model.cancel()
        #expect(!model.isSigningIn)
        #expect(model.hint == nil)
        #expect(model.failure == nil)
        #expect(try store.readATProtoOAuthSession(siteID: "site-a") == nil)
    }

    @Test func aServerErrorIsReportedAndDecliningIsNot() async {
        let network = network
        let refused = makeModel(present: { _ in try await network.refusal("invalid_scope") })
        refused.account = "alice.example.com"
        await signInAndWait(refused)
        #expect(refused.failure?.detail?.contains("invalid_scope") == true)

        let declined = makeModel(present: { _ in try await network.refusal("access_denied") })
        declined.account = "alice.example.com"
        await signInAndWait(declined)
        #expect(declined.failure == nil)
    }

    /// Opening a page in the site window releases the settings editor, and this model with it.
    @Test func aSignInFinishedAfterTheSettingsCloseIsStillStored() async throws {
        let network = network
        let (opened, reportOpened) = AsyncStream.makeStream(of: Void.self)
        let (mayFinish, finish) = AsyncStream.makeStream(of: Void.self)
        var model: BlueskyAccountModel? = makeModel(present: { _ in
            reportOpened.finish()
            for await _ in mayFinish {}
            return try await network.callback()
        })
        model?.account = "alice.example.com"
        model?.signIn()
        for await _ in opened {}
        model = nil
        finish.finish()
        while try store.readATProtoOAuthSession(siteID: "site-a") == nil { await Task.yield() }
        #expect(try store.readATProtoOAuthSession(siteID: "site-a")?.did == did)
    }

    @Test func cancelWhileTheSignInIsBeingStoredChangesNothing() async throws {
        let model = makeModel()
        model.account = "alice.example.com"
        model.signIn()
        while !model.isSaving, model.isSigningIn { await Task.yield() }
        model.cancel()
        while model.isSigningIn { await Task.yield() }
        // Whether or not the loop above caught the save, the box and the store agree.
        #expect(model.status == .connected(name: "alice.example.com"))
        #expect(!model.isSaving)
        #expect(try store.readATProtoOAuthSession(siteID: "site-a")?.did == did)
    }

    @Test func aDamagedSignInIsNotShownAsAnAppPasswordAndCanBeReplacedOrRemoved() async throws {
        try store.write("secret", account: SecretAccounts.blueskyAppPassword(siteID: "site-a"))
        let slot = SecretAccounts.atprotoOAuthSession(siteID: "site-a")
        let model = makeModel(environment: ["ANGLESITE_BLUESKY_IDENTIFIER": "alice.example.com"])
        try store.write("{}", account: slot)
        model.load()
        #expect(model.status == .signInUnreadable)
        #expect(model.isConnected)

        model.account = "alice.example.com"
        await signInAndWait(model)
        #expect(model.status == .connected(name: "alice.example.com"))

        try store.write("{}", account: slot)
        await model.disconnect()
        #expect(model.failure == nil)
        #expect(try store.read(account: slot) == nil)
    }

    @Test func aWindowThatNeverOpensIsReported() async {
        let model = makeModel(timeout: .milliseconds(50), present: Self.neverReportsBack)
        model.account = "alice.example.com"
        await signInAndWait(model)
        #expect(model.failure?.summary.contains("didn't open") == true)
    }

    @Test func anEndedSignInStaysTheSitesAccountAndOffersItsHandle() async throws {
        let model = makeModel()
        model.account = "alice.example.com"
        await signInAndWait(model)
        var session = try #require(try store.readATProtoOAuthSession(siteID: "site-a"))
        session.tokens = nil
        try store.writeATProtoOAuthSession(session, siteID: "site-a")

        model.load()
        #expect(model.status == .signInEnded(name: "alice.example.com"))
        #expect(model.isConnected)
        #expect(model.account == "alice.example.com")
    }

    @Test func anAppPasswordShowsAsSuchAndDisconnectingASignInKeepsIt() async throws {
        try store.write("secret", account: SecretAccounts.blueskyAppPassword(siteID: "site-a"))
        let model = makeModel(environment: ["ANGLESITE_BLUESKY_IDENTIFIER": "alice.example.com"])
        model.load()
        #expect(model.status == .appPassword(name: "alice.example.com"))

        await signInAndWait(model)
        #expect(model.status == .connected(name: "alice.example.com"))
        await model.disconnect()
        #expect(model.status == .appPassword(name: "alice.example.com"))
        await model.disconnect()
        #expect(model.status == .notConnected)
    }
}
