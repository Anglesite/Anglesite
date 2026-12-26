import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

/// Live round-trip against a real `mcp-proxy`-wrapped `safaridriver --mcp` session, mirroring the
/// curl transcripts in docs/superpowers/specs/2026-09-04-safari-mcp-transport-spike.md. Opt-in
/// only (`ANGLESITE_SAFARI_MCP_E2E=1`): requires Safari Technology Preview's remote-automation
/// toggle already granted, `safaridriver` on PATH, and network access for `npx` to fetch
/// `mcp-proxy` — none of which hold in CI or most sandboxes. Skips cleanly otherwise.
@Suite(.serialized)
struct SafariMCPBridgeE2ETests {
    @Test(
        "initialize -> tools/list round-trips against a live bridge",
        .enabled(
            if: SafariMCPBridgeE2EPrerequisites.met,
            "requires ANGLESITE_SAFARI_MCP_E2E=1, safaridriver on PATH, and network access for npx to fetch mcp-proxy"
        )
    )
    func liveRoundTrip() async throws {
        let port = try E2EServer.freePort()
        let supervisor = ProcessSupervisor()
        let logCenter = LogCenter()
        let handle = try await supervisor.launch(
            source: "safari-mcp-e2e",
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["npx", "-y", "mcp-proxy", "--port", String(port), "--host", "127.0.0.1", "--", "safaridriver", "--mcp"],
            environment: [:],
            currentDirectoryURL: nil,
            restartPolicy: .never,
            attachStdin: false,
            onRespawn: nil,
            logCenter: logCenter
        )
        defer { Task { await supervisor.terminate(handle, timeout: 2) } }

        let endpoint = URL(string: "http://127.0.0.1:\(port)/mcp")!
        let connectedInfo = LockedValue<SafariMCPBridgeClient.ServerInfo?>(nil)
        let client = LockedValue<SafariMCPBridgeClient?>(nil)

        // mcp-proxy fetched fresh via `npx -y` can take a while to install on first run, so the
        // budget here is generous like the sibling plugin e2e test's own 60s readyBudget.
        let readyBudget: TimeInterval = 60
        try await E2EServer.awaitReady(handle: handle, supervisor: supervisor, logCenter: logCenter, timeout: readyBudget) {
            let deadline = Date().addingTimeInterval(readyBudget - 5)
            while true {
                let c = SafariMCPBridgeClient(endpoint: endpoint)
                do {
                    connectedInfo.value = try await c.connect(timeout: 2)
                    client.value = c
                    return
                } catch {
                    await c.close()
                    guard Date() < deadline else { throw error }
                    try await Task.sleep(nanoseconds: 500_000_000)  // sleep-is-subject: real E2E/subprocess retry backoff
                }
            }
        }
        defer { Task { await client.value?.close() } }

        let info = try #require(connectedInfo.value)
        #expect(info.name.lowercased().contains("safari"))
        let tools = try await #require(client.value).listTools()
        #expect(!tools.isEmpty)
    }

    @Test(
        "SafariVerificationPass.run drives a full pass against a live bridge",
        .enabled(
            if: SafariMCPBridgeE2EPrerequisites.met,
            "requires ANGLESITE_SAFARI_MCP_E2E=1, safaridriver on PATH, and network access for npx to fetch mcp-proxy"
        )
    )
    func liveVerificationPass() async throws {
        let port = try E2EServer.freePort()
        let supervisor = ProcessSupervisor()
        let logCenter = LogCenter()
        let handle = try await supervisor.launch(
            source: "safari-mcp-e2e",
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["npx", "-y", "mcp-proxy", "--port", String(port), "--host", "127.0.0.1", "--", "safaridriver", "--mcp"],
            environment: [:],
            currentDirectoryURL: nil,
            restartPolicy: .never,
            attachStdin: false,
            onRespawn: nil,
            logCenter: logCenter
        )
        defer { Task { await supervisor.terminate(handle, timeout: 2) } }

        let readyBudget: TimeInterval = 60
        try await E2EServer.awaitReady(handle: handle, supervisor: supervisor, logCenter: logCenter, timeout: readyBudget) {
            let deadline = Date().addingTimeInterval(readyBudget - 5)
            while true {
                let c = SafariMCPBridgeClient(endpoint: URL(string: "http://127.0.0.1:\(port)/mcp")!)
                do {
                    _ = try await c.connect(timeout: 2)
                    await c.close()
                    return
                } catch {
                    await c.close()
                    guard Date() < deadline else { throw error }
                    try await Task.sleep(nanoseconds: 500_000_000)  // sleep-is-subject: real E2E/subprocess retry backoff
                }
            }
        }

        let pass = SafariVerificationPass(logCenter: logCenter)
        let report = try await pass.run(previewURL: URL(string: "https://example.com/")!, port: port)

        // The live bridge's exact tool catalog is version-dependent (resolved default 2 tries a
        // preferred name per capability and degrades what it can't find), so this only asserts
        // the pass completed a real round-trip against a live Safari session — at least one
        // section resolved to real data — not which specific capabilities that server exposes.
        let anyAvailable =
            { if case .available = report.console { return true }; return false }()
            || { if case .available = report.network { return true }; return false }()
            || { if case .available = report.pageContent { return true }; return false }()
            || { if case .available = report.screenshot { return true }; return false }()
        #expect(anyAvailable)
    }
}

/// Gate for `SafariMCPBridgeE2ETests`: opt-in env var plus `safaridriver` actually present.
/// Deliberately does NOT check for `npx`/Node — `npx -y` fetching `mcp-proxy` over the network is
/// itself part of what this test needs to succeed, so a missing `npx` should surface as this
/// test's own failure (a clear "command not found" from the spawned process), not a silent skip.
enum SafariMCPBridgeE2EPrerequisites {
    static var met: Bool {
        ProcessInfo.processInfo.environment["ANGLESITE_SAFARI_MCP_E2E"] == "1"
            && FileManager.default.isExecutableFile(atPath: "/usr/bin/safaridriver")
    }
}
