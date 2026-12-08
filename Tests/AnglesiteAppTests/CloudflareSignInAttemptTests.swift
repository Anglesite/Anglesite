import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// An OAuth client that answers only discovery, so `CloudflareOAuthSignIn.run()` reaches the
/// presenter under test without touching the network.
func discoveryOnlyOAuthClient() -> CloudflareOAuthClient {
    CloudflareOAuthClient(
        scope: "workers_scripts",
        discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
        transport: { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
            return (Data(json.utf8), response)
        })
}

/// #2308: the one Cloudflare sign-in attempt every flow uses — Publish Site, Buy a Domain and
/// New Site ▸ EmDash. `DeployModelTests` keeps its sign-in cases as end-to-end checks of the
/// Publish Site wiring; these pin the shared behavior once. `.timeLimit`: see #1349.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CloudflareSignInAttemptTests {
    private func attempt(
        logCenter: LogCenter = LogCenter(),
        timeout: Duration = .seconds(60),
        stallHintDelay: Duration = .seconds(60),
        present: @escaping CloudflareOAuthSignIn.Presenter
    ) -> CloudflareSignInAttempt {
        CloudflareSignInAttempt(
            oauthSignIn: CloudflareOAuthSignIn(client: discoveryOnlyOAuthClient(), present: present),
            logCenter: logCenter, timeout: timeout, stallHintDelay: stallHintDelay)
    }

    private nonisolated static func neverReportsBack(_ url: URL) async throws -> URL {
        try await Task.sleep(for: .seconds(60)) // sleep-is-subject: a session that never reports back
        throw CancellationError()
    }

    @Test func timeoutFailsWithTheAssociatedDomainsMessageAndLogsTheFlow() async {
        let logCenter = LogCenter()
        let signIn = attempt(logCenter: logCenter, timeout: .milliseconds(50), present: Self.neverReportsBack)

        guard case .failed(let message) = await signIn.run(context: "New Site") else {
            Issue.record("expected .failed"); return
        }
        #expect(message.contains("Associated Domains"))
        #expect(signIn.hint == nil)
        let lines = await logCenter.snapshot()
        #expect(lines.contains {
            $0.source == "cloudflare-oauth-sign-in" && $0.text.contains("New Site")
                && $0.text.contains("never reported back")
        })
    }

    @Test func stallHintAppearsWhilePendingAndClearsOnCancel() async {
        let logCenter = LogCenter()
        let signIn = attempt(logCenter: logCenter, stallHintDelay: .milliseconds(10), present: Self.neverReportsBack)

        let task = Task { await signIn.run(context: "Buy a Domain") }
        while signIn.hint == nil { await Task.yield() }
        #expect(signIn.hint?.contains("Cancel") == true)
        let lines = await logCenter.snapshot()
        #expect(lines.contains { $0.text.contains("Buy a Domain") && $0.text.contains("silent") })

        task.cancel()
        guard case .cancelled = await task.value else { Issue.record("expected .cancelled"); return }
        #expect(signIn.hint == nil)
    }

    @Test func sessionThatFailedToStartGetsItsOwnMessage() async {
        let signIn = attempt(present: { _ in throw CloudflareOAuthPresentationError.sessionFailedToStart })
        guard case .failed(let message) = await signIn.run(context: "New Site") else {
            Issue.record("expected .failed"); return
        }
        #expect(message.contains("Associated Domains entitlement"))
    }

    @Test func rejectedSessionGetsItsOwnMessage() async {
        let signIn = attempt(present: { _ in
            throw CloudflareOAuthPresentationError.sessionRejectedBeforePresenting(reason: "not associated with domain")
        })
        guard case .failed(let message) = await signIn.run(context: "New Site") else {
            Issue.record("expected .failed"); return
        }
        #expect(message.contains("wouldn't open the Cloudflare sign-in window"))
    }

    @Test func otherErrorsGetThePlainMessage() async {
        struct Boom: Error {}
        let logCenter = LogCenter()
        let signIn = attempt(logCenter: logCenter, present: { _ in throw Boom() })
        guard case .failed(let message) = await signIn.run(context: "New Site") else {
            Issue.record("expected .failed"); return
        }
        #expect(message == "Couldn't sign in to Cloudflare. Try again in a moment.")
        let lines = await logCenter.snapshot()
        #expect(lines.contains { $0.text.contains("New Site") && $0.text.contains("Boom") })
    }
}
