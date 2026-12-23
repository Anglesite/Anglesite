// Unit tests for PodmanContainerControl's pure helpers. Gated the same as the type under test —
// podman-driven containers are Linux-only (cross-platform port design §7).
#if canImport(Glibc)
import Testing
import Foundation
import Synchronization
@testable import AnglesiteCore

@Suite("PodmanContainerControl")
struct PodmanContainerControlTests {
    @Test("container name prefixes and passes through a well-formed site ID")
    func containerNamePassesThroughUUID() {
        let name = PodmanContainerControl.containerName(for: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")
        #expect(name == "anglesite-3F2504E0-4F89-11D3-9A0C-0305E82C3301")
    }

    @Test("container name sanitizes characters podman would reject")
    func containerNameSanitizesInvalidCharacters() {
        let name = PodmanContainerControl.containerName(for: "weird id/with:bad*chars")
        #expect(name == "anglesite-weird-id-with-bad-chars")
    }

    @Test("parses a single podman port line")
    func parseHostPortSingleLine() {
        #expect(PodmanContainerControl.parseHostPort(from: "0.0.0.0:34521\n") == 34521)
    }

    @Test("parses the first of multiple podman port lines (dual-stack publish)")
    func parseHostPortMultipleLines() {
        #expect(PodmanContainerControl.parseHostPort(from: "0.0.0.0:34521\n[::]:34521\n") == 34521)
    }

    @Test("parses a bare host:port line without a trailing newline")
    func parseHostPortNoTrailingNewline() {
        #expect(PodmanContainerControl.parseHostPort(from: "127.0.0.1:8080") == 8080)
    }

    @Test("returns nil for empty or unparseable output")
    func parseHostPortInvalidInput() {
        #expect(PodmanContainerControl.parseHostPort(from: "") == nil)
        #expect(PodmanContainerControl.parseHostPort(from: "not-a-port-line\n") == nil)
    }

    @Test("outside a Flatpak sandbox, podman invocations exec podmanExecutable directly")
    func podmanInvocationPassesThroughOutsideFlatpak() {
        let control = PodmanContainerControl(
            podmanExecutable: URL(fileURLWithPath: "/usr/bin/podman"),
            flatpakHostSpawn: false
        )
        let invocation = control.podmanInvocation(["stop", "-t", "5", "anglesite-test"])
        #expect(invocation.executable.path == "/usr/bin/podman")
        #expect(invocation.arguments == ["stop", "-t", "5", "anglesite-test"])
    }

    @Test("inside a Flatpak sandbox, podman invocations route through the injected flatpak-spawn")
    func podmanInvocationRoutesThroughFlatpakSpawn() {
        let control = PodmanContainerControl(
            podmanExecutable: URL(fileURLWithPath: "/usr/bin/podman"),
            flatpakHostSpawn: true,
            flatpakSpawnExecutable: URL(fileURLWithPath: "/some/other/prefix/bin/flatpak-spawn")
        )
        let invocation = control.podmanInvocation(["stop", "-t", "5", "anglesite-test"])
        #expect(invocation.executable.path == "/some/other/prefix/bin/flatpak-spawn")
        #expect(invocation.arguments == ["--host", "/usr/bin/podman", "stop", "-t", "5", "anglesite-test"])
    }

    // MARK: Pinned image (#1291)

    private static let pinned = "ghcr.io/anglesite/anglesite-devserver@sha256:" + String(repeating: "a", count: 64)

    @Test("the pinned image is the default, and a developer's override wins over it")
    func defaultImageOrder() {
        #expect(PodmanContainerControl.defaultImage(environment: [:], pinned: Self.pinned) == Self.pinned)
        #expect(PodmanContainerControl.defaultImage(environment: [:], pinned: nil) == "localhost/anglesite-dev:latest")
        #expect(PodmanContainerControl.defaultImage(
            environment: ["ANGLESITE_DEV_IMAGE": "localhost/mine:1"], pinned: Self.pinned) == "localhost/mine:1")
        #expect(PodmanContainerControl.defaultImage(
            environment: ["ANGLESITE_DEV_IMAGE": ""], pinned: Self.pinned) == Self.pinned)
    }

    @Test("a published pin names one exact digest, never a tag that can move")
    func pinIsADigest() {
        guard let reference = LinuxDevImagePin.reference else { return } // nothing published yet
        #expect(reference.range(
            of: "^[a-z0-9._:/-]+@sha256:[0-9a-f]{64}$", options: .regularExpression) != nil, "\(reference)")
    }

    /// Stands in for the podman CLI: records each call's arguments, one call to a line, and exits
    /// with the code the test gives that command. `run` always fails, which ends `start` right
    /// after the step under test.
    private struct FakePodman {
        let directory: URL
        var executable: URL { directory.appendingPathComponent("podman") }
        var repo: URL { directory.appendingPathComponent("Source", isDirectory: true) }

        /// A `slowPull` takes 20 seconds, and records it when it is told to stop before that. It
        /// waits in short steps because `Process` sees a child's exit only once the child's own
        /// children are gone too.
        init(exists: Int, pull: Int = 0, pullError: String = "", slowPull: Bool = false) async throws {
            directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("fake-podman-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent("Source/.git", isDirectory: true), withIntermediateDirectories: true)
            let script = """
                #!/bin/sh
                echo "$*" >> '\(directory.path)/calls'
                case "$1" in
                    image) exit \(exists) ;;
                    pull)
                        echo '\(pullError)' >&2
                        trap "echo 'pull stopped' >> '\(directory.path)/calls'; exit 143" TERM
                        i=0; while [ $i -lt \(slowPull ? 200 : 0) ]; do sleep 0.1; i=$((i+1)); done
                        exit \(pull) ;;
                    *) echo 'Error: test stop' >&2; exit 125 ;;
                esac
                """
            // `sh` writes the file, not this process: a child that another test starts meanwhile
            // would inherit the open file, and Linux refuses to run a file that is open for
            // writing ("Text file busy").
            let written = try await ProcessSupervisor().run(
                source: "test", executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", #"printf '%s\n' "$2" > "$1" && chmod 755 "$1""#, "sh", executable.path, script],
                logCenter: LogCenter())
            try #require(written.exitCode == 0, "\(written.stderr)")
        }

        /// The first two words of each recorded call.
        func calls() throws -> [String] {
            try String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)
                .split(separator: "\n").map { $0.split(separator: " ").prefix(2).joined(separator: " ") }
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    /// Runs `start` against `podman` until it fails.
    private static func start(
        _ podman: FakePodman, image: String = pinned
    ) async -> (error: LocalContainerError?, downloads: [Bool]) {
        let downloads = Mutex<[Bool]>([])
        let control = PodmanContainerControl(
            image: image,
            onImageDownload: { downloading in downloads.withLock { $0.append(downloading) } },
            podmanExecutable: podman.executable, supervisor: ProcessSupervisor(),
            logCenter: LogCenter(), flatpakHostSpawn: false)
        var failure: LocalContainerError?
        do {
            _ = try await control.start(siteID: "s", sourceRepo: podman.repo, ref: "HEAD") { _, _ in }
        } catch {
            failure = error as? LocalContainerError
        }
        return (failure, downloads.withLock { $0 })
    }

    @Test("the first start downloads the pinned image, says so, and then boots")
    func firstStartDownloads() async throws {
        let podman = try await FakePodman(exists: 1)
        defer { podman.remove() }
        let result = await Self.start(podman)
        #expect(try podman.calls() == ["image exists", "pull \(Self.pinned)", "run -d"])
        #expect(result.downloads == [true, false])
    }

    @Test("later starts don't download again")
    func laterStartsDoNotDownload() async throws {
        let podman = try await FakePodman(exists: 0)
        defer { podman.remove() }
        let result = await Self.start(podman)
        #expect(try podman.calls() == ["image exists", "run -d"])
        #expect(result.downloads.isEmpty)
    }

    @Test("a developer's local image is never looked for on a registry")
    func localImageIsNeverDownloaded() async throws {
        let podman = try await FakePodman(exists: 1)
        defer { podman.remove() }
        let result = await Self.start(podman, image: PodmanContainerControl.localImage)
        #expect(result.error == .bootFailed("podman run failed (exit 125): Error: test stop\n"))
        #expect(try podman.calls() == ["run -d"])
    }

    @Test("a failed download stops the start with its own error, and ends the download signal")
    func failedDownload() async throws {
        let podman = try await FakePodman(exists: 1, pull: 125, pullError: "dial tcp: lookup ghcr.io: no such host")
        defer { podman.remove() }
        let result = await Self.start(podman)
        #expect(try podman.calls() == ["image exists", "pull \(Self.pinned)"])
        #expect(result.downloads == [true, false])
        guard case .imageDownloadFailed(let detail)? = result.error else {
            Issue.record("expected imageDownloadFailed, got \(String(describing: result.error))")
            return
        }
        #expect(detail.contains("no such host"))
    }

    @Test("cancelling the start stops podman's download and boots nothing")
    func cancelStopsTheDownload() async throws {
        let podman = try await FakePodman(exists: 1, slowPull: true)
        defer { podman.remove() }
        let (downloads, continuation) = AsyncStream<Bool>.makeStream()
        let control = PodmanContainerControl(
            image: Self.pinned, onImageDownload: { continuation.yield($0) },
            podmanExecutable: podman.executable, supervisor: ProcessSupervisor(),
            logCenter: LogCenter(), flatpakHostSpawn: false)
        let start = Task {
            _ = try await control.start(siteID: "s", sourceRepo: podman.repo, ref: "HEAD") { _, _ in }
        }
        _ = await downloads.first { $0 }
        start.cancel()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(try podman.calls() == ["image exists", "pull \(Self.pinned)", "pull stopped"])
    }

    @Test("podman failing to look for the image isn't read as \"not downloaded yet\"")
    func brokenPodman() async throws {
        let podman = try await FakePodman(exists: 125)
        defer { podman.remove() }
        let result = await Self.start(podman)
        #expect(try podman.calls() == ["image exists"])
        #expect(result.error == .bootFailed("podman image exists failed (exit 125): "))
    }

    @Test("a missing podman is reported before any download")
    func missingPodman() async throws {
        let podman = try await FakePodman(exists: 0)
        defer { podman.remove() }
        try FileManager.default.removeItem(at: podman.executable)
        let result = await Self.start(podman)
        guard case .runtimeMissing? = result.error else {
            Issue.record("expected runtimeMissing, got \(String(describing: result.error))")
            return
        }
        #expect(result.downloads.isEmpty)
    }

    // The messages are podman 4.9.3's own, with the references shortened.
    @Test("a download that can't succeed says reinstall; one that can says try again")
    func pullFailureSorting() {
        let refused = [
            "Error: initializing source docker://ghcr.io/x@sha256:a: reading manifest sha256:a in ghcr.io/x: manifest unknown",
            "Error: initializing source docker://ghcr.io/x@sha256:a: Requesting bearer token: invalid status code from registry 403 (Forbidden)",
        ]
        for output in refused {
            #expect(PodmanContainerControl.pullFailure(exitCode: 125, output: output)
                == .imageUnavailable("podman pull failed (exit 125): \(output)"))
        }
        let retryable = [
            "Error: initializing source docker://ghcr.io/x@sha256:a: pinging container registry ghcr.io: Get \"https://ghcr.io/v2/\": dial tcp: lookup ghcr.io: no such host",
            "Error: writing blob: adding layer with blob \"sha256:b\": processing tar file: write /usr/bin/node: no space left on device",
        ]
        for output in retryable {
            #expect(PodmanContainerControl.pullFailure(exitCode: 125, output: output)
                == .imageDownloadFailed("podman pull failed (exit 125): \(output)"))
        }
        #expect(PodmanContainerControl.pullFailure(exitCode: 127, output: "not found")
            == .runtimeMissing("podman pull failed (exit 127): not found"))
    }
}
#endif
