import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteAppCore

@Suite("Cloudflare copy failures (#1266)")
struct CloudflareCopyFailureTests {
    private static let allKinds: [RepoPublishFailureKind] = [
        .secretFiles, .emptySite, .noIdentity, .historyFailed, .safetyCheckUnavailable, .siteNotRunning, .noToken,
        .tokenRejected, .mayHaveCreated, .nameTaken, .hostRefused, .createdNotPushed, .notSent, .other,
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
        #expect(summary.contains("Publish to GitHub"))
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

    /// Counts the checks, and answers yes from the second one on.
    private actor LateSignIn {
        private(set) var checks = 0
        func check() -> Bool { checks += 1; return checks > 1 }
    }

    private func model(cloudflareIsAvailable: @escaping @Sendable () async -> Bool = { true }) -> PublishModel {
        func signedOut(_ host: RepoHost) -> RepoBootstrap {
            RepoBootstrap(provider: SignedOutProvider(), host: host, run: { _, _, _ in throw URLError(.cancelled) })
        }
        return PublishModel(
            bootstrap: signedOut(.github), cloudflareBootstrap: signedOut(.cloudflareArtifacts),
            cloudflareIsAvailable: cloudflareIsAvailable, gitHubApp: nil, refreshSignIn: {})
    }

    private var source: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    @Test("GitHub is the default, and Cloudflare is offered only when the sign-in can use it")
    func offer() async {
        let unavailable = model(cloudflareIsAvailable: { false })
        await unavailable.refreshCloudflareOffer()
        #expect(!unavailable.offersCloudflare)

        let available = model()
        #expect(!available.offersCloudflare)
        await available.refreshCloudflareOffer()
        #expect(available.offersCloudflare)
        #expect(available.destination == .github)
        available.publish(siteID: "s", source: source, repoName: "s")
        await available.awaitCompletion()
        #expect(available.tokenPromptPresented)
    }

    @Test("a sign-in made after the window opened brings the offer, and then nothing more is asked")
    func offerAfterLaterSignIn() async {
        let signIn = LateSignIn()
        let publish = model(cloudflareIsAvailable: { await signIn.check() })
        await publish.refreshCloudflareOffer()
        #expect(!publish.offersCloudflare)
        await publish.refreshCloudflareOfferIfMissing()
        #expect(publish.offersCloudflare)
        await publish.refreshCloudflareOfferIfMissing()
        #expect(await signIn.checks == 2)
    }

    @Test("a refused Cloudflare sign-in never opens the GitHub sign-in, and keeps the offer for another try")
    func cloudflareNeedsAuth() async {
        let publish = model()
        await publish.refreshCloudflareOffer()
        publish.publish(siteID: "s", source: source, repoName: "s", to: .cloudflareArtifacts)
        await publish.awaitCompletion()
        #expect(publish.destination == .cloudflareArtifacts)
        #expect(!publish.tokenPromptPresented)
        #expect(!publish.signInPresented)
        #expect(publish.sheetPresented)
        #expect(publish.offersCloudflare)
        guard case .failed(let failure) = publish.phase else { Issue.record("got \(publish.phase)"); return }
        #expect(failure.summary.hasPrefix("Your Cloudflare sign-in can't store this site."))
    }
}
