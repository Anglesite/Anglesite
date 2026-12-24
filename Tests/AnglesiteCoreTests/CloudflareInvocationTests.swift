import Foundation
import Testing
@testable import AnglesiteCore
import AnglesiteTestSupport

@Suite("CloudflareInvocation")
struct CloudflareInvocationTests {
    @Test("a cf call sees only the token and the account")
    func guestEnvironment() {
        let env = CloudflareInvocation.guestEnvironment(
            from: ["CLOUDFLARE_API_TOKEN": "tok", "CLOUDFLARE_ACCOUNT_ID": "acct", "PATH": "/bin"])
        #expect(env == ["CLOUDFLARE_API_TOKEN": "tok", "CLOUDFLARE_ACCOUNT_ID": "acct"])
    }

    @Test("exec streams output to LogCenter and returns the result")
    func execStreamsAndReturns() async throws {
        let control = FakeLocalContainerControl(
            execResult: ContainerExecResult(exitCode: 0, stdout: "created\nid=abc123", stderr: ""),
            execStdoutLines: ["created", "id=abc123"])
        let logCenter = LogCenter()
        let result = try await CloudflareInvocation.exec(
            control: control, siteID: "site-1",
            argv: ["cf", "d1", "create", "--name", "x"],
            environment: ["CLOUDFLARE_API_TOKEN": "tok"],
            logCenter: logCenter, source: "worker-provision:site-1")
        #expect(result.exitCode == 0)
        #expect(result.stdout == "created\nid=abc123")
        let snapshot = await logCenter.snapshot()
        #expect(snapshot.filter { $0.source == "worker-provision:site-1" }.map(\.text) == ["created", "id=abc123"])
        let calls = await control.execCalls
        #expect(calls.count == 1)
        #expect(calls[0].argv == ["cf", "d1", "create", "--name", "x"])
    }

    @Test("exec drains buffered output before rethrowing on failure")
    func execDrainsBeforeRethrowing() async throws {
        let control = FakeLocalContainerControl(
            execStdoutLines: ["partial output"],
            execError: LocalContainerError.bootFailed("boom"))
        let logCenter = LogCenter()
        await #expect(throws: LocalContainerError.self) {
            _ = try await CloudflareInvocation.exec(
                control: control, siteID: "site-1", argv: ["cf", "deploy"],
                environment: [:], logCenter: logCenter, source: "deploy:site-1")
        }
        let snapshot = await logCenter.snapshot()
        #expect(snapshot.filter { $0.source == "deploy:site-1" }.map(\.text) == ["partial output"])
    }
}
