import Foundation
import AnglesiteCore
import AnglesiteContainer
import Containerization

/// Distinct sentinel error thrown by `ContainerizationControl.racingTimeout`'s `timeoutError`
/// autoclosure in `runPauseResume`'s still-paused `container.stop()` check — lets that `catch`
/// tell "our own bound gave up because the call hung" apart from whatever `container.stop()`
/// itself throws (the expected VZ-level rejection), which a shared/generic error type couldn't.
private struct PauseResumeProbeTimeout: Error {}

// `anglesite-container-probe` — a standalone, entitled CLI for exercising
// `ContainerizationControl`'s live vsock/boot path outside `swift test`.
//
// swiftpm-testing-helper (the process `swift test` actually runs) cannot carry
// `com.apple.security.virtualization` — Apple's toolchain is not ours to re-sign — so a bare
// `swift test` can never reach VM creation for `AnglesiteContainerLocalTests`'s live cases: it
// fails before `dialVsock` is ever called. This probe links `AnglesiteContainer` directly into
// its own executable, which `scripts/run-container-probe.sh` code-signs with
// `Resources/container-probe.entitlements` after building, so the *actual* running process
// carries the entitlement `swift test` cannot grant.
//
// Subcommands:
//   echo  — mirrors VsockEchoEndToEndTests: bare container, guest socat vsock-echo listener,
//           host dialVsock round-trip. THE decision gate for Task 4b.
//   boot  — mirrors ContainerizationControlTests.bootsAndServes: full start() against a
//           throwaway Astro repo, polling the preview URL for a live HTTP response. Task 5's gate.
//   workers-dev — mirrors ContainerizationControlTests.startsWorkersDevForActiveWorker: boot a
//           container, start local `cf dev` for one active (fixture) worker, poll its URL
//           for a live HTTP response. The #708 local-runtime feature's own decision gate.
//   worker-toggle — mirrors WorkerToggleEndToEndTests.toggleRestartsLocalWorkerDev: boots a
//           LocalContainerSiteRuntime with an empty active-worker set, calls
//           updateActiveWorkers to toggle a settings-activated worker on (asserting the state
//           re-settles to .ready with a reachable workersDevURL), then toggles it back off
//           (asserting workersDevURL returns to nil). The #919 decision gate.
//   pause-resume — bare container + guest vsock echo listener, confirm a round trip, pause the
//           VM, resume it, confirm a FRESH dial still reaches the listener, then EMPIRICALLY
//           confirm the resume-before-stop ordering: a direct `container.stop()` call while still
//           paused must throw, and a resume-then-stop must succeed cleanly. The decision gate for
//           the suspend-on-window-close plan.
//   apply-edit — boots a `LocalContainerSiteRuntime`, drives a real `apply_edit` through
//           `MCPApplyEditRouter` wired exactly like production (`MCPApplyEditRouter.persister`:
//           `persistEdit` only invoked when the reply carries a non-nil `commit`), and asserts
//           both that the reply's `commit` is non-nil (the #718/#1066 regression — the in-guest
//           `recordEdit` silently returning `undefined` on a missing git identity) and that the
//           host `Source/` file actually changed. The #81 smoke matrix's "case 8" persistence
//           gate, runnable without a GUI or a literal human hand.
//   insert-image — the same shape as apply-edit, for a real `insert-image` drop instead of a
//           text edit. Asserts the reply's `commit` is non-nil AND that BOTH the host `.astro`
//           patch and the host `public/images/` asset it references actually landed — the #1422
//           regression, where the sidecar's `onApplied` hook silently dropped the optimized
//           image bytes from the persisted commit even when the source patch made it through.
//   dry-run-timing — a measurement, not a gate (#2407): boots the site repo named by
//           ANGLESITE_PROBE_SITE and times `apply_edit` dry runs through `MCPApplyEditRouter`,
//           the round trip a reviewed assistant edit makes before its card shows.

@main
struct AnglesiteContainerProbe {
    static func main() async {
        let args = CommandLine.arguments.dropFirst()
        guard let subcommand = args.first else {
            FileHandle.standardError.write(
                Data("usage: anglesite-container-probe <echo|boot|workers-dev|worker-toggle|pause-resume|apply-edit|insert-image|dry-run-timing>\n".utf8))
            exit(2)
        }

        let exitCode: Int32
        switch subcommand {
        case "echo":
            exitCode = await runEcho()
        case "boot":
            exitCode = await runBoot()
        case "workers-dev":
            exitCode = await runWorkersDev()
        case "worker-toggle":
            exitCode = await runWorkerToggle()
        case "pause-resume":
            exitCode = await runPauseResume()
        case "apply-edit":
            exitCode = await runApplyEdit()
        case "insert-image":
            exitCode = await runInsertImage()
        case "dry-run-timing":
            exitCode = await runDryRunTiming()
        default:
            FileHandle.standardError.write(
                Data("unknown subcommand '\(subcommand)' (expected echo|boot|workers-dev|worker-toggle|pause-resume|apply-edit|insert-image|dry-run-timing)\n".utf8))
            exitCode = 2
        }
        exit(exitCode)
    }

    /// Logs every guest-process output line to stderr, tagged with its stream — the same
    /// diagnostic trail `LocalContainerSiteRuntime`/the test suite capture via `onOutput`. A
    /// `@Sendable` closure constant (rather than a plain static method reference) so it converts
    /// cleanly to the `@Sendable (String, LogCenter.Stream) -> Void` the seam expects.
    private static let logLine: @Sendable (String, LogCenter.Stream) -> Void = { line, stream in
        FileHandle.standardError.write(Data("[\(stream)] \(line)\n".utf8))
    }

    // MARK: - echo

    /// Mirrors `VsockEchoEndToEndTests.vsockEchoRoundTrip`: boot a bare container (no repo
    /// mount), start a guest socat vsock-echo listener on :9999, dial it from the host, and
    /// confirm a round-tripped payload. THE live decision gate — see the task brief.
    private static func runEcho() async -> Int32 {
        let siteID = "vsock-echo-probe"
        let control = ContainerizationControl()

        let container: LinuxContainer
        do {
            container = try await control.makeBareContainer(siteID: siteID)
        } catch {
            print("GATE: FAIL — makeBareContainer threw: \(error)")
            return 1
        }

        // ALWAYS stopBareContainer on every exit path below — the defer-equivalent the brief
        // calls for. `defer` bodies can't `await`, so every early return funnels through this
        // instead of a literal `defer`.
        func fail(_ message: String) async -> Int32 {
            print(message)
            await control.stopBareContainer(container, siteID: siteID)
            return 1
        }

        do {
            try await control.runDetached(
                container, id: "echo", label: "echo", onOutput: logLine,
                ["/usr/bin/socat", "VSOCK-LISTEN:9999,reuseaddr,fork", "EXEC:cat"])
        } catch {
            return await fail("GATE: FAIL — failed to launch guest socat echo listener: \(error)")
        }

        // Retry the dial until the listener is up (socat needs a beat to bind) — up to ~10s.
        var handle: FileHandle?
        var lastDialError: Error?
        for _ in 0..<40 {
            do {
                handle = try await container.dialVsock(port: 9999)
                break
            } catch {
                lastDialError = error
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        guard let fh = handle else {
            return await fail("GATE: FAIL — never dialed guest vsock :9999 within 10s; last error: "
                + "\(String(describing: lastDialError))")
        }

        let payload = Data("ping-vsock-echo\n".utf8)
        do {
            try fh.write(contentsOf: payload)
        } catch {
            return await fail("GATE: FAIL — write to vsock handle failed: \(error)")
        }

        // Read until the payload echoes back (or a 10s deadline) — the historical #69 signature
        // to watch for is dial-ok followed by an instant EOF/EPIPE (empty `availableData` forever).
        var received = Data()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while received.count < payload.count, ContinuousClock.now < deadline {
            let chunk = fh.availableData
            if chunk.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            } else {
                received.append(chunk)
            }
        }
        try? fh.close()

        guard received == payload else {
            return await fail("GATE: FAIL — echo mismatch: got \(received.count)/\(payload.count) bytes "
                + "(\(received as NSData)) — dial-ok/instant-EOF signature means the vsock data "
                + "path is broken at the framework layer")
        }

        print("GATE: PASS")
        await control.stopBareContainer(container, siteID: siteID)
        return 0
    }

    // MARK: - pause-resume

    /// Decision gate for the suspend-on-window-close feature (docs/superpowers/plans/
    /// 2026-07-27-suspend-container-on-window-close.md): boot a bare container with a guest vsock
    /// echo listener, confirm a round trip, pause the VM, resume it, and confirm a FRESH dial still
    /// reaches the (never-restarted) guest listener. Then EMPIRICALLY confirms the resume-before-stop
    /// ordering `PausedContainerRegistry.teardown` depends on: pauses again and calls
    /// `container.stop()` directly while still paused, confirming it actually throws (a still-paused
    /// VM's `VirtualMachineInstanceState` reads `.unknown`, not `.running`, and
    /// `VZVirtualMachineInstance.stop()` guards on exactly that state) — failing the gate if it does
    /// NOT throw, since that would be a genuinely different finding — and then confirms the
    /// resume-then-stop path production code will actually use succeeds cleanly.
    private static func runPauseResume() async -> Int32 {
        let siteID = "vsock-pause-resume-probe"
        let control = ContainerizationControl()

        let container: LinuxContainer
        do {
            container = try await control.makeBareContainer(siteID: siteID)
        } catch {
            print("GATE: FAIL — makeBareContainer threw: \(error)")
            return 1
        }

        func fail(_ message: String) async -> Int32 {
            print(message)
            await control.stopBareContainer(container, siteID: siteID)
            return 1
        }

        do {
            try await control.runDetached(
                container, id: "echo", label: "echo", onOutput: logLine,
                ["/usr/bin/socat", "VSOCK-LISTEN:9999,reuseaddr,fork", "EXEC:cat"])
        } catch {
            return await fail("GATE: FAIL — failed to launch guest socat echo listener: \(error)")
        }

        func roundTrip() async -> Bool {
            var handle: FileHandle?
            for _ in 0..<40 {
                if let h = try? await container.dialVsock(port: 9999) { handle = h; break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard let fh = handle else { return false }
            let payload = Data("ping-vsock-echo\n".utf8)
            guard (try? fh.write(contentsOf: payload)) != nil else { return false }
            var received = Data()
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while received.count < payload.count, ContinuousClock.now < deadline {
                let chunk = fh.availableData
                if chunk.isEmpty { try? await Task.sleep(for: .milliseconds(100)) } else { received.append(chunk) }
            }
            try? fh.close()
            return received == payload
        }

        guard await roundTrip() else {
            return await fail("GATE: FAIL — pre-pause echo round-trip failed")
        }
        print("GATE: pre-pause round-trip OK")

        do {
            try await container.withVirtualMachineInstance { vm in try await vm.pause() }
        } catch {
            return await fail("GATE: FAIL — vm.pause() threw: \(error)")
        }
        print("GATE: pause() succeeded")

        do {
            try await container.withVirtualMachineInstance { vm in try await vm.resume() }
        } catch {
            return await fail("GATE: FAIL — vm.resume() threw: \(error)")
        }
        print("GATE: resume() succeeded")

        guard await roundTrip() else {
            return await fail(
                "GATE: FAIL — post-resume echo round-trip failed (fresh dial after resume) — vsock "
                + "connections/listeners may not survive pause/resume; suspend-on-close is not viable "
                + "as designed, escalate to the user before continuing this plan")
        }
        print("GATE: post-resume round-trip OK")

        // Resume-before-stop ordering: pause again (no resume this time), then EMPIRICALLY confirm
        // stopping a still-paused container fails — this is the actual claim
        // `PausedContainerRegistry.teardown` (Task 2) and `ContainerizationControl`'s resume-failure
        // fallback (Task 5) depend on, not just asserted in a comment. A still-paused VM's
        // `VirtualMachineInstanceState` reads `.unknown` (not `.running`), and
        // `VZVirtualMachineInstance.stop()` guards on exactly that state, so `container.stop()`
        // should throw. Called directly (NOT through `stopBareContainer`, which swallows errors with
        // `try?`) so a throw is actually observed here.
        do {
            try await container.withVirtualMachineInstance { vm in try await vm.pause() }
        } catch {
            return await fail("GATE: FAIL — second vm.pause() threw: \(error)")
        }
        print("GATE: pause() succeeded (2nd time)")

        do {
            // Bounded via `ContainerizationControl.racingTimeout` — NOT a `withThrowingTaskGroup`-based
            // race. A structured race still awaits every child task (even a cancelled one) before
            // returning, so if `container.stop()` doesn't itself observe cancellation and hangs (e.g.
            // issuing guest-agent RPCs over vsock to a frozen guest before ever reaching the VZ-level
            // state guard that's supposed to throw), a group-based race would hang right along with it.
            // `racingTimeout` instead races an unstructured `Task` against a timeout `Task` and abandons
            // the loser, so a genuine hang here can't block this probe forever.
            try await ContainerizationControl.racingTimeout(
                timeout: .seconds(15),
                timeoutError: PauseResumeProbeTimeout()
            ) {
                try await container.stop()
            }
            return await fail(
                "GATE: FAIL — container.stop() succeeded on a still-paused VM (expected it to throw "
                + "'vm is not running'); the resume-before-stop ordering the plan assumes does NOT "
                + "hold as predicted — this is a genuinely different finding, escalate before "
                + "continuing the suspend-on-close plan")
        } catch is PauseResumeProbeTimeout {
            // Distinguish a real hang from the expected VZ-level rejection: this is `racingTimeout`'s
            // own synthetic timeout error, meaning `container.stop()` never returned at all within 15s
            // — NOT the VZ state guard throwing as predicted. Folding this into the same success message
            // would misreport a hang as if it had confirmed the expected rejection.
            return await fail(
                "GATE: FAIL — container.stop() hung on a still-paused VM instead of throwing within 15s "
                + "(timed out) — this is a different finding than the expected VZ state-guard rejection, "
                + "escalate before continuing the suspend-on-close plan")
        } catch {
            print("GATE: container.stop() correctly threw while still paused: \(error)")
        }

        // Resume-then-stop: the pattern all production code will actually use.
        do {
            try await container.withVirtualMachineInstance { vm in try await vm.resume() }
        } catch {
            return await fail("GATE: FAIL — resume-before-stop's resume() threw: \(error)")
        }
        print("GATE: resume() succeeded (2nd time)")

        do {
            try await container.stop()
        } catch {
            return await fail(
                "GATE: FAIL — container.stop() threw after resume (expected a clean stop): \(error)")
        }
        print("GATE: container.stop() succeeded after resume")

        print("GATE: PASS")
        // `container.stop()` already succeeded above, so this repeats it — but `LinuxContainer.stop()`
        // explicitly allows being called multiple times (it returns immediately once `state ==
        // .stopped`), so this is a safe no-op for the stop call itself. Reused anyway (rather than
        // hand-duplicating its other steps) so the vmnet allocation is released and the ext4
        // rootfs/initfs artifacts are removed, matching every other exit path in this file.
        await control.stopBareContainer(container, siteID: siteID)
        return 0
    }

    // MARK: - boot

    /// Mirrors `ContainerizationControlTests.bootsAndServes`: full `start()` against a throwaway
    /// Astro repo (git init + one commit), bounded poll of the returned preview URL for a live
    /// HTTP response, reporting boot wall-clock. Task 5's gate — compile-checked here, not run
    /// as part of Task 4b (per the task brief).
    private static func runBoot() async -> Int32 {
        let siteID = "container-boot-probe"
        let control = ContainerizationControl()

        let repo: URL
        do {
            repo = try makeThrowawayAstroRepo()
        } catch {
            print("BOOT: FAIL — could not create throwaway Astro repo: \(error)")
            return 1
        }
        defer { try? FileManager.default.removeItem(at: repo) }

        let clock = ContinuousClock()
        let start = clock.now
        let session: LocalContainerSession
        do {
            session = try await control.start(siteID: siteID, sourceRepo: repo, ref: "HEAD", onOutput: logLine)
        } catch {
            print("BOOT: FAIL — control.start threw: \(error)")
            return 1
        }

        let ok = await pollForHTTPResponse(session.previewURL, timeout: .seconds(120))
        let elapsed = clock.now - start
        try? await control.stop(siteID: siteID)

        guard ok else {
            print("BOOT: FAIL — preview URL never answered within the timeout (elapsed \(elapsed))")
            return 1
        }

        print("BOOT: PASS (boot wall-clock: \(elapsed))")
        return 0
    }

    // MARK: - workers-dev

    /// Mirrors `ContainerizationControlTests.startsWorkersDevForActiveWorker`: boot a container,
    /// start local `cf dev` for one active (fixture) worker, poll its URL for a live HTTP
    /// response. The #708 local-runtime feature's own decision gate.
    private static func runWorkersDev() async -> Int32 {
        let siteID = "workers-dev-probe"
        let control = ContainerizationControl()

        let repo: URL
        do {
            repo = try makeThrowawayAstroRepo()
        } catch {
            print("WORKERS-DEV: FAIL — could not create throwaway Astro repo: \(error)")
            return 1
        }
        defer { try? FileManager.default.removeItem(at: repo) }

        do {
            _ = try await control.start(siteID: siteID, sourceRepo: repo, ref: "HEAD", onOutput: logLine)
        } catch {
            print("WORKERS-DEV: FAIL — control.start threw: \(error)")
            return 1
        }

        let workers = [WorkerDescriptor(
            id: "indieauth", displayName: "IndieAuth", description: "probe fixture", group: "identity",
            binding: .settingsActivated, resources: .init(needsD1: true, needsKV: true, needsR2: false))]
        let workersDevURL: URL
        do {
            workersDevURL = try await control.startWorkersDev(siteID: siteID, workers: workers, onOutput: logLine)
        } catch {
            print("WORKERS-DEV: FAIL — control.startWorkersDev threw: \(error)")
            try? await control.stop(siteID: siteID)
            return 1
        }

        let ok = await pollForHTTPResponse(workersDevURL, timeout: .seconds(60))
        try? await control.stop(siteID: siteID)

        guard ok else {
            print("WORKERS-DEV: FAIL — \(workersDevURL) never answered within the timeout")
            return 1
        }

        print("WORKERS-DEV: PASS")
        return 0
    }

    // MARK: - worker-toggle

    /// Mirrors `WorkerToggleEndToEndTests.toggleRestartsLocalWorkerDev`: boots a
    /// `LocalContainerSiteRuntime` (not the bare `ContainerizationControl` the other subcommands
    /// exercise) with an empty active-worker set, calls `updateActiveWorkers` to toggle a
    /// settings-activated fixture worker on, polls the returned `workersDevURL` for a live HTTP
    /// response, then toggles it back off and confirms `workersDevURL` returns to nil. The #919
    /// decision gate for the Workers tab's (#917) toggle→restart path.
    private static func runWorkerToggle() async -> Int32 {
        let siteID = "worker-toggle-probe"

        let package: URL
        do {
            package = try makeThrowawayPackage()
        } catch {
            print("WORKER-TOGGLE: FAIL — could not create throwaway package: \(error)")
            return 1
        }
        defer { try? FileManager.default.removeItem(at: package) }

        let configStore = SiteConfigStore(configDirectory: AnglesitePackage(url: package).configURL)
        do {
            try await configStore.update { $0 = SiteSettings() }
        } catch {
            print("WORKER-TOGGLE: FAIL — could not save initial (empty) settings: \(error)")
            return 1
        }

        let workers = [WorkerDescriptor(
            id: "indieauth", displayName: "IndieAuth", description: "probe fixture", group: "identity",
            binding: .settingsActivated, resources: .init(needsD1: true, needsKV: true, needsR2: false))]
        let runtime = LocalContainerSiteRuntime(
            ref: "HEAD",
            control: ContainerizationControl(),
            mcpClient: MCPClient(supervisor: .shared),
            workerCatalog: { workers })

        await runtime.start(siteID: siteID, siteDirectory: AnglesitePackage(url: package).sourceURL)
        guard case .ready(_, _, let bootWorkersDevURL) = await runtime.state else {
            print("WORKER-TOGGLE: FAIL — expected .ready after boot, got \(await runtime.state)")
            await runtime.stop()
            return 1
        }
        guard bootWorkersDevURL == nil else {
            print("WORKER-TOGGLE: FAIL — expected a nil workersDevURL at boot (no active workers), got \(bootWorkersDevURL!)")
            await runtime.stop()
            return 1
        }
        print("WORKER-TOGGLE: boot with an empty active-worker set OK")

        let activated = SiteSettings(activeWorkerIDs: ["indieauth"])
        do {
            try await configStore.update { $0 = activated }
        } catch {
            print("WORKER-TOGGLE: FAIL — could not save activated settings: \(error)")
            await runtime.stop()
            return 1
        }
        await runtime.updateActiveWorkers(activated)
        guard case .ready(_, _, let activeWorkersDevURL) = await runtime.state, let workersDevURL = activeWorkersDevURL else {
            print("WORKER-TOGGLE: FAIL — expected .ready with a non-nil workersDevURL after toggle-on, got \(await runtime.state)")
            await runtime.stop()
            return 1
        }

        let reachable = await pollForHTTPResponse(workersDevURL, timeout: .seconds(60))
        guard reachable else {
            print("WORKER-TOGGLE: FAIL — \(workersDevURL) never answered within the timeout after toggle-on")
            await runtime.stop()
            return 1
        }
        print("WORKER-TOGGLE: toggle-on restarted a reachable local cf dev OK")

        let deactivated = SiteSettings()
        do {
            try await configStore.update { $0 = deactivated }
        } catch {
            print("WORKER-TOGGLE: FAIL — could not save deactivated settings: \(error)")
            await runtime.stop()
            return 1
        }
        await runtime.updateActiveWorkers(deactivated)
        guard case .ready(_, _, let stoppedWorkersDevURL) = await runtime.state else {
            print("WORKER-TOGGLE: FAIL — expected .ready after toggle-off, got \(await runtime.state)")
            await runtime.stop()
            return 1
        }
        guard stoppedWorkersDevURL == nil else {
            print("WORKER-TOGGLE: FAIL — expected a nil workersDevURL after toggle-off, got \(stoppedWorkersDevURL!)")
            await runtime.stop()
            return 1
        }
        print("WORKER-TOGGLE: toggle-off stopped local cf dev OK")

        print("GATE: PASS")
        await runtime.stop()
        return 0
    }

    // MARK: - apply-edit

    /// The #81 smoke matrix's "case 8" (MCP edit persistence) as an entitled CLI gate rather
    /// than a GUI walkthrough. Boots a real `LocalContainerSiteRuntime` against a throwaway git
    /// repo, drives a real `apply_edit` for its `<h1>` through a real `MCPApplyEditRouter` wired
    /// exactly like `MCPApplyEditRouter.persister` (`persistEdit` only invoked when the reply's
    /// `commit` is non-nil), and asserts:
    ///   1. the reply is `.applied` with a non-nil `commit` — the #718/#1066 regression was the
    ///      in-guest `recordEdit` silently returning `undefined` on a missing git identity, which
    ///      surfaces here as a nil `commit` (production then never calls `persistEdit` at all);
    ///   2. the host-side `Source/` file (this repo's throwaway working tree, standing in for the
    ///      package's `Source/`) actually reflects the edit once `router.apply` returns — that
    ///      call already awaits `persistEdit` before yielding an `.applied` reply, so no
    ///      additional wait/poll is needed.
    private static func runApplyEdit() async -> Int32 {
        let siteID = "apply-edit-probe"
        let originalHeading = "Anglesite probe"
        let newHeading = "Anglesite probe — apply-edit gate"

        let repo: URL
        do {
            repo = try makeThrowawayAstroRepo()
        } catch {
            print("APPLY-EDIT: FAIL — could not create throwaway Astro repo: \(error)")
            return 1
        }
        defer { try? FileManager.default.removeItem(at: repo) }

        let runtime = LocalContainerSiteRuntime(
            ref: "HEAD",
            control: ContainerizationControl(),
            mcpClient: MCPClient(supervisor: .shared))

        let clock = ContinuousClock()
        let bootStart = clock.now
        await runtime.start(siteID: siteID, siteDirectory: repo)
        guard case .ready = await runtime.state else {
            print("APPLY-EDIT: FAIL — expected .ready after boot, got \(await runtime.state)")
            await runtime.stop()
            return 1
        }
        let bootElapsed = clock.now - bootStart

        let pagePath = repo.appendingPathComponent("src/pages/index.astro")
        guard let before = try? String(contentsOf: pagePath, encoding: .utf8), before.contains(originalHeading) else {
            print("APPLY-EDIT: FAIL — fixture heading '\(originalHeading)' not found in \(pagePath.path) before the edit")
            await runtime.stop()
            return 1
        }

        // Mirrors `MCPApplyEditRouter.persister(for:)` exactly: `persistEdit` only runs when the
        // reply carries a commit, and any thrown error there downgrades the reply to `.failed`
        // with `commit` cleared — see `MCPApplyEditRouter.apply`'s hook-ordering doc.
        let router = MCPApplyEditRouter(
            mcpClient: { await runtime.mcpClient },
            persistEdit: { reply in
                guard reply.commit != nil else { return }
                try await runtime.persistEdit(commit: reply.commit)
            }
        )

        let message = EditMessage(
            id: "apply-edit-probe-1",
            type: .applyEdit,
            path: "/",
            selector: .object([
                "tag": .string("H1"),
                "classes": .array([]),
                "nthChild": .int(1),
                "textContent": .string(originalHeading),
            ]),
            op: "replace-text",
            value: .string(newHeading)
        )

        let reply = await router.apply(message)

        guard reply.status == .applied else {
            print("APPLY-EDIT: FAIL — apply_edit did not succeed: status=\(reply.status) message=\(reply.message ?? "nil")")
            await runtime.stop()
            return 1
        }

        guard let commit = reply.commit, !commit.isEmpty else {
            print(
                "APPLY-EDIT: FAIL — apply_edit applied but returned no commit. This IS the #718/"
                + "#1066 regression: the in-guest recordEdit silently failed (most likely a "
                + "missing git identity for its commit-tree call), so production's "
                + "the persister never even calls persistEdit and the write never reaches host "
                + "Source/.")
            await runtime.stop()
            return 1
        }

        guard let after = try? String(contentsOf: pagePath, encoding: .utf8) else {
            print("APPLY-EDIT: FAIL — could not re-read \(pagePath.path) after the edit")
            await runtime.stop()
            return 1
        }
        guard after.contains(newHeading), !after.contains(">\(originalHeading)<") else {
            print(
                "APPLY-EDIT: FAIL — apply_edit reported commit \(commit) but host Source/ still "
                + "reads:\n\(after)")
            await runtime.stop()
            return 1
        }

        await runtime.stop()
        print("APPLY-EDIT: PASS (boot: \(bootElapsed), commit: \(commit), host Source/ updated)")
        return 0
    }

    // MARK: - dry-run-timing

    /// Measures the delay a reviewed assistant edit adds before its card shows (#2407 item 1):
    /// the `apply_edit` dry run `ApplyEditTool` makes through `MCPApplyEditRouter`. Boots a real
    /// `LocalContainerSiteRuntime` on the site repo at `ANGLESITE_PROBE_SITE` (give it a clone;
    /// a dry run writes nothing, but the boot is not promised to leave the folder alone), then
    /// times dry runs of a text edit that matches (`ANGLESITE_PROBE_TEXT` on page
    /// `ANGLESITE_PROBE_PAGE`, default `/`) and of one that matches nothing. Prints the first
    /// call apart from the rest: it includes any connection setup. A measurement, not a gate:
    /// it fails only when the site doesn't boot or the dry run doesn't answer as expected.
    private static func runDryRunTiming() async -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard let sitePath = env["ANGLESITE_PROBE_SITE"], let text = env["ANGLESITE_PROBE_TEXT"] else {
            print("DRY-RUN-TIMING: FAIL — set ANGLESITE_PROBE_SITE (a clone of a site's Source/) and ANGLESITE_PROBE_TEXT (an element's exact text)")
            return 2
        }
        let page = env["ANGLESITE_PROBE_PAGE"] ?? "/"
        let tag = env["ANGLESITE_PROBE_TAG"] ?? "h2"
        let runs = max(env["ANGLESITE_PROBE_RUNS"].flatMap { Int($0) } ?? 30, 1)

        let runtime = LocalContainerSiteRuntime(
            ref: "HEAD",
            control: ContainerizationControl(),
            mcpClient: MCPClient(supervisor: .shared))
        let clock = ContinuousClock()
        let bootStart = clock.now
        await runtime.start(siteID: "dry-run-timing-probe", siteDirectory: URL(fileURLWithPath: sitePath))
        guard case .ready = await runtime.state else {
            print("DRY-RUN-TIMING: FAIL — expected .ready after boot, got \(await runtime.state)")
            await runtime.stop()
            return 1
        }
        print("DRY-RUN-TIMING: booted in \(clock.now - bootStart)")

        let router = MCPApplyEditRouter(mcpClient: { await runtime.mcpClient }, persistEdit: { _ in })
        let matched = await timeDryRuns(
            "match", router: router, page: page, tag: tag, text: text, runs: runs, expect: .preview)
        let missed = await timeDryRuns(
            "no-match", router: router, page: page, tag: tag,
            text: "zzz dry-run-timing probe text that is not on the page zzz", runs: runs, expect: .failed)
        await runtime.stop()
        guard matched, missed else { return 1 }
        print("DRY-RUN-TIMING: PASS")
        return 0
    }

    /// Times `runs` dry runs of a text edit for the element with `text`, and prints them.
    /// Returns `false` when a reply's status is not `expect`.
    private static func timeDryRuns(
        _ label: String, router: MCPApplyEditRouter, page: String, tag: String, text: String, runs: Int,
        expect: EditReply.Status
    ) async -> Bool {
        let clock = ContinuousClock()
        func format(_ ms: Double) -> String { String(format: "%.1f", ms) }
        var times: [Double] = []
        for i in 0..<runs {
            let message = EditMessage(
                id: "dry-run-timing-\(label)-\(i)", type: .applyEdit, path: page,
                selector: .object([
                    "tag": .string(tag), "classes": .array([]), "nthChild": .int(1),
                    "textContent": .string(text),
                ]),
                op: EditMessage.Op.replaceText, value: .string(text + " (probe)"), dryRun: true)
            let start = clock.now
            let reply = await router.apply(message)
            let elapsed = (clock.now - start).components
            times.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            guard reply.status == expect else {
                print("DRY-RUN-TIMING: FAIL — \(label) run \(i): status=\(reply.status) reason=\(reply.reason ?? "nil") message=\(reply.message ?? "nil")")
                return false
            }
            if i == 0 {
                print("DRY-RUN-TIMING: \(label) first reply: status=\(reply.status) file=\(reply.file ?? "nil") reason=\(reply.reason ?? "nil")")
            }
        }
        let rest = times.dropFirst().sorted()
        if let low = rest.first, let high = rest.last {
            print("DRY-RUN-TIMING: \(label): first \(format(times[0])) ms; next \(rest.count): min \(format(low)) / median \(format(rest[rest.count / 2])) / max \(format(high)) ms")
        }
        print("DRY-RUN-TIMING: \(label) all ms: \(times.map(format).joined(separator: " "))")
        return true
    }

    // MARK: - insert-image

    /// Extends `runApplyEdit`'s case-8 persistence gate to `insert-image` — the #1422 regression.
    /// A "successful" image-drop reply (non-nil `commit`, host `.astro` patched with a new
    /// `<img src="...">`) previously still left the host missing the `public/images/` asset that
    /// `src` references: the sidecar's `onApplied` hook was called with only `{file, range}` for
    /// image ops, silently dropping the optimized WebP bytes `processImageDrop` wrote in the
    /// guest from the commit `persistEdit` copies to host. Asserts, in order:
    ///   1. same as `runApplyEdit` — the reply is `.applied` with a non-nil `commit`;
    ///   2. the host `.astro` file actually contains a new `<img>`;
    ///   3. NEW — the host `public/images/...` asset that `<img>`'s `src` points at actually
    ///      exists. This is the assertion `runApplyEdit` has no equivalent of, and the reason
    ///      this gate exists as a distinct subcommand rather than one more `runApplyEdit` case.
    ///
    /// This gate can only PASS once the sidecar-side fix (Anglesite/anglesite-skills#441) is
    /// tagged and vendored into this app's container image — until then it documents the exact
    /// failure this issue reports.
    private static func runInsertImage() async -> Int32 {
        let siteID = "insert-image-probe"

        let repo: URL
        do {
            repo = try makeThrowawayAstroRepo()
        } catch {
            print("INSERT-IMAGE: FAIL — could not create throwaway Astro repo: \(error)")
            return 1
        }
        defer { try? FileManager.default.removeItem(at: repo) }

        let runtime = LocalContainerSiteRuntime(
            ref: "HEAD",
            control: ContainerizationControl(),
            mcpClient: MCPClient(supervisor: .shared))

        let clock = ContinuousClock()
        let bootStart = clock.now
        await runtime.start(siteID: siteID, siteDirectory: repo)
        guard case .ready = await runtime.state else {
            print("INSERT-IMAGE: FAIL — expected .ready after boot, got \(await runtime.state)")
            await runtime.stop()
            return 1
        }
        let bootElapsed = clock.now - bootStart

        let pagePath = repo.appendingPathComponent("src/pages/index.astro")

        // Mirrors `MCPApplyEditRouter.persister(for:)` exactly — same wiring `runApplyEdit` uses.
        let router = MCPApplyEditRouter(
            mcpClient: { await runtime.mcpClient },
            persistEdit: { reply in
                guard reply.commit != nil else { return }
                try await runtime.persistEdit(commit: reply.commit)
            }
        )

        // A real, decodable 1x1 transparent PNG — processImageDrop's `sharp()` call needs bytes
        // it can actually parse; this gate doesn't care about pixel content or dimensions.
        let onePixelPNGBase64 =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let dataURL = InsertImageEditBuilder.dataURL(
            bytes: Data(base64Encoded: onePixelPNGBase64)!,
            mimeType: "image/png")

        let message = InsertImageEditBuilder.message(
            id: "insert-image-probe-1",
            path: "/",
            filename: "probe.png",
            mimeType: "image/png",
            dataURL: dataURL)

        let reply = await router.apply(message)

        guard reply.status == .applied else {
            print("INSERT-IMAGE: FAIL — apply_edit did not succeed: status=\(reply.status) message=\(reply.message ?? "nil")")
            await runtime.stop()
            return 1
        }

        guard let commit = reply.commit, !commit.isEmpty else {
            print(
                "INSERT-IMAGE: FAIL — apply_edit applied but returned no commit. This is "
                + "Anglesite#1422's FIRST defect (unconfirmed root cause) reproduced for "
                + "insert-image, the same #718/#1066 shape `runApplyEdit` guards for replace-text: "
                + "the in-guest recordEdit silently failed, so production's editPersister never "
                + "even calls persistEdit and the write never reaches host Source/.")
            await runtime.stop()
            return 1
        }

        guard let after = try? String(contentsOf: pagePath, encoding: .utf8), after.contains("<img") else {
            print(
                "INSERT-IMAGE: FAIL — apply_edit reported commit \(commit) but host "
                + "\(pagePath.path) has no <img>:\n\((try? String(contentsOf: pagePath, encoding: .utf8)) ?? "<unreadable>")")
            await runtime.stop()
            return 1
        }

        guard let src = extractFirstImgSrc(from: after) else {
            print("INSERT-IMAGE: FAIL — could not find a src=\"...\" attribute on the patched <img>:\n\(after)")
            await runtime.stop()
            return 1
        }

        // `src` is page-root-relative (e.g. "/images/probe.webp"); Astro serves it from `public/`.
        let assetPath = repo.appendingPathComponent("public\(src)")
        guard FileManager.default.fileExists(atPath: assetPath.path) else {
            print(
                "INSERT-IMAGE: FAIL — host \(pagePath.lastPathComponent) references \(src) but "
                + "host \(assetPath.path) does not exist. This IS Anglesite#1422's SECOND defect: "
                + "the optimized image bytes processImageDrop wrote in the guest never made it "
                + "into the persisted commit, so a \"successful\" insert-image leaves host "
                + "Source/ pointing at asset bytes that were never delivered.")
            await runtime.stop()
            return 1
        }

        await runtime.stop()
        print(
            "INSERT-IMAGE: PASS (boot: \(bootElapsed), commit: \(commit), host Source/ + "
            + "\(assetPath.lastPathComponent) both present)")
        return 0
    }

    /// Pulls the value of the first `src="..."` attribute out of a single `<img>` tag — enough
    /// for this gate's one-image fixture; not a general HTML/Astro parser.
    private static func extractFirstImgSrc(from markup: String) -> String? {
        guard let imgRange = markup.range(of: #"<img\b[^>]*>"#, options: .regularExpression) else { return nil }
        let tag = String(markup[imgRange])
        guard let srcRange = tag.range(of: #"src="[^"]*""#, options: .regularExpression) else { return nil }
        let srcAttr = String(tag[srcRange]) // src="/images/probe.webp"
        return String(srcAttr.dropFirst("src=\"".count).dropLast())
    }

    /// Polls `url` for any HTTP response (any status code is a pass — we only care that the
    /// guest dev server is accepting connections and speaking HTTP), bounded by `timeout`.
    private static func pollForHTTPResponse(_ url: URL, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            do {
                let (_, response) = try await URLSession.shared.data(from: url)
                if response is HTTPURLResponse { return true }
            } catch {
                // Not ready yet — the guest may still be installing deps / starting astro.
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    /// Create a throwaway on-disk git repo containing a minimal Astro site and an initial
    /// commit. Mirrors `ContainerizationControlTests.makeThrowawayAstroRepo` — kept as a small,
    /// self-contained helper here rather than sharing code across the test target/executable
    /// boundary (SwiftPM test targets aren't importable from an executable target).
    private static func makeThrowawayAstroRepo() throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("anglesite-probe-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        try """
        {
          "name": "anglesite-probe",
          "private": true,
          "dependencies": { "astro": "*" }
        }
        """.write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        let pages = dir.appendingPathComponent("src/pages", isDirectory: true)
        try fm.createDirectory(at: pages, withIntermediateDirectories: true)
        try "<html><body><h1>Anglesite probe</h1></body></html>\n"
            .write(to: pages.appendingPathComponent("index.astro"), atomically: true, encoding: .utf8)

        func git(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = dir
            p.environment = ProcessInfo.processInfo.environment
                .merging(["GIT_AUTHOR_NAME": "probe", "GIT_AUTHOR_EMAIL": "probe@anglesite.test",
                          "GIT_COMMITTER_NAME": "probe", "GIT_COMMITTER_EMAIL": "probe@anglesite.test"]) { _, new in new }
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw LocalContainerError.cloneFailed("git \(args.joined(separator: " ")) exited \(p.terminationStatus)")
            }
        }
        try git(["init", "-q"])
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", "initial"])
        return dir
    }

    /// Create a throwaway `.anglesite` package for `worker-toggle`: `Source/` holds the same
    /// minimal Astro project + initial commit as `makeThrowawayAstroRepo`, and `Config/` is where
    /// `SiteConfigStore` persists the active-worker settings `LocalContainerSiteRuntime`'s
    /// `updateActiveWorkers`/`startWorkersDevIfActive` re-read from disk. A bare repo (as
    /// `makeThrowawayAstroRepo` returns) has no `Config/` sibling, so `worker-toggle` needs this
    /// distinct helper rather than reusing that one directly.
    private static func makeThrowawayPackage() throws -> URL {
        let fm = FileManager.default
        let package = fm.temporaryDirectory
            .appendingPathComponent("anglesite-worker-toggle-probe-\(UUID().uuidString).anglesite", isDirectory: true)
        let sourceURL = AnglesitePackage(url: package).sourceURL
        try fm.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: AnglesitePackage(url: package).configURL, withIntermediateDirectories: true)

        try """
        {
          "name": "anglesite-worker-toggle-probe",
          "private": true,
          "dependencies": { "astro": "*" }
        }
        """.write(to: sourceURL.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        let pages = sourceURL.appendingPathComponent("src/pages", isDirectory: true)
        try fm.createDirectory(at: pages, withIntermediateDirectories: true)
        try "<html><body><h1>Anglesite worker-toggle probe</h1></body></html>\n"
            .write(to: pages.appendingPathComponent("index.astro"), atomically: true, encoding: .utf8)

        func git(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = sourceURL
            p.environment = ProcessInfo.processInfo.environment
                .merging(["GIT_AUTHOR_NAME": "probe", "GIT_AUTHOR_EMAIL": "probe@anglesite.test",
                          "GIT_COMMITTER_NAME": "probe", "GIT_COMMITTER_EMAIL": "probe@anglesite.test"]) { _, new in new }
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw LocalContainerError.cloneFailed("git \(args.joined(separator: " ")) exited \(p.terminationStatus)")
            }
        }
        try git(["init", "-q"])
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", "initial"])
        return package
    }
}
