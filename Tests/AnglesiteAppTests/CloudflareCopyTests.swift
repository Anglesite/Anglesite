import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteAppCore

@Suite("Cloudflare copy failures (#1266)")
struct CloudflareCopyFailureTests {
    private static let allKinds: [RepoPublishFailureKind] = [
        .secretFiles, .emptySite, .noIdentity, .historyFailed, .safetyCheckUnavailable, .siteNotRunning, .noToken,
        .tokenRejected, .mayHaveCreated, .nameTaken, .hostRefused, .createdNotPushed, .notSent, .hasOtherOrigin, .other,
    ]

    @Test("the summary never quotes the reason, and never says the site went to GitHub", arguments: allKinds)
    func reasonOnlyInDetail(kind: RepoPublishFailureKind) {
        let failure = CloudflareCopyFailure.failure(reason: "libgit2: 0xdead", kind: kind)
        #expect(failure.detail == "libgit2: 0xdead")
        #expect(!failure.summary.contains("0xdead"))
        #expect(!failure.summary.contains("sent to GitHub"))
    }

    @Test("a site that couldn't be sent hears about the free account's room and the way out", arguments: [
        RepoPublishFailureKind.notSent, .createdNotPushed,
    ])
    func room(kind: RepoPublishFailureKind) {
        let summary = CloudflareCopyFailure.failure(reason: "x", kind: kind).summary
        #expect(summary.contains("32 MB for each site and 100 MB in total"))
        #expect(summary.contains("GitHub, under Other Options"))
    }

    @Test("GitHub is offered only when it could take the same site")
    func gitHubCouldHelp() {
        #expect(CloudflareCopyFailure.gitHubCouldHelp(.notSent))
        #expect(CloudflareCopyFailure.gitHubCouldHelp(.noToken))
        for kind in [RepoPublishFailureKind.secretFiles, .emptySite, .noIdentity, .historyFailed, .siteNotRunning, .hasOtherOrigin] {
            #expect(!CloudflareCopyFailure.gitHubCouldHelp(kind))
        }
    }

    @Test("only a removed copy is called gone")
    func leftBehind() {
        #expect(CloudflareCopyFailure.failure(reason: "x", kind: .notSent).summary.contains("nothing was left on Cloudflare"))
        #expect(CloudflareCopyFailure.failure(reason: "x", kind: .createdNotPushed).summary.contains("may still be there"))
    }
}

@MainActor
@Suite("Publish destination (#1266)")
struct PublishDestinationTests {
    private struct SignedOutProvider: RepoProvider {
        func isAuthenticated() async -> Bool { false }
        func createAndPush(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo { throw RepoBootstrapError(reason: "unused") }
        func create(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo { throw RepoBootstrapError(reason: "unused") }
    }

    /// Signs in as often as asked, and answers what the test says Cloudflare would.
    @MainActor private final class Cloudflare {
        var signIns = 0
        var outcome: CloudflareStandaloneSignIn.Outcome = .signedIn
    }

    private struct RefusingVerifier: GitHubTokenVerifying {
        func verify(token: String) async -> Result<GitHubAccount, GitHubTokenVerifyError> { .failure(.invalidToken) }
    }

    private func model(status: ArtifactsGitAccess.Status = .signedOut, _ cloudflare: Cloudflare? = nil) -> PublishModel {
        let cloudflare = cloudflare ?? Cloudflare()
        func signedOut(_ host: RepoHost) -> RepoBootstrap {
            RepoBootstrap(provider: SignedOutProvider(), host: host, run: { _, _, _ in throw URLError(.cancelled) })
        }
        return PublishModel(
            bootstrap: signedOut(.github), cloudflareBootstrap: signedOut(.cloudflareArtifacts),
            cloudflareStatus: { status },
            cloudflareSignIn: { cloudflare.signIns += 1; return cloudflare.outcome },
            verifier: RefusingVerifier(), gitHubApp: nil, refreshSignIn: {})
    }

    private var source: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    private func keepCopy(_ publish: PublishModel, on host: RepoHost = .cloudflareArtifacts) async {
        publish.publish(siteID: "s", source: source, repoName: "s", to: host)
        await publish.awaitCompletion()
    }

    @Test("no sign-in, or one from before the app asked for Artifacts, opens the Cloudflare sheet", arguments: [
        ArtifactsGitAccess.Status.signedOut, .notAllowed,
    ])
    func asksForCloudflare(status: ArtifactsGitAccess.Status) async {
        let publish = model(status: status)
        await keepCopy(publish)
        #expect(publish.cloudflareSignInPresented)
        #expect(!publish.cloudflareSignInReason.isEmpty)
        #expect(!publish.sheetPresented)
        #expect(!publish.tokenPromptPresented)
        #expect(!publish.signInPresented)
    }

    @Test("after a sign-in that changes nothing, the owner gets an answer, not the same sheet again")
    func signInOnce() async throws {
        let cloudflare = Cloudflare()
        let publish = model(status: .notAllowed, cloudflare)
        await keepCopy(publish)
        publish.beginCloudflareSignIn()
        await publish.cloudflareSignInTask?.value
        await publish.awaitCompletion()
        #expect(cloudflare.signIns == 1)
        #expect(!publish.cloudflareSignInPresented)
        #expect(publish.sheetPresented)
        guard case .failed(let failure) = publish.phase else { Issue.record("got \(publish.phase)"); return }
        #expect(failure.summary.hasPrefix("Your Cloudflare sign-in can't store this site."))
        #expect(publish.offersGitHubInstead)
    }

    @Test("a sign-in that fails keeps the sheet and says why; Cancel drops the parked copy")
    func signInFailsThenCancel() async {
        let cloudflare = Cloudflare()
        cloudflare.outcome = .failed(message: "no", detail: nil)
        let publish = model(status: .signedOut, cloudflare)
        await keepCopy(publish)
        publish.beginCloudflareSignIn()
        await publish.cloudflareSignInTask?.value
        #expect(publish.cloudflareSignInPresented)
        #expect(publish.cloudflareVerification == .failed(message: "no", detail: nil))
        publish.cancelCloudflareSignIn()
        #expect(!publish.cloudflareSignInPresented)
        publish.beginCloudflareSignIn()
        #expect(publish.cloudflareSignInTask == nil)
    }

    @Test("an outage says so instead of asking for a sign-in that can't help")
    func outage() async {
        let publish = model(status: .unreachable("offline"))
        await keepCopy(publish)
        #expect(!publish.cloudflareSignInPresented)
        guard case .failed(let failure) = publish.phase else { Issue.record("got \(publish.phase)"); return }
        #expect(failure.detail == "offline")
        #expect(publish.offersGitHubInstead)
    }

    @Test("Use GitHub Instead goes to GitHub, and the closing Cloudflare sheet doesn't drop it")
    func gitHubInstead() async {
        let publish = model(status: .signedOut)
        await keepCopy(publish)
        publish.useGitHubInstead()
        await publish.awaitCompletion()
        publish.cloudflareSignInSheetClosed()
        #expect(publish.destination == .github)
        #expect(!publish.cloudflareSignInPresented)
        #expect(publish.tokenPromptPresented)
        await publish.verifyAndSaveToken("token")
        // Still parked: a dropped publish would say that nothing is waiting.
        #expect(publish.tokenVerification != .failed(message: "No publish is waiting — close this and click Publish again."))
    }

    @Test("an owner who chose GitHub never sees the Cloudflare sheet")
    func gitHubByChoice() async {
        let publish = model()
        await keepCopy(publish, on: .github)
        #expect(publish.tokenPromptPresented)
        #expect(!publish.cloudflareSignInPresented)
        #expect(!publish.offersGitHubInstead)
    }
}
