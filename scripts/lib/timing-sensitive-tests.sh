#!/usr/bin/env bash
# Single source of truth for the suite names moved into CI's isolated, low-concurrency
# test lane (#1344). `build-test`'s and `linux-build-test`'s full `swift test --parallel`
# runs --skip this same regex so these suites run exactly once per lane, in
# scripts/test-timing-sensitive.sh's step instead. Keep this list to suites with direct #1344 evidence or an equivalent
# self-diagnosed cross-suite-contention doc comment — see the plan at
# docs/superpowers/plans/2026-08-07-ci-isolate-timing-sensitive-tests.md for the
# inclusion criteria and the suites considered and left out.
#
# Unanchored regex substring match against `<test-target>.<test-case>/<test>` (SwiftPM's
# `swift test --filter`/`--skip`, confirmed via `swift test --help`: no tag-based
# filtering exists in this toolchain). Each name below was checked for accidental
# substring collisions against every other suite in Tests/.
#
# LoopbackMCPBridgeTests + LocalContainerSiteRuntimeReindexTests (#1656): both assert
# real wall-clock budgets (a Task.sleep-raced response timeout; an unstructured-Task
# reindex poll) and were seen missing those budgets under build-test's full-parallel
# scheduler contention — the same class of flake #1344 isolated this lane for.
#
# ProcessSupervisorShutdownTests: its `waitForExitOrTerminate` cases (via the `awaitMarker`
# helper) spawn a real `/bin/sh` fixture and poll LogCenter for a `"__STARTED__"` marker
# under a bounded 10s `ContinuousClock` deadline — the identical "subprocess-started
# marker timed out" shape #1344 already named for AuditCommandTests (also a real-
# ProcessSupervisor-subprocess wait). Reproduced deterministically (3 tests, `Expectation
# failed: await awaitMarker("__STARTED__", in: center)`) in build-test's full-parallel CI
# lane on two unrelated PRs (#1598, #1602) while passing every time locally and in
# isolation; moving it here is the same established mitigation.
#
# HMRRelayTests (#1598 CI run): `closingConnectionStopsHeartbeatAndOnMissGrowth` waits (via
# `waitUntil`) for a `ControlHeartbeat` on a 20ms ping interval to register its first miss,
# generously bounded at 15s — timed out entirely under build-test's full-parallel scheduler
# contention (`Caught error: timed out after 15.0 seconds waiting for the first miss`) while
# resolving in ~3.7s every time run locally/in isolation. Same class of flake as above:
# starved `Task` scheduling under a heavily loaded CI runner, not a real regression.
#
# LANHostScanCoordinatorTests was removed (#1810): its only isolation reason was a fixed
# sleep-then-assert wall-clock race, which migrating to `waitUntil` eliminates outright — see
# the suite's own doc comment. Unlike the suites above, it has no remaining real-I/O or
# shared-resource contention to isolate, so it no longer belongs in this lane.
#
# The other four suites #1810 named were re-checked once their sleeps were settled, and they stay.
# AuditCommandTests and MCPClientTests wait on a real subprocess, E2EServerReadinessTests does too
# and also asserts an elapsed time under 5 s, and LocalContainerSiteRuntimeReindexTests polls an
# unstructured Task under a 5 s budget. `waitUntil` removes a guessed interval, not a deadline:
# #2466 measured unrelated pure-logic tests taking 30-170 s in the full-parallel run, which is
# longer than every one of those budgets.
#
# ProcessSupervisorRunLoggingTests + ProcessSupervisorRunLoggingPortableTests (#1966, PR #1979):
# both suites' `runDetaching` daemon cases spawn a real `/bin/sh` that backgrounds a 5s
# grandchild and assert `ContinuousClock.now - start < .seconds(...)` to prove `runDetaching`
# returned without waiting for it. build-test's `build-test` job (run 34316239022, Xcode
# 26.6/Swift 6.3.3) failed both — `5.957118040999999 seconds` and `6.28011725 seconds`,
# both just over the grandchild's 5s sleep — under the full-`--parallel` run; the same
# posix_spawn/waitpid path (spawnAndWait in InProcessBackend.swift), driven directly and
# under 40-way concurrent load, returned in ~6ms every time on an unloaded machine, and the
# suites pass consistently on Xcode 27/Swift 6.4 locally. Same class of flake as
# ProcessSupervisorShutdownTests above: the detached task doing the blocking `waitpid`
# queues behind other blocking work on build-test's oversubscribed thread pool rather than
# `runDetaching` itself blocking on the daemon — moving here is the same established
# mitigation, paired with tightening the bound (still >2x an isolated run's overhead, well
# under the 5s failure signature) now that cross-suite contention is removed.
#
# DeployCommandTests (self-diagnosed, PR #1975 merge-conflict resolution session, 2026-09-13):
# `cancellationTerminatesDeploy` uses the same `waitForMarker` "subprocess started" poll shape
# as ProcessSupervisorShutdownTests/AuditCommandTests above — spawning a real `/bin/sh` fixture
# and waiting (bounded, 30s `ContinuousClock` deadline) for it to echo `__STARTED__` before the
# test cancels it and asserts the real SIGTERM took effect. Flaked under build-test's full
# `swift test --parallel` load with the identical starved-scheduler shape #1344 already named for
# the suites above; passes in milliseconds run alone or under this isolated lane.
#
# HTTPTransportTests (self-diagnosed, PR #1975 merge-conflict resolution session, 2026-09-13):
# `clientOverHTTP` (`"MCPClient.connect probes and lists tools over HTTP"`) drives a real
# `URLSession` through two round trips — `StubURLProtocol` fakes only the network layer, not the
# session's own dispatch-queue scheduling of callbacks — and was seen missing its timing under
# build-test's full-parallel run, the same class of GCD/dispatch thread-pool oversubscription
# #1344 already isolated this lane for; it passes in well under a second run alone or here.
# Anchored (`\.HTTPTransportTests/`, not a bare substring) because `ACPHTTPTransportTests` and
# `SessionfulHTTPTransportTests` both contain "HTTPTransportTests" as a substring and must stay
# in the main parallel run.
#
# SafariMCPBridgeDetectorTests (PR #2113 CI run, 2026-10-01): `reachable` drives the detector
# through a real `URLSession` whose network is faked by a dedicated `URLProtocol` stub, with a
# 10 s reachability timeout — the same shape as HTTPTransportTests above. In build-test's
# full-parallel run (run 36812640438, job 110210895235, Xcode 26.6/Swift 6.3.3) the test reported
# `.unreachable` after 33.99 s, with every neighbouring test in the same window of the log at
# 30–35 s, on a PR that changed no Swift; a re-run of the same commit passed, and the suite passes
# in milliseconds run alone. The likely cause is the one HTTPTransportTests names — the stub
# replaces only the transport, so the session's own dispatch-queue callbacks still queue behind
# the oversubscribed thread pool — inferred from that one starvation event, not shown by the log.
# `SafariMCPBridgeClientTests` shares a prefix but not this substring; it has its own entry below.
#
# SafariMCPBridgeClientTests, MCPClientHTTPEndToEndTests, AppliesEditEndToEndTests (#2466):
# all three timed out with `.timeout` in build-test's full-parallel run on PRs that changed none
# of their code. On #2446 (no Swift changes), MCPClientHTTPEndToEndTests failed after 54 s (run
# 48171983681, job 147852403865); the re-run of the same commit passed it and failed
# SafariMCPBridgeClientTests instead — 54.9 s against a 10 s `connect(timeout:)` (job
# 147969869753) — while unrelated pure-logic tests in the same window of both logs took 30–170 s.
# AppliesEditEndToEndTests failed the same way on another branch (run 48140839739, job
# 147744753155). SafariMCPBridgeClientTests has the HTTPTransportTests shape above (a real
# `URLSession` behind a `URLProtocol` stub). The two e2e suites cold-start a real `node` MCP
# sidecar under a fixed ready/connect budget. The isolated step sets ANGLESITE_PLUGIN_PATH so
# those two still run there; no other suite in this list is gated on it.
#
# GitHTTPSTransportTests (#2624): it skips its GitHub fetch when a `URLSession` request to
# github.com gets no answer in 30 s. In the full-parallel run a starved request takes that long
# with a working network (see SafariMCPBridgeDetectorTests above), so the test would skip without
# a reason and hide a libgit2 build that has no HTTPS. Listed for that risk, not after a failure.
#
# ExternalLinkProbeTests (PR #3026): `budgetBoundsAHungRun` gives a whole run a real 200 ms budget
# and expects the seventh request inside it. On the 4-core Windows runner it failed in two of four
# full-parallel runs of that PR (runs 53103910369 and 53110984803), with 6 requests; the tests
# beside it in the log took 180-250 s. That PR adds `SharedCopyTests`, which starts many real `git`
# processes and so makes the shared thread pool busier. The suite passed in every other Windows run
# of that evening. No other suite's name contains this one.
#
# SharedSiteModelTests (PR #3074): it waits at most 120 s for a first check that starts real `git`
# processes. On the Windows runner it timed out in one full-parallel run (run 53257554193), in which
# tests that start one process took 280 s and the whole run 563 s. It passes in under a second alone.
#
# SiteFileWatcherTests (PR #3072): it writes one file and expects the real FSEvents service to report
# it in 10 s. On January 2, 2027 (UTC) it missed that six times in 45 minutes in the full-parallel run,
# on five branches that don't touch the watcher and on both runners of the Mac. The passing runs just
# before took 2.6, 3.0 and 3.7 s. No other suite's name contains this one.
export TIMING_SENSITIVE_TEST_FILTER='VsockTCPProxyTests|E2EServerReadinessTests|AuditCommandTests|MCPClientTests|LoopbackMCPBridgeTests|LocalContainerSiteRuntimeReindexTests|ProcessSupervisorShutdownTests|HMRRelayTests|ProcessSupervisorRunLoggingTests|ProcessSupervisorRunLoggingPortableTests|DeployCommandTests|\.HTTPTransportTests/|SafariMCPBridgeDetectorTests|SafariMCPBridgeClientTests|MCPClientHTTPEndToEndTests|AppliesEditEndToEndTests|GitHTTPSTransportTests|ExternalLinkProbeTests|SiteFileWatcherTests|SharedSiteModelTests'
