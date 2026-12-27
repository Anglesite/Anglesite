import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// #2310: the GitHub sign-in sheet's model, and `PublishModel` handing a parked publish to it.
@MainActor
@Suite struct GitHubSignInModelTests {
    /// Answers each request path from its own queue; an empty queue is "offline".
    final class FakeGitHub: @unchecked Sendable {
        private let lock = NSLock()
        private var queues: [String: [String]] = [:]

        func enqueue(_ path: String, _ body: String) {
            lock.withLock { queues[path, default: []].append(body) }
        }

        var transport: GitHubAPITokenVerifier.Transport {
            { [self] request in
                let path = request.url?.path ?? ""
                let body: String? = lock.withLock {
                    guard var queue = queues[path], !queue.isEmpty else { return nil }
                    let first = queue.removeFirst()
                    queues[path] = queue
                    return first
                }
                guard let body else { throw URLError(.notConnectedToInternet) }
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    struct StubVerifier: GitHubTokenVerifying {
        func verify(token: String) async -> Result<GitHubAccount, GitHubTokenVerifyError> {
            .success(GitHubAccount(login: "octo", name: nil, avatarURL: nil))
        }
    }

    static let registration = GitHubAppRegistration(clientID: "Iv23client", slug: "anglesite")
    static let codeBody = #"{"device_code":"dev-123","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
    static let tokenBody = #"{"access_token":"ghu_new","token_type":"bearer","scope":""}"#
    static let installedBody = #"{"total_count":1,"installations":[{"account":{"login":"octo"},"repository_selection":"all"}]}"#
    static let notInstalledBody = #"{"total_count":0,"installations":[]}"#

    final class Recorder {
        var copied: [String] = []
        var opened: [URL] = []
    }

    static func makeModel(
        _ github: FakeGitHub, store: InMemorySecretStore, recorder: Recorder,
        sleep: GitHubDeviceFlowClient.Sleep? = nil
    ) -> GitHubSignInModel {
        let client = GitHubDeviceFlowClient(transport: github.transport, sleep: sleep ?? { _ in })
        return GitHubSignInModel(
            registration: registration,
            signIn: GitHubDeviceSignIn(registration: registration, client: client, verifier: StubVerifier()),
            store: store,
            copyToClipboard: { recorder.copied.append($0) },
            openURL: { recorder.opened.append($0) },
            logCenter: LogCenter())
    }

    /// True while a background run is still talking to GitHub.
    static func isWorking(_ state: GitHubSignInModel.State) -> Bool {
        switch state {
        case .requestingCode, .waitingForApproval, .checkingAccess: return true
        case .idle, .needsInstall, .connected, .failed: return false
        }
    }

    /// Yields until `model` leaves the states `busy` matches (bounded, so a bug fails the test
    /// instead of hanging it).
    static func settle(
        _ model: GitHubSignInModel,
        while busy: @MainActor (GitHubSignInModel.State) -> Bool = GitHubSignInModelTests.isWorking
    ) async {
        for _ in 0..<1_000 where busy(model.state) { await Task.yield() }
    }

    @Test func signInCopiesTheCodeOpensGitHubAndConnects() async throws {
        let github = FakeGitHub()
        github.enqueue("/login/device/code", Self.codeBody)
        github.enqueue("/login/oauth/access_token", Self.tokenBody)
        github.enqueue("/user/installations", Self.installedBody)
        let store = InMemorySecretStore()
        let recorder = Recorder()
        let model = Self.makeModel(github, store: store, recorder: recorder)
        var connected: [String] = []
        model.onConnected = { connected.append($0.login) }

        model.start()
        await Self.settle(model)

        #expect(model.state == .connected(GitHubAccount(login: "octo", name: nil, avatarURL: nil)))
        #expect(connected == ["octo"])
        #expect(recorder.copied == ["WDJB-MJHT"])
        #expect(recorder.opened == [URL(string: "https://github.com/login/device")!])
        #expect(try store.readGitHubOAuthCredential()?.accessToken == "ghu_new")
    }

    @Test func missingInstallShowsTheInstallStepThenConnectsOnCheckAgain() async throws {
        let github = FakeGitHub()
        github.enqueue("/login/device/code", Self.codeBody)
        github.enqueue("/login/oauth/access_token", Self.tokenBody)
        github.enqueue("/user/installations", Self.notInstalledBody)
        github.enqueue("/user/installations", Self.installedBody)
        let recorder = Recorder()
        let model = Self.makeModel(github, store: InMemorySecretStore(), recorder: recorder)
        var connected = 0
        model.onConnected = { _ in connected += 1 }
        let octo = GitHubAccount(login: "octo", name: nil, avatarURL: nil)

        model.start()
        await Self.settle(model)
        #expect(model.state == .needsInstall(octo))
        #expect(connected == 0)

        model.openInstallPage()
        #expect(recorder.opened.last == URL(string: "https://github.com/apps/anglesite/installations/new")!)

        model.checkAccessAgain()
        await Self.settle(model)
        #expect(model.state == .connected(octo))
        #expect(connected == 1)
    }

    @Test func offlineSignInFailsWithAPlainMessage() async {
        let model = Self.makeModel(FakeGitHub(), store: InMemorySecretStore(), recorder: Recorder())
        model.start()
        await Self.settle(model)
        guard case .failed(let message, let detail) = model.state else {
            Issue.record("expected .failed, got \(model.state)")
            return
        }
        #expect(message == GitHubSignInModel.message(for: GitHubDeviceFlowError.network))
        // The error goes under Show Details, never into the sentence (#2292).
        #expect(detail?.isEmpty == false)
        #expect(!model.isBusy)
    }

    @Test func cancelWhileWaitingStoresNothingAndIgnoresTheLateRun() async throws {
        let github = FakeGitHub()
        github.enqueue("/login/device/code", Self.codeBody)
        github.enqueue("/login/oauth/access_token", Self.tokenBody)
        let store = InMemorySecretStore()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        // The first poll waits on `gate`, standing in for the owner still on GitHub's page.
        let model = Self.makeModel(github, store: store, recorder: Recorder(), sleep: { _ in
            for await _ in gate { break }
        })

        model.start()
        await Self.settle(model) { $0 == .requestingCode }
        guard case .waitingForApproval = model.state else {
            Issue.record("expected the code step, got \(model.state)"); return
        }
        model.cancel()
        open.yield()
        open.finish()
        for _ in 0..<100 { await Task.yield() }

        #expect(model.state == .idle)
        #expect(try store.readGitHubOAuthCredential() == nil)
    }

    // MARK: - PublishModel

    /// Never authenticated: every publish parks on `.needsAuth`.
    final class SignedOutProvider: RepoProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        var askedCount: Int { lock.withLock { asked } }
        func isAuthenticated() async -> Bool { lock.withLock { asked += 1 }; return false }
        func createAndPush(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
            throw RepoBootstrapError(reason: "not reached")
        }
        func create(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
            throw RepoBootstrapError(reason: "not reached")
        }
    }

    @Test func publishWithARegisteredAppShowsSignInAndRetriesAfterConnecting() async throws {
        let github = FakeGitHub()
        github.enqueue("/login/device/code", Self.codeBody)
        github.enqueue("/login/oauth/access_token", Self.tokenBody)
        github.enqueue("/user/installations", Self.installedBody)
        let signIn = Self.makeModel(github, store: InMemorySecretStore(), recorder: Recorder())
        let provider = SignedOutProvider()
        let bootstrap = RepoBootstrap(provider: provider, run: { _, _, _ in throw URLError(.cancelled) })
        var refreshes = 0
        let publish = PublishModel(
            bootstrap: bootstrap, gitHubApp: Self.registration, gitHubSignIn: signIn,
            refreshSignIn: { refreshes += 1 })
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        publish.publish(siteID: "site", source: source, repoName: "site", to: .github)
        await publish.awaitCompletion()
        #expect(publish.signInPresented)
        #expect(!publish.tokenPromptPresented)
        #expect(refreshes == 1)

        signIn.start()
        await Self.settle(signIn)
        await publish.awaitCompletion()

        // Connecting closed the sheet and re-ran the parked publish (which parks again here,
        // because the fake provider never authenticates).
        #expect(provider.askedCount == 2)
        #expect(refreshes == 2)
    }

    @Test func publishWithoutARegisteredAppKeepsThePastedTokenPrompt() async {
        let publish = PublishModel(
            bootstrap: RepoBootstrap(provider: SignedOutProvider(), run: { _, _, _ in throw URLError(.cancelled) }),
            gitHubApp: nil,
            refreshSignIn: {})
        publish.publish(siteID: "site", source: FileManager.default.temporaryDirectory, repoName: "site", to: .github)
        await publish.awaitCompletion()
        #expect(publish.tokenPromptPresented)
        #expect(!publish.signInPresented)
        #expect(publish.gitHubSignIn == nil)
    }
}
