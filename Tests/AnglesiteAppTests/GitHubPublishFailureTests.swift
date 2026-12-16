import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

@Suite("GitHub publish failure copy (#2292)")
struct GitHubPublishFailureTests {
    @Test("the summary never quotes the pipeline's reason; the reason is Show Details")
    func reasonOnlyInDetail() {
        let reason = "git add failed for src/pages/a.astro.\nerror: /Users/x/Site.anglesite/Source: permission denied"
        let failure = GitHubPublishFailure.failure(reason: reason, kind: .historyFailed)
        #expect(failure.summary == "Anglesite couldn't save your site's history before publishing. Nothing was sent to GitHub. Try again.")
        #expect(failure.detail == reason)
    }

    @Test("a created-but-not-pushed repository is not called 'nothing sent'")
    func createdNotPushed() {
        let failure = GitHubPublishFailure.failure(reason: "Created https://github.com/a/b, but the push failed: x", kind: .createdNotPushed)
        #expect(failure.summary.hasPrefix("Anglesite created the repository on GitHub"))
        #expect(!failure.summary.contains("Nothing was sent"))
    }

    @Test("a reply GitHub may have sent after creating the repository makes no 'nothing sent' promise")
    func mayHaveCreated() {
        let failure = GitHubPublishFailure.failure(reason: "GitHub returned an unexpected response.", kind: .mayHaveCreated)
        #expect(!failure.summary.contains("Nothing was sent"))
        #expect(failure.summary.contains("delete it, then try again"))
    }

    @Test("a closed site gets the one step that works: open it")
    func siteNotRunning() {
        let failure = GitHubPublishFailure.failure(reason: SourcePublishGate.siteNotRunningReason, kind: .siteNotRunning)
        #expect(failure.summary.hasSuffix("Open your site and wait for its preview to load, then try again."))
    }

    @Test("every kind that stops before GitHub says nothing was sent")
    func nothingSent() {
        let kinds: [RepoPublishFailureKind] = [
            .secretFiles, .emptySite, .noIdentity, .historyFailed, .safetyCheckUnavailable, .siteNotRunning,
            .noToken, .tokenRejected, .nameTaken, .githubRefused,
        ]
        for kind in kinds {
            let summary = GitHubPublishFailure.failure(reason: "r", kind: kind).summary
            #expect(summary.contains("Nothing was sent to GitHub."), "\(kind)")
            #expect(!summary.contains("git "), "\(kind)")
        }
    }
}
