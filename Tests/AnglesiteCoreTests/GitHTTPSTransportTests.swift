#if canImport(Darwin)
import Foundation
import Testing
import AnglesiteTestSupport
import SwiftGit2
@testable import AnglesiteCore

/// Real HTTPS through the in-process libgit2 (#2624). A libgit2 update can rename the build
/// settings that turn HTTPS on. The package then still compiles, and `git_libgit2_features` can
/// still report HTTPS, but each GitHub backup fails. Only a connection shows that.
///
/// Neither test needs an account, and neither one writes to a remote. `build-test` runs this suite
/// in its timing-sensitive step (`scripts/lib/timing-sensitive-tests.sh`), because under the full
/// parallel run a slow answer to the network check below would look like a missing network.
@Suite("GitHTTPSTransport", .serialized) struct GitHTTPSTransportTests {

    private struct FetchOutcome: Sendable {
        /// nil when the fetch succeeded and `refs/remotes/origin/master` exists afterwards.
        let errorCode: Int32?
        let message: String
    }

    /// Fetches `url` into a new, empty repository with the app's libgit2 setup and no credentials.
    private func fetch(from url: String) async throws -> FetchOutcome {
        let directory = try makeTempDir(prefix: "git-https")
        defer { try? FileManager.default.removeItem(at: directory) }
        return await InProcessGit.offPool {
            SwiftGit2Bootstrap.ensureInitialized
            let master = Repository.create(at: directory, bare: true).flatMap { repo in
                repo.addRemote(named: "origin", url: url)
                    .flatMap { remote in repo.fetch(remote) }
                    .flatMap { _ in repo.reference(named: "refs/remotes/origin/master") }
            }
            switch master {
            case .success: return FetchOutcome(errorCode: nil, message: "")
            case .failure(let error):
                return FetchOutcome(errorCode: Int32(error.code), message: error.localizedDescription)
            }
        }
    }

    @Test(
        "a public GitHub repository can be fetched over HTTPS",
        .enabled("github.com is not reachable from this machine") { await gitHubIsReachable() }
    )
    func fetchesFromGitHub() async throws {
        var outcome = try await fetch(from: publicRepositoryURL)
        // One more try, for a connection that drops. A missing transport or a refused certificate
        // fails both times.
        if outcome.errorCode != nil { outcome = try await fetch(from: publicRepositoryURL) }
        #expect(outcome.errorCode == nil, "\(outcome.message)")
    }

    /// Needs no network: the server is `openssl s_server` on this machine, with a certificate that
    /// it signed itself. Without the certificate check, libgit2 would go on to read the server's
    /// answer and fail with another error code. Without HTTPS it would not connect at all.
    @Test("a server with an untrusted certificate is refused")
    func refusesUntrustedCertificate() async throws {
        let directory = try makeTempDir(prefix: "git-https-server")
        defer { try? FileManager.default.removeItem(at: directory) }
        let openssl = URL(fileURLWithPath: "/usr/bin/openssl")
        let certificate = directory.appendingPathComponent("cert.pem").path
        let key = directory.appendingPathComponent("key.pem").path

        let made = try await ProcessSupervisor.shared.run(
            source: "test",
            executable: openssl,
            arguments: [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                "-subj", "/CN=127.0.0.1", "-keyout", key, "-out", certificate,
            ]
        )
        try #require(made.exitCode == 0, "openssl req failed: \(made.stderr)")

        let serverLog = directory.appendingPathComponent("server.log")
        func startServer() throws -> (process: Process, url: String) {
            let port = try E2EServer.freePort()
            try Data().write(to: serverLog)
            let output = try FileHandle(forWritingTo: serverLog)
            let server = Process()
            server.executableURL = openssl
            server.arguments = ["s_server", "-accept", "\(port)", "-cert", certificate, "-key", key, "-quiet", "-www"]
            server.standardInput = FileHandle.nullDevice
            server.standardOutput = output
            server.standardError = output
            try server.run()
            return (server, "https://127.0.0.1:\(port)/site.git")
        }

        var server = try startServer()
        defer { server.process.terminate() }
        var outcome = try await fetch(from: server.url)
        // The server needs a moment before it accepts connections.
        for _ in 0..<100 where outcome.message.contains("failed to connect") {
            // It exits when something else took its port first.
            if !server.process.isRunning { server = try startServer() }
            try await Task.sleep(for: .milliseconds(100)) // sleep-is-subject: retry against a real subprocess server that signals no ready event
            outcome = try await fetch(from: server.url)
        }
        let output = (try? String(contentsOf: serverLog, encoding: .utf8)) ?? ""
        #expect(outcome.errorCode == -17 /* GIT_ECERTIFICATE */, "\(outcome.message); the server said: \(output)")
    }
}

/// Small, public, and unchanged for years.
private let publicRepositoryURL = "https://github.com/octocat/Hello-World.git"

/// False only when this machine has no route to GitHub, or GitHub itself is down. It asks for the
/// same ref list that git reads first, through `URLSession`, so a fault in libgit2 can't turn the
/// test off. Any other answer, a certificate error included, leaves the test on.
///
/// File scope, not a member of the suite: see `keychainStoreTestsKeychainReachable`.
private func gitHubIsReachable() async -> Bool {
    guard let url = URL(string: publicRepositoryURL + "/info/refs?service=git-upload-pack") else { return true }
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    do {
        let (_, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 30))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return status < 500 && status != 429
    } catch let error as URLError {
        switch error.code {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
             .networkConnectionLost, .timedOut:
            return false
        default:
            return true
        }
    } catch {
        return true
    }
}
#endif
