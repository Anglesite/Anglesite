import Foundation
import Testing
@testable import AnglesiteAppCore
import AnglesiteCore

/// The assistant's failure words (#2671): no technical text on the primary line, and the detail
/// kept for Show Details (#2292).
@Suite("Move from Mastodon failure copy")
struct MastodonMoveFailureTests {
    private static let raw = "HTTP 503: <html>nginx</html>"

    @Test("a server's own words stay behind Show Details", arguments: [
        MastodonMoveModel.Failure.accountNotFound("@amy@mastodon.example", detail: raw),
        .oldAccountUnreadable(detail: raw), .notSaved(detail: raw), .pictureUnavailable(detail: raw),
        .siteCannotAcceptFollows(detail: raw), .oldServerUnreachable(detail: raw), .followsStopped(detail: raw),
    ])
    func detailStaysHidden(_ failure: MastodonMoveModel.Failure) {
        let copy = MastodonMoveFailure.copy(
            for: failure, oldHandle: "@amy@mastodon.example", siteHandle: "@site.example@site.example")
        #expect(!copy.summary.contains("503"))
        #expect(copy.detail == Self.raw)
    }

    @Test("names the accounts, so the owner knows which one is meant")
    func namesAccounts() {
        func summary(_ failure: MastodonMoveModel.Failure) -> String {
            MastodonMoveFailure.copy(
                for: failure, oldHandle: "@amy@mastodon.example", siteHandle: "@site.example@site.example").summary
        }
        #expect(summary(.oldAccountNotListed).contains("@amy@mastodon.example"))
        #expect(summary(.handleNotFound).contains("@site.example@site.example"))
        #expect(summary(.wrongAccount(signedInAs: "@bo@mastodon.example")).contains("@bo@mastodon.example"))
        #expect(summary(.signInNotOffered(server: "mastodon.example")).contains("mastodon.example"))
    }

    @Test("a publish that waits for an answer sends the owner to Publish Site")
    func publishOutcomes() {
        #expect(MastodonMoveFailure.outcome(of: .succeeded(url: URL(string: "https://site.example")!, duration: 1))
            == .published)
        for result in [DeployCommand.Result.blocked(failures: [], warnings: []), .workerNameConflict(name: "x"), nil] {
            guard case .failed(let summary, nil) = MastodonMoveFailure.outcome(of: result) else {
                Issue.record("expected a failure for \(String(describing: result))")
                continue
            }
            #expect(summary.contains("Publish Site"))
        }
        guard case .failed(let summary, let detail) = MastodonMoveFailure.outcome(
            of: .failed(reason: "cf deploy exited with code 1", exitCode: 1))
        else {
            Issue.record("expected a failure")
            return
        }
        #expect(!summary.contains("code 1"))
        #expect(detail?.contains("1") == true)
    }
}
