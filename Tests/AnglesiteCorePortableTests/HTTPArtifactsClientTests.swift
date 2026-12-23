import Foundation
import Testing
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Scripts the Artifacts API: answers by method and path suffix, and records every request.
final class ArtifactsAPIStub: @unchecked Sendable {
    static let account = "a512f9f4b2868e12e6ad44a191fd5b96"

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let answer: @Sendable (_ request: URLRequest, _ index: Int) -> (status: Int, json: String)

    init(_ answer: @escaping @Sendable (_ request: URLRequest, _ index: Int) -> (status: Int, json: String)) {
        self.answer = answer
    }

    convenience init(status: Int, json: String) { self.init { _, _ in (status, json) } }

    var requests: [URLRequest] { lock.withLock { recorded } }

    var client: HTTPArtifactsClient {
        HTTPArtifactsClient(transport: { request in
            let index = self.lock.withLock { () -> Int in
                self.recorded.append(request)
                return self.recorded.count - 1
            }
            let (status, json) = self.answer(request, index)
            return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        })
    }

    /// Cloudflare's reply to a repository request, for a remote in `account`.
    static func created(_ name: String, account: String = ArtifactsAPIStub.account, namespace: String = "anglesite") -> String {
        #"{"success":true,"errors":[],"messages":[],"result":{"id":"r1","name":"\#(name)","description":null,"default_branch":"main","#
            + #""remote":"https://\#(account).artifacts.cloudflare.net/git/\#(namespace)/\#(name).git","token":"art_v2_x_00?expires=1"}}"#
    }

    static let token = #"{"success":true,"errors":[],"messages":[],"result":{"id":"t1","plaintext":"art_v2_x_abc123?expires=1766450000","scope":"write","expires_at":"2026-12-23T00:00:00Z"}}"#
    static let nameTaken = #"{"success":false,"errors":[{"code":10201,"message":"Repository already exists"}],"messages":[],"result":null}"#
}

@Suite struct HTTPArtifactsClientTests {
    private let site = ArtifactsRemote(accountID: ArtifactsAPIStub.account, repo: "my-site")!
    private var namespacePath: String { "/client/v4/accounts/\(ArtifactsAPIStub.account)/artifacts/namespaces/anglesite" }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    }

    @Test func createRepoPostsToTheSiteNamespace() async throws {
        let stub = ArtifactsAPIStub(status: 201, json: ArtifactsAPIStub.created("my-site"))
        let created = try await stub.client.createRepo(site, defaultBranch: "draft", token: "tok")
        #expect(created == site)
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == namespacePath + "/repos")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let sent = try body(request)
        #expect(sent["name"] as? String == "my-site")
        #expect(sent["default_branch"] as? String == "draft")
    }

    @Test("a reply that names another host, account or namespace is refused, because the site is pushed there", arguments: [
        #"{"success":true,"errors":[],"result":{"remote":"https://example.com/git/anglesite/my-site.git"}}"#,
        ArtifactsAPIStub.created("my-site", account: "ffffffffffffffffffffffffffffffff"),
        ArtifactsAPIStub.created("my-site", namespace: "other"),
        "not json",
    ])
    func createRepoRefusesAnotherRemote(json: String) async {
        await #expect(throws: ArtifactsAPIError.malformedResponse) {
            _ = try await ArtifactsAPIStub(status: 201, json: json).client.createRepo(site, defaultBranch: "main", token: "t")
        }
    }

    @Test("failures map to one error each", arguments: [
        (409, "{}", ArtifactsAPIError.nameAlreadyExists),
        (400, ArtifactsAPIStub.nameTaken, .nameAlreadyExists),
        (200, ArtifactsAPIStub.nameTaken, .nameAlreadyExists),
        (400, #"{"success":false,"errors":[{"code":10101,"message":"Invalid repo name"}],"result":null}"#, .api(message: "Invalid repo name")),
        (401, "{}", .unauthorized(status: 401)),
        (403, "{}", .unauthorized(status: 403)),
        (404, "{}", .http(status: 404)),
        (500, "oops", .http(status: 500)),
    ])
    func createRepoFailures(status: Int, json: String, expected: ArtifactsAPIError) async {
        await #expect(throws: expected) {
            _ = try await ArtifactsAPIStub(status: status, json: json).client.createRepo(site, defaultBranch: "main", token: "t")
        }
    }

    @Test func createRepoMapsTransportFailureToNetwork() async {
        let failing = HTTPArtifactsClient(transport: { _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: ArtifactsAPIError.network) {
            _ = try await failing.createRepo(site, defaultBranch: "main", token: "t")
        }
    }

    @Test("a git token is short-lived, for one repository, and comes back without its expiry")
    func createToken() async throws {
        let stub = ArtifactsAPIStub(status: 201, json: ArtifactsAPIStub.token)
        #expect(try await stub.client.createToken(for: site, scope: .write, token: "tok") == "art_v2_x_abc123")
        let request = try #require(stub.requests.first)
        #expect(request.url?.path == namespacePath + "/tokens")
        let sent = try body(request)
        #expect(sent["repo"] as? String == "my-site")
        #expect(sent["scope"] as? String == "write")
        #expect(sent["ttl"] as? Int == 900)
    }

    @Test func deleteRepo() async throws {
        let stub = ArtifactsAPIStub(status: 202, json: #"{"success":true,"errors":[],"result":{"id":"r1"}}"#)
        try await stub.client.deleteRepo(site, token: "tok")
        #expect(stub.requests.first?.httpMethod == "DELETE")
        #expect(stub.requests.first?.url?.path == namespacePath + "/repos/my-site")
    }

    @Test func probeAvailabilityTrueOnSuccessEnvelope() async {
        let stub = ArtifactsAPIStub(status: 200, json: #"{"success":true,"errors":[],"result":[{"namespace":"a"}]}"#)
        #expect(await stub.client.probeAvailability(accountID: ArtifactsAPIStub.account, token: "tok"))
        #expect(stub.requests.first?.url?.path == "/client/v4/accounts/\(ArtifactsAPIStub.account)/artifacts/namespaces")
    }

    @Test("only a success reply counts as available", arguments: [403, 404, 500])
    func probeAvailabilityFalse(status: Int) async {
        #expect(await ArtifactsAPIStub(status: status, json: "{}").client.probeAvailability(accountID: "a", token: "t") == false)
    }

    @Test func probeAvailabilityFalseOnTransportFailure() async {
        let failing = HTTPArtifactsClient(transport: { _ in throw URLError(.timedOut) })
        #expect(await failing.probeAvailability(accountID: "a", token: "t") == false)
    }
}

@Suite struct ArtifactsGitAccessTests {
    private let site = ArtifactsRemote(accountID: ArtifactsAPIStub.account, repo: "my-site")!

    private func access(_ stub: ArtifactsAPIStub, token: String? = "cf") -> ArtifactsGitAccess {
        ArtifactsGitAccess(client: stub.client, cloudflareToken: { token }, accountID: { _ in ArtifactsAPIStub.account })
    }

    @Test("signed out reads as unavailable and asks Cloudflare nothing")
    func signedOut() async {
        let stub = ArtifactsAPIStub(status: 200, json: #"{"success":true,"errors":[],"result":[]}"#)
        #expect(await access(stub, token: nil).isAvailable() == false)
        #expect(stub.requests.isEmpty)
        #expect(await access(stub).isAvailable())
    }

    @Test("a sign-in without the Artifacts permission reads as unavailable")
    func noPermission() async {
        #expect(await access(ArtifactsAPIStub(status: 403, json: "{}")).isAvailable() == false)
    }

    @Test("the status says whether a new sign-in would help", arguments: [
        (200, ArtifactsGitAccess.Status.available), (401, .notAllowed), (403, .notAllowed),
    ])
    func status(code: Int, expected: ArtifactsGitAccess.Status) async {
        let stub = ArtifactsAPIStub(status: code, json: #"{"success":true,"errors":[],"result":[]}"#)
        #expect(await access(stub).status() == expected)
        #expect(await access(stub, token: nil).status() == .signedOut)
    }

    @Test("an outage is not a sign-in problem")
    func outage() async {
        let down = await access(ArtifactsAPIStub(status: 503, json: "{}")).status()
        guard case .unreachable = down else { Issue.record("got \(down)"); return }
        let refused = ArtifactsGitAccess(
            client: HTTPArtifactsClient(transport: { _ in throw URLError(.notConnectedToInternet) }),
            cloudflareToken: { "cf" }, accountID: { _ in throw CloudflareError.unauthorized })
        #expect(await refused.status() == .notAllowed)
        let offline = ArtifactsGitAccess(
            client: HTTPArtifactsClient(transport: { _ in throw URLError(.notConnectedToInternet) }),
            cloudflareToken: { "cf" }, accountID: { _ in throw URLError(.notConnectedToInternet) })
        guard case .unreachable = await offline.status() else { Issue.record("expected unreachable"); return }
    }

    @Test("a secret belongs to the remote it was made for")
    func secret() async {
        let secret = await access(ArtifactsAPIStub(status: 201, json: ArtifactsAPIStub.token)).secret(for: site, scope: .read)
        #expect(secret == ArtifactsGitSecret(remote: site, result: .success("art_v2_x_abc123")))
    }

    /// Settings can only sign out of Cloudflare; the sign-in itself is at Publish Site.
    @Test("a missing or refused sign-in points to Publish Site, and never mentions GitHub")
    func refusedSecret() async throws {
        let refused = await access(ArtifactsAPIStub(status: 403, json: "{}")).secret(for: site, scope: .write)
        let signedOut = await access(ArtifactsAPIStub(status: 201, json: ArtifactsAPIStub.token), token: nil).secret(for: site, scope: .write)
        for (secret, needsSignOut) in [(refused, true), (signedOut, false)] {
            guard case .failure(let failure) = secret.result else { Issue.record("expected a failure"); continue }
            #expect(failure.text.contains("at the next Publish Site"))
            #expect(failure.text.contains("sign out of Cloudflare in Settings") == needsSignOut)
            #expect(!failure.text.contains("GitHub"))
        }
    }
}

@Suite struct ArtifactsRemoteTests {
    private let account = ArtifactsAPIStub.account

    @Test func roundTrips() throws {
        let raw = "https://\(account).artifacts.cloudflare.net/git/anglesite/my-site.git"
        let remote = try #require(ArtifactsRemote(remoteURL: raw + "\n"))
        #expect(remote == ArtifactsRemote(accountID: account, namespace: "anglesite", repo: "my-site"))
        #expect(remote.remoteURL == raw)
    }

    @Test("only the exact Artifacts shape parses, because a Cloudflare password follows it", arguments: [
        "http://ACCOUNT.artifacts.cloudflare.net/git/anglesite/s.git",
        "https://ACCOUNT.artifacts.cloudflare.net:8443/git/anglesite/s.git",
        "https://ACCOUNT.artifacts.cloudflare.net.example.com/git/anglesite/s.git",
        "https://x.ACCOUNT.artifacts.cloudflare.net/git/anglesite/s.git",
        "https://artifacts.cloudflare.net/git/anglesite/s.git",
        "https://acct.artifacts.cloudflare.net/git/anglesite/s.git",
        "https://ACCOUNT.artifacts.cloudflare.net/anglesite/s.git",
        "https://ACCOUNT.artifacts.cloudflare.net/git/anglesite/more/s.git",
        "https://ACCOUNT.artifacts.cloudflare.net/git/../s.git",
        "https://ACCOUNT.artifacts.cloudflare.net/git/anglesite/%2e%2e",
        "https://ACCOUNT.artifacts.cloudflare.net/git/anglesite/.git",
        "git@ACCOUNT.artifacts.cloudflare.net:git/anglesite/s.git",
        "https://github.com/git/anglesite/s.git",
    ])
    func refuses(raw: String) {
        let raw = raw.replacingOccurrences(of: "ACCOUNT", with: account)
        #expect(ArtifactsRemote(remoteURL: raw) == nil)
        #expect(RemoteRepo.parse(remoteURL: raw)?.host != .cloudflareArtifacts)
    }

    @Test func remoteRepoOpensTheAccountInTheDashboard() {
        let repo = RemoteRepo.parse(remoteURL: "https://\(account).artifacts.cloudflare.net/git/anglesite/my-site.git")
        #expect(repo == RemoteRepo(
            url: URL(string: "https://dash.cloudflare.com/\(account)")!, owner: account, name: "my-site", host: .cloudflareArtifacts))
    }
}
