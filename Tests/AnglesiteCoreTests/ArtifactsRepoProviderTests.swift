#if canImport(Darwin)
import AnglesiteTestSupport
import Foundation
import SwiftGit2
import Testing
@testable import AnglesiteCore

/// `ArtifactsRepoProvider` (#1266) against a scripted Cloudflare API and a real local bare repo that
/// stands in for the Artifacts remote, like `HTTPRepoProviderTests`.
///
/// .serialized: libgit2 isn't safe for uncoordinated concurrent use (see `InProcessGitTests`).
@Suite("ArtifactsRepoProvider", .serialized) struct ArtifactsRepoProviderTests {
    private static let account = "a512f9f4b2868e12e6ad44a191fd5b96"
    private enum FixtureError: Error { case gitFailed }

    /// Every request the provider made, as `METHOD last/path/part`.
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    @discardableResult
    private func git(_ arguments: [String], in dir: URL) async throws -> String {
        let result = try await ProcessSupervisor.shared.run(
            source: "test", executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: ["git"] + arguments,
            currentDirectoryURL: dir)
        guard result.exitCode == 0 else { throw FixtureError.gitFailed }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeRepo(branch: String = "main") async throws -> URL {
        let dir = try makeTempDir(prefix: "artifacts-provider-work")
        try await git(["init", "-b", branch], in: dir)
        try await git(["config", "user.name", "Test"], in: dir)
        try await git(["config", "user.email", "test@example.com"], in: dir)
        try "hello".write(to: dir.appendingPathComponent("hello.txt"), atomically: true, encoding: .utf8)
        try await git(["add", "-A"], in: dir)
        try await git(["commit", "-m", "first"], in: dir)
        return dir
    }

    private func makeBareRemote() async throws -> URL {
        let dir = try makeTempDir(prefix: "artifacts-provider-origin")
        try await git(["init", "--bare"], in: dir)
        return dir
    }

    /// `taken` repository names answer 409; every other create, token and delete works unless
    /// `deleteStatus` says otherwise.
    private func provider(
        pushingTo remote: String, requests: Requests = Requests(), taken: Set<String> = [], token: String? = "cf",
        createStatus: Int = 201, deleteStatus: Int = 202
    ) -> ArtifactsRepoProvider {
        let client = HTTPArtifactsClient(transport: { request in
            let path = request.url!.path
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            requests.append("\(request.httpMethod!) \(path.components(separatedBy: "/anglesite/").last!)")
            func reply(_ status: Int, _ json: String) -> (Data, HTTPURLResponse) {
                (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            if request.httpMethod == "DELETE" { return reply(deleteStatus, #"{"success":true,"errors":[],"result":{"id":"r"}}"#) }
            if path.hasSuffix("/tokens") {
                return reply(201, #"{"success":true,"errors":[],"result":{"id":"t","plaintext":"secret?expires=1"}}"#)
            }
            let name = body?["name"] as? String ?? ""
            if taken.contains(name) { return reply(409, "{}") }
            return reply(createStatus, #"{"success":true,"errors":[],"result":{"remote":"https://\#(Self.account).artifacts.cloudflare.net/git/anglesite/\#(name).git"}}"#)
        })
        return ArtifactsRepoProvider(
            access: ArtifactsGitAccess(client: client, cloudflareToken: { token }, accountID: { _ in Self.account }),
            remoteURL: { _ in remote })
    }

    @Test("creates the repository, wires origin, and pushes the current branch")
    func createAndPush() async throws {
        let source = try await makeRepo(branch: "draft")
        let remote = try await makeBareRemote()
        let requests = Requests()
        let created = try await provider(pushingTo: remote.absoluteString, requests: requests)
            .createAndPush(name: "site", isPrivate: true, source: source)
        #expect(created.host == .cloudflareArtifacts)
        #expect(created.owner == Self.account)
        #expect(created.name == "site")
        #expect(try await git(["rev-parse", "draft"], in: remote) == git(["rev-parse", "HEAD"], in: source))
        #expect(try await git(["remote", "get-url", "origin"], in: source) == remote.absoluteString)
        #expect(requests.all == ["POST repos", "POST tokens"])
    }

    @Test("a taken name gets the next free number instead of a question")
    func takenName() async throws {
        let source = try await makeRepo()
        let remote = try await makeBareRemote()
        let created = try await provider(pushingTo: remote.absoluteString, taken: ["site", "site-2"])
            .createAndPush(name: "site", isPrivate: true, source: source)
        #expect(created.name == "site-3")
    }

    @Test("a site that can't be sent leaves no repository and no origin behind")
    func failedPushIsUndone() async throws {
        let source = try await makeRepo()
        let requests = Requests()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString)").absoluteString
        let error = await #expect(throws: RepoBootstrapError.self) {
            _ = try await provider(pushingTo: missing, requests: requests).createAndPush(name: "site", isPrivate: true, source: source)
        }
        #expect(error?.kind == .notSent)
        #expect(requests.all == ["POST repos", "POST tokens", "DELETE repos/site"])
        #expect(try await git(["remote"], in: source).isEmpty)
    }

    @Test("when the empty repository can't be deleted, the failure says it is still there")
    func failedUndo() async throws {
        let source = try await makeRepo()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString)").absoluteString
        let error = await #expect(throws: RepoBootstrapError.self) {
            _ = try await provider(pushingTo: missing, deleteStatus: 500).createAndPush(name: "site", isPrivate: true, source: source)
        }
        #expect(error?.kind == .createdNotPushed)
        // Without this, the site would read as already published.
        #expect(try await git(["remote"], in: source).isEmpty)
    }

    @Test("an origin that is already there is kept, and the new repository is deleted")
    func existingOriginIsKept() async throws {
        let source = try await makeRepo()
        try await git(["remote", "add", "origin", "https://example.com/mine.git"], in: source)
        let requests = Requests()
        let error = await #expect(throws: RepoBootstrapError.self) {
            _ = try await provider(pushingTo: "file:///unused", requests: requests).createAndPush(name: "site", isPrivate: true, source: source)
        }
        #expect(error?.kind == .notSent)
        #expect(requests.all == ["POST repos", "DELETE repos/site"])
        #expect(try await git(["remote", "get-url", "origin"], in: source) == "https://example.com/mine.git")
    }

    @Test("nothing is created when the site has no history or the owner isn't signed in")
    func checksBeforeCreating() async throws {
        let requests = Requests()
        let plain = try makeTempDir(prefix: "artifacts-provider-plain")
        var error = await #expect(throws: RepoBootstrapError.self) {
            _ = try await provider(pushingTo: "file:///unused", requests: requests).createAndPush(name: "site", isPrivate: true, source: plain)
        }
        #expect(error?.kind == .historyFailed)
        let source = try await makeRepo()
        error = await #expect(throws: RepoBootstrapError.self) {
            _ = try await provider(pushingTo: "file:///unused", requests: requests, token: nil)
                .createAndPush(name: "site", isPrivate: true, source: source)
        }
        #expect(error?.kind == .noToken)
        #expect(requests.all.isEmpty)
    }

    @Test("Cloudflare's refusals keep their kind", arguments: [
        (403, RepoPublishFailureKind.tokenRejected), (404, .hostRefused), (503, .mayHaveCreated),
    ])
    func refusals(status: Int, kind: RepoPublishFailureKind) async throws {
        let source = try await makeRepo()
        let error = await #expect(throws: RepoBootstrapError.self) {
            _ = try await provider(pushingTo: "file:///unused", createStatus: status).createAndPush(name: "site", isPrivate: true, source: source)
        }
        #expect(error?.kind == kind)
    }

    @Test("the snapshot publish undoes a repository it couldn't fill, and says so when it can't", arguments: [
        (202, RepoPublishFailureKind.notSent), (500, .createdNotPushed),
    ])
    func snapshotFailureIsUndone(deleteStatus: Int, kind: RepoPublishFailureKind) async throws {
        let source = try await makeRepo()
        let remote = try await makeBareRemote()
        let requests = Requests()
        let bootstrap = RepoBootstrap(
            provider: SignedIn(provider(pushingTo: remote.absoluteString, requests: requests, deleteStatus: deleteStatus)), host: .cloudflareArtifacts,
            run: { _, _, _ in .init(stdout: "", stderr: "", exitCode: 1) },
            gate: .passing,
            snapshots: .init(
                detect: { _, _, _ in false }, prepare: { _, _, _ in .ready },
                push: { _, _, _, _ in .failed(reason: "too big") }, currentBranch: { _ in "draft" }))
        var events: [RepoBootstrap.Event] = []
        for await event in bootstrap.publish(siteID: "s", source: source, repoName: "Site", isPrivate: true, snapshot: true) { events.append(event) }
        guard case .failed(let reason, let got)? = events.last else { Issue.record("got \(String(describing: events.last))"); return }
        #expect(got == kind)
        #expect(reason.contains("too big"))
        #expect(!reason.contains("Back Up"))
        #expect(requests.all.last == "DELETE repos/site")
        #expect(await bootstrap.remote(of: source) == nil)
    }

    /// `provider(…)` answers the availability probe like a create, so skip it here.
    private struct SignedIn: RepoProvider {
        let base: ArtifactsRepoProvider
        init(_ base: ArtifactsRepoProvider) { self.base = base }
        func isAuthenticated() async -> Bool { true }
        func createAndPush(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
            try await base.createAndPush(name: name, isPrivate: isPrivate, source: source)
        }
        func create(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
            try await base.create(name: name, isPrivate: isPrivate, source: source)
        }
        func undoCreate(_ created: RemoteRepo, source: URL) async -> Bool { await base.undoCreate(created, source: source) }
    }

    @Test("the GitHub token never goes to a Cloudflare remote, and a Cloudflare password goes only to its own")
    func credentialsFollowTheHost() throws {
        let site = try #require(ArtifactsRemote(accountID: Self.account, repo: "site"))
        let other = try #require(ArtifactsRemote(accountID: Self.account, repo: "other"))
        let secret = ArtifactsGitSecret(remote: site, result: .success("cf-secret"))
        func password(_ url: String, _ artifacts: ArtifactsGitSecret?) -> String? {
            guard case .success(.plaintext(_, let password)) = InProcessGit.credentials(
                forRemoteURL: url, tokenProvider: { "gh-token" }, artifacts: artifacts) else { return nil }
            return password
        }
        #expect(password(site.remoteURL, secret) == "cf-secret")
        #expect(password(site.remoteURL, nil) == nil)
        #expect(password(other.remoteURL, secret) == nil)
        #expect(password("https://github.com/acme/site.git", secret) == "gh-token")
        #expect(password("https://github.com/acme/artifacts.cloudflare.net.git", secret) == "gh-token")
        // On Cloudflare's host but not a shape Anglesite made: neither token may go there.
        let host = "\(Self.account).artifacts.cloudflare.net"
        for url in [
            "http://\(host)/git/anglesite/site.git", "https://\(host):8443/git/anglesite/site.git",
            "https://\(host)/git/anglesite/more/site.git", "https://\(host.uppercased())./git/anglesite/site.git",
            "https://x.\(host)/git/anglesite/site.git", "https://artifacts.cloudflare.net/git/anglesite/site.git",
            "https://\(host)/git/anglesite/my site.git",
        ] {
            #expect(password(url, secret) == nil, "\(url)")
            #expect(password(url, nil) == nil, "\(url)")
        }
    }
}
#endif
