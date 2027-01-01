import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// #2310: GitHub App sign-in with the device flow — polling rules, refresh, storage, and the
/// installation check. All HTTP and waiting is faked.
@Suite struct GitHubDeviceSignInTests {
    // MARK: - Fakes

    /// Answers each request path from its own queue of scripted responses, and records requests.
    final class FakeGitHub: @unchecked Sendable {
        private let lock = NSLock()
        private var queues: [String: [(Int, String)]] = [:]
        private(set) var requests: [URLRequest] = []

        func enqueue(_ path: String, status: Int = 200, _ body: String) {
            lock.withLock { queues[path, default: []].append((status, body)) }
        }

        func requests(to path: String) -> [URLRequest] {
            lock.withLock { requests.filter { $0.url?.path == path } }
        }

        func body(of request: URLRequest) -> String {
            request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }

        var transport: GitHubAPITokenVerifier.Transport {
            { [self] request in
                let path = request.url?.path ?? ""
                let next: (Int, String)? = lock.withLock {
                    requests.append(request)
                    guard var queue = queues[path], !queue.isEmpty else { return nil }
                    let first = queue.removeFirst()
                    queues[path] = queue
                    return first
                }
                guard let (status, body) = next else { throw URLError(.notConnectedToInternet) }
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), response)
            }
        }
    }

    /// A clock that only moves when the fake sleep is called, and records each wait.
    final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_000_000)
        private(set) var waits: [TimeInterval] = []

        var now: @Sendable () -> Date { { [self] in lock.withLock { current } } }
        var sleep: GitHubDeviceFlowClient.Sleep {
            { [self] seconds in
                lock.withLock {
                    waits.append(seconds)
                    current = current.addingTimeInterval(seconds)
                }
            }
        }
        func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    }

    final class MemorySecretStore: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func read(account: String) throws -> String? { lock.withLock { values[account] } }
        func write(_ value: String, account: String) throws { lock.withLock { values[account] = value.isEmpty ? nil : value } }
        func delete(account: String) throws { _ = lock.withLock { values.removeValue(forKey: account) } }
    }

    struct StubVerifier: GitHubTokenVerifying {
        var result: Result<GitHubAccount, GitHubTokenVerifyError> = .success(GitHubAccount(login: "octo", name: "Octo", avatarURL: nil))
        func verify(token: String) async -> Result<GitHubAccount, GitHubTokenVerifyError> { result }
    }

    static let codePath = "/login/device/code"
    static let tokenPath = "/login/oauth/access_token"
    static let installationsPath = "/user/installations"
    static let codeBody = #"{"device_code":"dev-123","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
    static let tokenBody = #"{"access_token":"ghu_new","expires_in":28800,"refresh_token":"ghr_new","refresh_token_expires_in":15897600,"token_type":"bearer","scope":""}"#

    static func client(_ github: FakeGitHub, _ clock: FakeClock) -> GitHubDeviceFlowClient {
        GitHubDeviceFlowClient(transport: github.transport, sleep: clock.sleep, now: clock.now)
    }

    static let registration = GitHubAppRegistration(clientID: "Iv23client", slug: "anglesite")

    // MARK: - Device code

    @Test func requestCodeSendsClientIDAndParsesTheAnswer() async throws {
        let github = FakeGitHub()
        github.enqueue(Self.codePath, Self.codeBody)
        let authorization = try await Self.client(github, FakeClock()).requestCode(clientID: "Iv23client")

        #expect(authorization == GitHubDeviceAuthorization(
            deviceCode: "dev-123", userCode: "WDJB-MJHT",
            verificationURI: URL(string: "https://github.com/login/device")!, expiresIn: 900, interval: 5))
        let request = try #require(github.requests(to: Self.codePath).first)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(github.body(of: request) == "client_id=Iv23client")
    }

    @Test func requestCodeMapsDisabledDeviceFlow() async {
        let github = FakeGitHub()
        github.enqueue(Self.codePath, status: 400, #"{"error":"device_flow_disabled"}"#)
        await #expect(throws: GitHubDeviceFlowError.disabled) {
            try await Self.client(github, FakeClock()).requestCode(clientID: "Iv23client")
        }
    }

    @Test func requestCodeOfflineIsNetwork() async {
        await #expect(throws: GitHubDeviceFlowError.network) {
            try await Self.client(FakeGitHub(), FakeClock()).requestCode(clientID: "Iv23client")
        }
    }

    // MARK: - Polling

    static let authorization = GitHubDeviceAuthorization(
        deviceCode: "dev-123", userCode: "WDJB-MJHT",
        verificationURI: URL(string: "https://github.com/login/device")!, expiresIn: 900, interval: 5)

    @Test func pollWaitsWhilePendingThenReturnsTheToken() async throws {
        let github = FakeGitHub()
        let clock = FakeClock()
        github.enqueue(Self.tokenPath, #"{"error":"authorization_pending"}"#)
        github.enqueue(Self.tokenPath, #"{"error":"authorization_pending"}"#)
        github.enqueue(Self.tokenPath, Self.tokenBody)

        let token = try await Self.client(github, clock).waitForToken(clientID: "Iv23client", authorization: Self.authorization)

        #expect(token == GitHubOAuthToken(accessToken: "ghu_new", refreshToken: "ghr_new", expiresIn: 28800))
        #expect(clock.waits == [5, 5, 5])
        let body = github.body(of: try #require(github.requests(to: Self.tokenPath).first))
        #expect(body == "client_id=Iv23client&device_code=dev-123&grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code")
    }

    @Test func slowDownLengthensEveryLaterWait() async throws {
        let github = FakeGitHub()
        let clock = FakeClock()
        github.enqueue(Self.tokenPath, #"{"error":"slow_down","interval":10}"#)
        github.enqueue(Self.tokenPath, #"{"error":"authorization_pending"}"#)
        github.enqueue(Self.tokenPath, Self.tokenBody)

        _ = try await Self.client(github, clock).waitForToken(clientID: "Iv23client", authorization: Self.authorization)
        #expect(clock.waits == [5, 10, 10])
    }

    @Test func slowDownWithoutIntervalAddsFiveSeconds() async throws {
        let github = FakeGitHub()
        let clock = FakeClock()
        github.enqueue(Self.tokenPath, #"{"error":"slow_down"}"#)
        github.enqueue(Self.tokenPath, Self.tokenBody)

        _ = try await Self.client(github, clock).waitForToken(clientID: "Iv23client", authorization: Self.authorization)
        #expect(clock.waits == [5, 10])
    }

    @Test(arguments: [
        ("access_denied", GitHubDeviceFlowError.denied),
        ("expired_token", .expired),
        ("token_expired", .expired),
        ("device_flow_disabled", .disabled),
        ("incorrect_device_code", .rejected(code: "incorrect_device_code")),
    ])
    func pollErrorsEndTheWait(code: String, expected: GitHubDeviceFlowError) async {
        let github = FakeGitHub()
        github.enqueue(Self.tokenPath, #"{"error":"\#(code)"}"#)
        await #expect(throws: expected) {
            try await Self.client(github, FakeClock()).waitForToken(clientID: "Iv23client", authorization: Self.authorization)
        }
    }

    @Test func pollStopsAtTheCodesExpiry() async {
        let github = FakeGitHub()
        let clock = FakeClock()
        let short = GitHubDeviceAuthorization(
            deviceCode: "dev-123", userCode: "WDJB-MJHT",
            verificationURI: URL(string: "https://github.com/login/device")!, expiresIn: 12, interval: 5)
        for _ in 0..<5 { github.enqueue(Self.tokenPath, #"{"error":"authorization_pending"}"#) }

        await #expect(throws: GitHubDeviceFlowError.expired) {
            try await Self.client(github, clock).waitForToken(clientID: "Iv23client", authorization: short)
        }
        // Polls at 5 s and 10 s; the third wait ends past the 12 s expiry, so no third poll.
        #expect(github.requests(to: Self.tokenPath).count == 2)
    }

    @Test func cancellingTheTaskStopsPolling() async {
        let github = FakeGitHub()
        let client = GitHubDeviceFlowClient(
            transport: github.transport,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) })  // sleep-is-subject
        let task = Task { try await client.waitForToken(clientID: "Iv23client", authorization: Self.authorization) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(github.requests(to: Self.tokenPath).isEmpty)
    }

    // MARK: - Refresh

    @Test func refreshSendsNoClientSecret() async throws {
        let github = FakeGitHub()
        github.enqueue(Self.tokenPath, Self.tokenBody)
        let token = try await Self.client(github, FakeClock()).refresh(clientID: "Iv23client", refreshToken: "ghr_old")

        #expect(token.accessToken == "ghu_new")
        let body = github.body(of: try #require(github.requests(to: Self.tokenPath).first))
        #expect(body == "client_id=Iv23client&grant_type=refresh_token&refresh_token=ghr_old")
    }

    @Test func refreshBadTokenIsRejected() async {
        let github = FakeGitHub()
        github.enqueue(Self.tokenPath, #"{"error":"bad_refresh_token"}"#)
        await #expect(throws: GitHubDeviceFlowError.rejected(code: "bad_refresh_token")) {
            try await Self.client(github, FakeClock()).refresh(clientID: "Iv23client", refreshToken: "ghr_old")
        }
    }

    // MARK: - Storage

    @Test func signInTokenWinsOverThePastedToken() throws {
        let store = MemorySecretStore()
        try store.writeGitHubToken("github_pat_old")
        #expect(try store.readGitHubToken() == "github_pat_old")

        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(
            accessToken: "ghu_new", refreshToken: "ghr_new", expiresAt: Date(timeIntervalSince1970: 2_000_000)))
        #expect(try store.readGitHubToken() == "ghu_new")
        #expect(try store.readGitHubPersonalAccessToken() == "github_pat_old")
        #expect(try store.readGitHubOAuthCredential()?.expiresAt == Date(timeIntervalSince1970: 2_000_000))

        try store.clearGitHubOAuthCredential()
        #expect(try store.readGitHubToken() == "github_pat_old")
        #expect(try store.read(account: SecretAccounts.gitHubOAuthRefreshToken) == nil)
    }

    @Test func nonExpiringTokenStoresNoExpiryOrRefreshToken() throws {
        let store = MemorySecretStore()
        let token = GitHubOAuthToken(accessToken: "ghu_forever", refreshToken: nil, expiresIn: nil)
        try store.writeGitHubOAuthCredential(token.credential(issuedAt: Date()))
        #expect(try store.readGitHubOAuthCredential() == GitHubOAuthCredential(accessToken: "ghu_forever", refreshToken: nil, expiresAt: nil))
    }

    // MARK: - Token source

    @Test func tokenSourceLeavesAFreshTokenAlone() async throws {
        let store = MemorySecretStore()
        let clock = FakeClock()
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(
            accessToken: "ghu_ok", refreshToken: "ghr_ok", expiresAt: clock.now().addingTimeInterval(3600)))
        let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
            in: store, refresh: { _ in Issue.record("refreshed a fresh token"); throw GitHubDeviceFlowError.network }, now: clock.now)
        #expect(outcome == .unchanged)
    }

    @Test func tokenSourceRefreshesNearExpiry() async throws {
        let store = MemorySecretStore()
        let clock = FakeClock()
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(
            accessToken: "ghu_old", refreshToken: "ghr_old", expiresAt: clock.now().addingTimeInterval(60)))
        let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
            in: store,
            refresh: { refreshToken in
                #expect(refreshToken == "ghr_old")
                return GitHubOAuthToken(accessToken: "ghu_new", refreshToken: "ghr_new", expiresIn: 28800)
            },
            now: clock.now)
        #expect(outcome == .refreshed)
        #expect(try store.readGitHubOAuthCredential() == GitHubOAuthCredential(
            accessToken: "ghu_new", refreshToken: "ghr_new", expiresAt: clock.now().addingTimeInterval(28800)))
    }

    @Test func tokenSourceSignsOutWhenGitHubRefusesTheRefreshToken() async throws {
        let store = MemorySecretStore()
        try store.writeGitHubToken("github_pat_old")
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(
            accessToken: "ghu_old", refreshToken: "ghr_used", expiresAt: Date(timeIntervalSince1970: 0)))
        let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
            in: store, refresh: { _ in throw GitHubDeviceFlowError.rejected(code: "bad_refresh_token") })
        #expect(outcome == .signedOut)
        #expect(try store.readGitHubOAuthCredential() == nil)
        #expect(try store.readGitHubToken() == "github_pat_old")
    }

    @Test func tokenSourceSignsOutWhenTheRefreshTokenExpired() async throws {
        let store = MemorySecretStore()
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(
            accessToken: "ghu_old", refreshToken: "ghr_old", expiresAt: Date(timeIntervalSince1970: 0)))
        let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
            in: store, refresh: { _ in throw GitHubDeviceFlowError.expired })
        #expect(outcome == .signedOut)
        #expect(try store.readGitHubOAuthCredential() == nil)
    }

    @Test func tokenSourceSignsOutWhenGitHubNoLongerAcceptsTheToken() async throws {
        // Expiration off (no expiry): nothing to refresh, but the owner revoked the grant.
        let store = MemorySecretStore()
        try store.writeGitHubToken("github_pat_old")
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(accessToken: "ghu_revoked", refreshToken: nil, expiresAt: nil))
        let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
            in: store, refresh: { _ in throw GitHubDeviceFlowError.network },
            verifier: StubVerifier(result: .failure(.invalidToken)))
        #expect(outcome == .signedOut)
        #expect(try store.readGitHubOAuthCredential() == nil)
        #expect(try store.readGitHubToken() == "github_pat_old")
    }

    @Test func tokenSourceKeepsAnAcceptedToken() async throws {
        let store = MemorySecretStore()
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(accessToken: "ghu_ok", refreshToken: nil, expiresAt: nil))
        let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
            in: store, refresh: { _ in throw GitHubDeviceFlowError.network }, verifier: StubVerifier())
        #expect(outcome == .unchanged)
        #expect(try store.readGitHubOAuthCredential()?.accessToken == "ghu_ok")
    }

    @Test func tokenSourceKeepsTheTokenWhenTheCheckCantReachGitHub() async throws {
        let store = MemorySecretStore()
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(accessToken: "ghu_ok", refreshToken: nil, expiresAt: nil))
        for failure in [GitHubTokenVerifyError.network, .unavailable("rate limited")] {
            let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
                in: store, refresh: { _ in throw GitHubDeviceFlowError.network },
                verifier: StubVerifier(result: .failure(failure)))
            #expect(outcome == .failed)
        }
        #expect(try store.readGitHubOAuthCredential()?.accessToken == "ghu_ok")
    }

    @Test func tokenSourceKeepsTheSignInWhenOffline() async throws {
        let store = MemorySecretStore()
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(
            accessToken: "ghu_old", refreshToken: "ghr_old", expiresAt: Date(timeIntervalSince1970: 0)))
        let outcome = await GitHubOAuthTokenSource().refreshIfNeeded(
            in: store, refresh: { _ in throw GitHubDeviceFlowError.network })
        #expect(outcome == .failed)
        #expect(try store.readGitHubOAuthCredential()?.refreshToken == "ghr_old")
    }

    @Test func concurrentCallersShareOneRefresh() async throws {
        let store = MemorySecretStore()
        try store.writeGitHubOAuthCredential(GitHubOAuthCredential(
            accessToken: "ghu_old", refreshToken: "ghr_old", expiresAt: Date(timeIntervalSince1970: 0)))
        let source = GitHubOAuthTokenSource()
        let calls = FakeGitHub()  // used only as a thread-safe request counter
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let refresh: GitHubOAuthTokenSource.Refresh = { _ in
            _ = try await calls.transport(URLRequest(url: URL(string: "https://github.com/refresh")!))
            for await _ in gate { break }
            return GitHubOAuthToken(accessToken: "ghu_new", refreshToken: "ghr_new", expiresIn: 28800)
        }
        calls.enqueue("/refresh", "{}")
        calls.enqueue("/refresh", "{}")

        async let first = source.refreshIfNeeded(in: store, refresh: refresh)
        async let second = source.refreshIfNeeded(in: store, refresh: refresh)
        // Let both callers reach the actor before the refresh finishes.
        while calls.requests(to: "/refresh").isEmpty { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        open.yield()
        open.finish()
        let outcomes = await [first, second]

        #expect(outcomes == [.refreshed, .refreshed])
        #expect(calls.requests(to: "/refresh").count == 1)
    }

    // MARK: - Sign-in

    @Test func signInShowsTheCodeStoresTheTokenAndChecksAccess() async throws {
        let github = FakeGitHub()
        let clock = FakeClock()
        github.enqueue(Self.codePath, Self.codeBody)
        github.enqueue(Self.tokenPath, Self.tokenBody)
        github.enqueue(Self.installationsPath, #"{"total_count":1,"installations":[{"account":{"login":"Octo"},"repository_selection":"all"}]}"#)
        let store = MemorySecretStore()
        let shown = FakeGitHub()  // thread-safe recorder for the shown code

        let signIn = GitHubDeviceSignIn(
            registration: Self.registration, client: Self.client(github, clock), verifier: StubVerifier(), now: clock.now)
        let result = try await signIn.run(store: store) { authorization in
            shown.enqueue("/shown", authorization.userCode)
            _ = try? await shown.transport(URLRequest(url: URL(string: "https://x/shown")!))
        }

        #expect(result == GitHubDeviceSignIn.Result(account: GitHubAccount(login: "octo", name: "Octo", avatarURL: nil), access: .ready))
        #expect(shown.requests(to: "/shown").count == 1)
        #expect(try store.readGitHubOAuthCredential()?.accessToken == "ghu_new")
        let installations = try #require(github.requests(to: Self.installationsPath).first)
        #expect(installations.value(forHTTPHeaderField: "Authorization") == "Bearer ghu_new")
    }

    @Test(arguments: [
        #"{"total_count":0,"installations":[]}"#,
        #"{"total_count":1,"installations":[{"account":{"login":"octo"},"repository_selection":"selected"}]}"#,
        #"{"total_count":1,"installations":[{"account":{"login":"some-org"},"repository_selection":"all"}]}"#,
    ])
    func signInNeedsInstallWhenTheAppCantReachNewRepositories(installations: String) async throws {
        let github = FakeGitHub()
        github.enqueue(Self.codePath, Self.codeBody)
        github.enqueue(Self.tokenPath, Self.tokenBody)
        github.enqueue(Self.installationsPath, installations)
        let signIn = GitHubDeviceSignIn(
            registration: Self.registration, client: Self.client(github, FakeClock()), verifier: StubVerifier())
        let result = try await signIn.run(store: MemorySecretStore()) { _ in }
        #expect(result.access == .needsInstall)
    }

    @Test func signInStoresNothingWhenTheTokenDoesntVerify() async {
        let github = FakeGitHub()
        github.enqueue(Self.codePath, Self.codeBody)
        github.enqueue(Self.tokenPath, Self.tokenBody)
        let store = MemorySecretStore()
        let signIn = GitHubDeviceSignIn(
            registration: Self.registration, client: Self.client(github, FakeClock()),
            verifier: StubVerifier(result: .failure(.network)))
        await #expect(throws: GitHubDeviceFlowError.network) { try await signIn.run(store: store) { _ in } }
        #expect((try? store.readGitHubOAuthCredential()) == nil)
    }

    @Test func formBodyPercentEncodesReservedCharacters() {
        #expect(GitHubDeviceFlowClient.formBody(["b": "x y&z", "a": "1"]) == "a=1&b=x%20y%26z")
    }

    @Test("with the app's registration a sign-in that ends soon is refreshed, and without one nothing is asked")
    func refreshForRegistration() async throws {
        let store = MemorySecretStore(), github = FakeGitHub()
        let client = GitHubDeviceFlowClient(transport: github.transport)
        try store.writeGitHubOAuthCredential(.init(accessToken: "old", refreshToken: "r1", expiresAt: Date(timeIntervalSinceNow: 60)))
        #expect(await GitHubOAuthTokenSource().refreshIfNeeded(for: nil, in: store, client: client) == .unchanged)
        #expect(github.requests(to: "/login/oauth/access_token").isEmpty)

        github.enqueue("/login/oauth/access_token", #"{"access_token":"new","refresh_token":"r2","expires_in":28800}"#)
        let registration = GitHubAppRegistration(clientID: "Iv1.test", slug: "anglesite")
        #expect(await GitHubOAuthTokenSource().refreshIfNeeded(for: registration, in: store, client: client) == .refreshed)
        #expect(try store.readGitHubToken() == "new")
        #expect(github.requests(to: "/login/oauth/access_token").first.map(github.body)?.contains("client_id=Iv1.test") == true)
    }
}
