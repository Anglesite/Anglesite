# CI Troubleshooting Runbook

`.github/workflows/ci.yml` gates every PR with ~20 jobs. This runbook lifts the
hard-won facts out of that file's inline comments — why a lane is shaped the
way it is, what a red run there usually means, and what to check first —
into one place, organized by lane. When a lane goes red, find its section
below before re-deriving the diagnosis from scratch.

For the day-to-day mechanics of running these suites locally, see
[`CONTRIBUTING.md`](../CONTRIBUTING.md) ▸ Testing and
[`docs/testing-macos-app.md`](testing-macos-app.md). This document is about
diagnosing a *red CI run*, not about how to run the suites yourself.

## How the workflow is gated

The `changes` job (first in the workflow) diffs the push/PR against its base
and sets one boolean output per path group (`swift`, `js`, `wysiwyg`,
`safariExt`, `template`, `helpBook`, `workers`). Every other job except
`reuse-lint`, `workflow-lint` and the final `ci` aggregator is conditional on one of those
outputs, so most red runs are scoped to the area you actually touched. If a
job you expected to run shows as *skipped* instead, check `changes`' own
"Detect changed paths" step output first — a path you touched may not be in
any group's match list (see the `matches` patterns in that step).

**The macOS lanes have their own, narrower groups.** `swift` is broad
(`scripts/**` included) and gates the Linux and lint lanes, which start at
once on ubuntu runners. The four macOS lanes share five runner slots with
every other PR, so they are gated on four groups that list only what those
lanes read: `swiftMac` (`ios-build`), `swiftMacApp` (`xcode27-compile`,
which adds the template that `AnglesiteAppTests` loads), `swiftMacTsan`
(`concurrency-tsan`) and `swiftMacTest` (`build-test`, which adds the
template, the attribution manifests and its own scripts). So a PR that
changes only a script no macOS job runs, or only the Flatpak manifest,
skips all four; a template-only PR runs only `build-test`. If you add a
step to a macOS job that runs a script, add that script (and anything it
sources) to the job's group: the `workflow-lint` lane runs
`scripts/check-ci-path-filters.py`, which fails when a macOS job uses a
path under `scripts/`, `container/`, `Resources/` or `.github/actions/`
that its group does not list, or when a group drops one of the inputs every
Swift build reads.

**`build-test` and `concurrency-tsan` skip app-only PRs.** A PR whose only
Swift-relevant changes are under `Sources/AnglesiteApp`,
`Tests/AnglesiteAppTests` or `Tests/AnglesiteIntentsTests` does not run
those two jobs (the `app_only` list in the `changes` job), so `build-test`
shows as *skipped* on it. No other target depends on those three, and
`xcode27-compile`, which still runs, builds them, runs both test targets and
does the DocC check of `AnglesiteAppCore`. `ios-build` runs too.

**`xcode27-compile` skips every other PR.** `build-test` builds the same
targets, runs the same tests and does the same DocC check, so the two jobs
never run side by side, except when `ci.yml` itself changes. Until 2026-12-30
they did, and the second one used about 5 minutes of the self-hosted Mac for
each PR. This is safe only while `build-test` does all that `xcode27-compile`
does, so add a new step to both jobs. `scripts/check-ci-path-filters.py` fails
when `xcode27-compile` uses a script that `build-test` does not. It can't see a
step that uses no script.

The `ci` job at the end is the single required-status-check. It passes only
when `changes` succeeded and every other job in its `needs` list either
succeeded or was skipped; its step prints each job that did not. If GitHub
shows "CI" red but every individual lane looks green, re-read `ci`'s own
step — it's telling you `changes` didn't succeed (which would otherwise
silently skip everything downstream).

A *cancelled* lane fails the check, because the lane never ran to the end on
this commit. Open the lane before deciding what to do:

- **It never started** (no runner assigned, no step output). It waited for a
  macOS runner until GitHub gave up on it — the org's plan allows five
  concurrent macOS jobs (#1865). Nothing is wrong with the change:
  `gh run rerun <run-id> --failed` runs it again once the run has finished.
- **It started and was cut off.** Read its log first. A lane stopped at its
  `timeout-minutes` may be a real hang caused by the change, and re-running
  will not clear that.

Two results still pass: a *skipped* lane, since `changes` skips lanes on
purpose, and a cancelled `linux-flatpak-build`, which is non-blocking by
design.

**A red `ci` on a commit you have since pushed over is expected.** A new push
to a PR cancels the previous run, `ci` still runs on it, and it reports the
cancelled lanes. Only the check on the PR's current head counts toward
merging.

## macOS toolchain selection, across every macOS lane

Every macOS job (`build-test`, `xcode27-compile`, `ios-build`,
`concurrency-tsan` — deliberately only four per Swift PR, see
[#1865](https://github.com/Anglesite/Anglesite/issues/1865)) picks
"newest installed Xcode" itself rather than relying on the runner's default,
via a `ls -d /Applications/Xcode*.app | sort -V | tail -1` + `xcode-select -s`
step. The step fails with "No Xcode 27 on this runner" when the newest one is
older than 27, because the package needs Swift 6.4 and the macOS 27 SDK to
compile ([#128](https://github.com/Anglesite/Anglesite/issues/128)). If a lane
fails at that step, or immediately after it with a dyld/"Library not loaded"
error, look at what changed on the runner image (a new Xcode version may need
excluding there): the fix is almost never in this repo's Swift code.

**Hosted runs use GitHub's `xcode-27` image**, for all four lanes and for
`dependabot-attributions.yml`. It has Xcode 27 on a macOS 27 host. Both are
necessary: a test bundle built for macOS 27 cannot be loaded on an older
macOS. The `macos-26` image has neither.

**The exception is the nightly CodeQL scan of the Swift code**
(`codeql.yml`), which stays on `macos-26` with Xcode 26.
[CodeQL supports neither Swift 6.4 nor Xcode 27](https://github.blog/changelog/2026-10-19-codeql-changes-for-macos-27-xcode-27-and-swift-6-4/).
So the job scans only the targets that Xcode 26 can compile, without the
FoundationModels code. If it fails on code that every other lane accepts, that
code uses something newer than Swift 6.3 or the macOS 26 SDK outside a
`canImport` gate: leave its target out in that job, or gate it.

## `build-test` — main macOS build/test

**What it runs:** checks out the sibling `anglesite-skills` plugin (pinned to
a specific tag — see `ref: v1.22.0` in the job), installs its deps, verifies
the `container-image.json`, `website-template.json` and `emdash-site.json`
attributions manifests, builds the package in debug, runs the full `swift test --parallel`
(skipping the timing-sensitive filter), then runs the timing-sensitive
suites in their own isolated `swift test` process (see below), checks for
leaked test `UserDefaults` suites, builds the DocC documentation for the
library targets (see below), and — only on `main` — saves the SwiftPM
`.build` cache. Last, except on pull requests, it builds the package in
release (see "Release build" below). The timing-sensitive and DocC steps were
separate macOS jobs until [#1865](https://github.com/Anglesite/Anglesite/issues/1865):
each rebuilt the same package for minutes to run seconds of checks, and each
queued up to an hour for one of the org's five concurrent macOS runner
slots. As steps here they reuse this job's warm build. A red in one of them
is reported under `build-test`, so read the step name in the job summary
before assuming the main `Test` step failed.

**macOS job budget:** a Swift PR fans out to three macOS jobs
(`build-test`, `concurrency-tsan`, `ios-build`), or to two when it changes
only the app (`xcode27-compile`, `ios-build`), on purpose. The org's plan allows five concurrent macOS jobs in total, so any
new macOS *job* — even a 12-second script — costs every other open PR an
hour of runner queue. Add a new Swift check as a step in the lane that
already has the build it needs (this one for SwiftPM, `ios-build` for the
Xcode project), never as a new job.

**What a red usually means, and what to check first:**

- **Fails at "Check container-image attributions manifest", "Check
  website-template attributions manifest" or "Check emdash-site attributions
  manifest":** you added/removed/upgraded an npm dependency in the sidecar's
  `node_modules`, `Resources/Template/` or the EmDash overlay
  (`Resources/Template/emdash/package-lock.json`, #2088) without regenerating
  the committed manifest. Run `scripts/generate-attributions.sh` (or
  `scripts/generate-npm-attributions.mjs` against the same input) locally and
  commit the diff. The container-image manifest comes from a separate
  Linux-targeted install of the sidecar (linux arm64 + x64, via
  `scripts/generate-container-attributions.sh`), so it matches what the images
  ship and regenerates the same on any host. The website-template and
  emdash-site manifests are arm64-only (`npm ci` pulls `@esbuild/darwin-arm64`
  and friends), which is why these checks live here (macOS arm64) and not in the
  Linux `template-worker` lane; on another platform,
  `npm ci --os=darwin --cpu=arm64` installs the same tree.
- **Fails at "Check app-binary attributions manifest":** same idea, but for
  the full macOS app's Swift Package dependency graph. On a PR the step is
  *skipped* unless the PR changes the Swift packages, the manifest or what
  generates it (`swiftPackages` in the `changes` job). This step restores
  `Package.resolved` from git and re-resolves rather than deleting the lock
  file — deleting it would let SwiftPM pick whatever is newest upstream at
  CI-run time, which drifts independently of any change in this repo
  (confirmed: an unrelated upstream `swift-service-lifecycle` bump broke this
  exact check on `main` with no local diff, 2026-08-18). If you see this red
  with no attribution-relevant change of your own, suspect upstream drift in
  a pinned dependency before your PR.
- **Fails at "Test" with a compile error you can't find in the log:** the
  "Surface Swift errors" step re-derives it from `$RUNNER_TEMP/swift-test.log`
  via `scripts/annotate-swift-log.sh` — a test-target compile error can
  scroll ~95s of Swift-6-language-mode warnings past it and leave only a bare
  `error: fatalError` sentinel at the tail otherwise (misdiagnosed as a
  toolchain crash four times before this annotation step existed — see
  [#1335](https://github.com/Anglesite/Anglesite/issues/1335)). Check the job
  summary/annotations, not just the raw log tail. `linux-build-test` has the
  same steps (see its paragraph below).
- **Fails at "Test" with a failing test:** the same step annotates each issue
  that Swift Testing records (`✘ Test "…" recorded an issue at File.swift:L:C: …`,
  or `✘ Test name() …` for a test with no display name) on its source line,
  and lists them in the job summary above the log tail (#2405). Swift Testing
  prints a bare file name, so the annotation has no file location when two
  files in the repo share that name.
- **Fails at "Test" with "test program … runs longer than 600 seconds;
  stopping it":** a test never ended. `scripts/swift-test.sh` then stops that
  target's test program (`ANGLESITE_TEST_PROGRAM_LIMIT_SECONDS`) and prints
  where each of its threads waited, if `sample` can read the program, and the
  programs that it had started, which are stopped too. To find
  the test, look for tests with "started" and no "passed" *after* that message
  too: `swift test` writes its output in blocks of 64 KB, so the newest lines
  come only when the program has ended. For the same reason the last line
  before a stop is not the last test that ran. A test that waits with `await`
  holds no thread, and only the list of tests shows it. `xcode27-compile` has
  the same limit, and the nightly has 3600 seconds.
- **Fails at "Check no test UserDefaults suites leaked":** a test used a
  hand-rolled `UserDefaults(suiteName:)` instead of `AnglesiteTestSupport`'s
  `TemporaryUserDefaults` and left a plist behind, or a test process of this
  job crashed before its clean-up. Suites that an earlier job left in the
  scratch folder on the self-hosted Mac are not the cause: the step "Delete
  test UserDefaults suites left by an earlier job" deletes them before the
  tests. It does not touch `~/Library/Preferences`; a
  `test-anglesite-*.plist` there stays until someone deletes it in the
  runner's account. See `CONTRIBUTING.md` ▸ Testing and
  [#1727](https://github.com/Anglesite/Anglesite/issues/1727).
- **Fails at "Delete test UserDefaults suites left by an earlier job":** a
  leftover `test-anglesite-*` folder holds a file that the tests did not
  write, so the step kept the folder. Each later job on that runner that
  checks for leaks (`build-test`, `xcode27-compile`, `concurrency-tsan`)
  fails here until someone deletes the folder. The log names the folder and
  lists its contents. Look at the unexpected file, then delete the folder in
  the runner's account.
- **Fails at "Test" with suites named in the timing-sensitive filter still
  showing up:** they shouldn't run here at all — see the timing-sensitive step
  below; if one of them still executed in this lane, the skip filter and the
  lane's suite list have drifted apart.

**The test for an abandoned model stream runs fewer rounds here.** "abandoning
a generate stream mid-generation drains without trapping"
([#201](https://github.com/Anglesite/Anglesite/issues/201)) waits for the
on-device model in each round. Its ten rounds took 3 of the 4 minutes of the
"Test" step, and the step holds the machine-wide test lock. CI sets
`ANGLESITE_STREAM_ABANDON_ROUNDS` to 2, or to 10 when the change is in
`FoundationModelAssistant`, `TextStreamRelay` or the test itself (`modelStream`
in the `changes` job). The nightly and a local run do ten. So if the nightly
crashes in this test and `build-test` did not, the crash can come from any change
since the last green nightly.

## `xcode27-compile` — app and intents tests (Swift 6.4, Xcode 27)

**What it runs:** builds every target with Xcode 27 (`swift build
--build-tests`), runs `AnglesiteAppTests` and `AnglesiteIntentsTests`, then
does the DocC check of `AnglesiteAppCore` (see "DocC build" below).
The lane is required, but it runs only for a PR that changes only the app.
`build-test` is skipped for that PR and does all of this for every other one
(see "How the workflow is gated").

Until [#1822](https://github.com/Anglesite/Anglesite/issues/1822) the lane
only compiled, because GitHub's `xcode-27` preview image had a macOS 26 host
and a test bundle built for macOS 27 can't be loaded there. The image is now
generally available on a macOS 27 host. The job id still says `compile`
because the `SELFHOSTED_MAC_JOBS` repository variable names it.

**What a red usually means:**

- **"Build all targets including tests":** a compile error in any target of
  the package.
- **"Test (AnglesiteAppTests, AnglesiteIntentsTests)":** a failing test, or
  "No tests ran" when a target was renamed and the step's list was not. To
  reproduce: `scripts/swift-test.sh --filter '^AnglesiteAppTests\.'` on a Mac
  with Xcode 27.
- **"Select latest available Xcode" with "No Xcode 27 on this runner":** the
  runner's newest Xcode is too old. That is the runner, not the code.

## Timing-sensitive suites — `build-test`'s isolated-process step

*Was the separate `timing-sensitive-tests` job until #1865.*

**What it runs:** `scripts/test-timing-sensitive.sh`, which runs (via
`scripts/lib/timing-sensitive-tests.sh`'s `TIMING_SENSITIVE_TEST_FILTER`) a
named subset of suites that assert real wall-clock budgets — real sockets,
real subprocess spawns, `ContinuousClock` deadlines — in their own
low-concurrency `swift test` invocation, isolated from `build-test`'s
~4,700-test `--parallel` run. `build-test`'s main `Test` step explicitly
`--skip`s this same filter, so each suite runs exactly once, in the "Test
(timing-sensitive suites, isolated process)" step that follows it. That step
sets `ANGLESITE_PLUGIN_PATH` (#2466), so the sidecar e2e suites in the filter
(`MCPClientHTTPEndToEndTests`, `AppliesEditEndToEndTests`) run there instead of
skipping; no other suite in the filter is gated on it.

**Why this step exists:** `build-test`'s shared GCD/dispatch thread pool gets
oversubscribed badly enough under full parallel load that these suites miss
their own real-I/O deadlines — a scheduling artifact, not a code defect. PR
[#1289](https://github.com/Anglesite/Anglesite/issues/1289) saw `build-test`
fail 7/7 times on an unmodified commit, rotating through different timed-out
suites with no code change between retries. See
[#1344](https://github.com/Anglesite/Anglesite/issues/1344) for the full
writeup and inclusion criteria for which suites belong in the filter.

**What a red usually means, and what to check first:** a suite timing out
in this step (a low-concurrency process with nothing else running on the
runner) is much more likely to be a *real* regression than the same suite
flaking under the main `Test` step's full parallel load — don't reflexively
blame scheduler contention for a failure that shows up here. If a *new* suite you added is
flaky specifically under `build-test`'s parallel run but stable alone or
here, it's a candidate to add to `scripts/lib/timing-sensitive-tests.sh`
(each entry there documents its own evidence — follow that pattern). Same
"Surface Swift errors" annotation step and same
`check-test-userdefaults-leak.sh` belt-and-suspenders check as `build-test` —
see that section above for both.

## `concurrency-tsan` — ThreadSanitizer suites

**What it runs:** `scripts/test-concurrency-tsan.sh`, `--sanitize thread`
against a fixed suite filter (`TurnRelay|TextStreamRelay|ProcessSupervisor|
DomainConfigStore`) — deliberately scoped, not "every concurrency suite", to
keep the run fast and avoid sanitizing the model-gated FoundationModels
tests.

**Why this lane exists:** the relay suites' `concurrentDeliver*` tests
exercise a producer/consumer race only *probabilistically* under a normal
Debug build — a regression (dropped lock, torn read, wrong terminal-event
ordering) can slip through plain CI by timing luck. TSan flags data races
deterministically regardless of timing. `ProcessSupervisor`/
`InProcessBackend` joined per
[#856](https://github.com/Anglesite/Anglesite/issues/856) (a `swift test
--parallel` run crashed signal 6 inside a concurrently-mutated Dictionary,
did not reproduce on rerun, and passed a manual actor-isolation audit —
this lane exists to catch it deterministically if it's real).
`DomainConfigStore` joined per
[#1255](https://github.com/Anglesite/Anglesite/issues/1255), though note
that one is a **file-on-disk** lost-update race, not an in-process memory
race TSan actually instruments — running it here just perturbs scheduling,
which can help surface the interleaving its concurrent-producers test
relies on, but is not sanitizer-guaranteed the way the relay suites are.

**What a red usually means:** treat a TSan failure here as a real data race
until proven otherwise — that's the whole point of the lane. Read the race
report's two stack traces; the "same class as #203/#856" precedent above is
a starting hypothesis, not a default verdict. If you're adding a new suite
here, keep the `--filter` scoped the way the job comment describes: a bare
`Relay` pattern would also match `AnglesiteP2PTests`/`HMRRelayTests`, whose
20ms timing windows balloon 5-15x under the sanitizer and are intentionally
excluded.

## `linux-flatpak-build` — Flatpak manifest + AnglesiteLinux (non-required)

**What it runs:** builds `packaging/flatpak/io.dwk.anglesite.linux.yml` for
real inside a GNOME-SDK Flatpak sandbox and runs `AnglesiteShellCoreTests`
inside the build shell via `flatpak-builder --build-shell`. Since #1968 that
suite (the `ShellModel` lifecycle + engine-candidate tests) lives on the
GTK-free `AnglesiteShellCore` library and *also* runs in `linux-build-test`
on every Swift PR; what only this lane covers is that the GTK/WebKitGTK
executable still builds. `AnglesiteCoreTests` is out of scope, tracked in
[#1284](https://github.com/Anglesite/Anglesite/issues/1284).

**Why this lane is `continue-on-error: true`:** `adwaita-swift` is pinned to
a revision in `Package.swift`, but *its own* dependencies (Meta and friends)
are branch-based and float — SwiftPM rejects a root-level revision pin of a
dependency another package requires by branch ("required using two different
revision-based requirements"), so those transitive deps cannot be frozen
from this repo. An upstream push to their `main` can break this lane with
**no change here**. This has happened twice:
[#1385](https://github.com/Anglesite/Anglesite/issues/1385) (Meta's `main`
dropped `WidgetData.stateManager`, then restored it days later) and
[#1760](https://github.com/Anglesite/Anglesite/issues/1760) (Meta's `main`
switched to Swift 6 language mode, breaking every pre-Swift-6
`adwaita-swift` revision until it followed an hour later). Because upstream
drift can wedge this lane red with zero relevant diff, it must not block
unrelated PRs — `AnglesiteLinux` also stays behind the
`ANGLESITE_LINUX_SHELL=1` opt-in gate regardless, so a red run here never
affects what ships.

**What a red usually means, and what to check first:**

1. **Check whether the failure is inside `.build/checkouts`** (a Swift
   compile error attributed to `adwaita-swift`'s or a transitive
   dependency's own source, not this repo's) **before suspecting your own
   change.** That's the upstream-drift pattern above, not a regression in
   this PR.
2. **The fix is bumping the `adwaita-swift` pin** in `Package.swift` (under
   the `ANGLESITE_LINUX_SHELL == "1"` block) to the first commit that
   compiles against the transitive dependency's new `main` — the pin
   comment documents the exact commits from both past incidents as a
   worked example of how to read the error and find the fix commit.
3. A cached Flatpak runtime (`~/.local/share/flatpak`, keyed on the manifest
   file) can keep a stale run green even while fresh runs fail — don't
   trust a lone green run to mean upstream has stabilized; see
   [#1762](https://github.com/Anglesite/Anglesite/issues/1762) (a proposed
   scheduled canary for this exact lane, so upstream drift surfaces on its
   own tracking issue instead of on someone's unrelated PR — check whether
   that canary exists yet before manually re-diagnosing from scratch).
4. If the failure is a `flatpak install`/remote error instead, check whether
   `org.freedesktop.Sdk.Extension.swift6` has published a new branch on
   Flathub — the branch is pinned explicitly (`//25.08`) because an
   ambiguous multi-branch match fails `--noninteractive` installs outright.

## `ios-build` — Xcode project lane: project.yml sync, AnglesiteMobile, AppIntents schema

**What it runs:** installs the pinned XcodeGen, runs
`scripts/check-xcodeproj-sync.sh` (which itself runs `xcodegen generate`
and then the drift assertion — see below), builds `xcodebuild … -scheme
AnglesiteMobile -destination 'generic/platform=iOS Simulator' build`, and
finally the AppIntents schema validation (see below). The
sync check and the AppIntents check were the separate `xcodeproj-sync` and
`appintents-schema` jobs until #1865 — 12-second scripts that each queued
up to 100 minutes for a macOS runner. This is the one lane that needs the
generated `Anglesite.xcodeproj`, so everything project-shaped lives here.
There is no SwiftPM `.build` cache: `xcodebuild` builds packages under
DerivedData, so the cache this lane once declared never saved anything.

**Where the packages go:** both builds get their Swift packages in
`$RUNNER_TEMP/xcode-packages`, not in DerivedData. The self-hosted Mac keeps
DerivedData from job to job. On 2026-12-27 a job was cancelled while Xcode
unpacked the packages there, and a part of `WebRTC.xcframework` stayed missing.
Xcode did not get it again, so each later job on that runner failed with
"Cannot open file handle for file at path: …/SourcePackages/artifacts/…".

The runner empties `$RUNNER_TEMP` for each job. On the self-hosted Mac, a job
that passes moves the packages to `xcode-packages` beside the checkout, and the
next job on that runner moves them back. A job that is cancelled or fails keeps
nothing, so the job after it gets all packages again and compiles them again.
That job is about 1.5 minutes slower, and this is not a fault. To make a runner
start with new packages by hand, delete that `xcode-packages` folder while no
job runs on it.

**Why the AnglesiteMobile build exists:** no other lane ever compiles an iOS app target —
the sync check only verifies source-file membership in the generated
project (explicitly not a full `xcodebuild`), and every other
`xcodebuild`-based lane builds only the macOS `Anglesite`/`AnglesiteIntents`
schemes. This closes that gap: an iOS-incompatible change to
`AnglesiteCore`/`AnglesiteBridge`/`AnglesiteIOS`/`AnglesiteMobileCore` (the
modules this target links) now fails CI instead of surfacing only on a
contributor's local build. See [#864](https://github.com/Anglesite/Anglesite/issues/864) and
[#886](https://github.com/Anglesite/Anglesite/pull/886).

**Where the iOS app's tests run:** not here. `AnglesiteMobileCoreTests`
(#1968 — the shell's `SiteShellModel`, `ComposerLoader`, and the composer's
presentation helpers, all UIKit-free) is a plain SwiftPM test target, so
`build-test`'s `swift test` runs it on the macOS host on every Swift PR.
This lane's contribution to that coverage is compiling
`AnglesiteMobileCore` for the iOS SDK.

**What a red usually means:** almost always a genuine iOS-incompatible
change in a module `AnglesiteMobile` links — check the build log for the
first `error:` the way you would for `build-test`. If it fails at
"Install XcodeGen (pinned)" with a checksum mismatch, the pinned
`XCODEGEN_VERSION`/`XCODEGEN_SHA256` pair (kept in sync with
`MIN_XCODEGEN` in `scripts/check-xcodeproj-sync.sh`) needs updating in both
places, not just here.

## DocC build — `build-test`'s documentation step

*Was the separate `docs-docc` job until #1865; it built the package cold for
~7 minutes to spend ~20 seconds extracting symbol graphs. As a step in
`build-test` it reuses the warm debug build.*

**What it runs:** `swift package generate-documentation --warnings-as-errors`
against an explicit, deliberate target list (not "every target") via the
SwiftPM library targets directly — no `xcodegen`/`xcodebuild` involved.
`AnglesiteAppCore` has a step in `xcode27-compile` too, because `build-test`
is skipped for a PR that changes only the app.

**Why an explicit target list:** a target-less run
sweeps in dependency packages this repo doesn't own (e.g. MarkdownEngine's
own doc comments) and `AnglesiteLANHost` fails symbol-graph extraction with
an unrelated tooling issue.

**What a red usually means:** a broken DocC symbol link or malformed
doc-comment markup in a public API you touched — see
[`docs/comment-style-guide.md`](comment-style-guide.md) for the conventions
this lane enforces via `--warnings-as-errors`. If the
step fails on a target you didn't touch, check whether a dependency version
bump changed that target's exported symbol surface.

## Project sync check — `ios-build`'s first step

*Was the separate `xcodeproj-sync` job (the last one on macos-15, #1795)
until #1865.*

**What it runs:** `scripts/check-xcodeproj-sync.sh` regenerates the Xcode
project via pinned XcodeGen and asserts every app target still compiles the
full tree under its `Sources/` root — needs only `xcodegen` + `python3`, and
the regenerated project is what the AnglesiteMobile build step then builds.

**Why this step exists:** `Anglesite.xcodeproj` is gitignored and
regenerated from `project.yml` — a stale or drifted spec never trips `swift
build` (which doesn't use the `.xcodeproj` at all), it only bites a
contributor running `xcodebuild` locally with "cannot find … in scope"
errors. See [#123](https://github.com/Anglesite/Anglesite/issues/123).

**What a red usually means:** you added/removed/renamed a file under
`Sources/AnglesiteApp` (or a related target) without a matching
`project.yml` change, or hand-edited `Anglesite.xcodeproj` directly (never
do this — edit `project.yml` and regenerate). Run
`scripts/check-xcodeproj-sync.sh` locally to reproduce. If it fails at
"Install XcodeGen (pinned)", see the `ios-build` note above about keeping
`XCODEGEN_VERSION`/`XCODEGEN_SHA256` in sync with `MIN_XCODEGEN`.

## `localization-catalog` — String Catalog checks (ubuntu-latest)

**What it runs:** `scripts/check-localization-catalog.sh`, its fixture tests
in `scripts/check-localization-catalog.test.sh`, and
`scripts/check-xcstrings-newline.sh`. The first one reads the user-facing texts
in the code (`Text`/`Button`/`.help`/`String(localized:)` and similar call
sites) and:

- lints them for owner vocabulary
  ([#1963](https://github.com/Anglesite/Anglesite/issues/1963)),
- flags an error property that gets a bare string,
- checks that no catalog of the repo has a key two times, and
- on a pull request, runs `scripts/check-catalog-edits.py`, which compares the
  `Localizable.xcstrings` files with the base branch.

It needs no Xcode, so it runs on `ubuntu-latest`. It doesn't type-check call
sites, so a clean run here is necessary, not sufficient.

**"changes more than translations":** the pull request adds, removes or moves
texts in a String Catalog. Nobody does that by hand
(`CONTRIBUTING.md` ▸ "Leave the String Catalogs alone"): merge `main`, then put
the files back with the command in the message. An Xcode build is the usual
cause. A text that isn't in the catalog yet is not an error, and the app shows
it as it is in the code.

**Other reds:** two changes added the same key and git merged both (keep one),
or an interactive Xcode save stripped the catalog's trailing newline
(`scripts/check-xcstrings-newline.sh`, see
[#970](https://github.com/Anglesite/Anglesite/issues/970)).

**"text(s) use git/npm/wrangler/MCP/file-layout vocabulary":** a text names git, commits, pushes, branches, SHAs, packfiles/bundles, npm, semver,
`package.json`, wrangler, MCP, "dev server", Astro, a `.git`/`.json`/`.toml`
file, `Source/`/`Config/`, or an exit code — vocabulary decision D1
([`docs/specs/2026-09-08-product-direction-review-decisions.md`](specs/2026-09-08-product-direction-review-decisions.md))
keeps off the owner-facing surface. Rewrite the string in terms of what
happened to the owner's *site* and keep the technical reason under a
"Details" disclosure (`FailureDetailsView`) or route it to the Debug pane
via `LogCenter`. `DebugPaneView*.swift` is exempt automatically; a genuinely developer-only string elsewhere (the
Advanced settings' MCP ports, say) goes in
`scripts/lib/owner-vocabulary-allowlist.txt` with a comment saying why. A
`warning:` about stale allowlist entries never fails the lane — prune them
when you see it. Nor does a `warning:` about a catalog key with such a word that
the script can't find in the code: rewrite that text in the code.

## `test-userdefaults-suite-lint` — no direct `UserDefaults(suiteName:)` literals (ubuntu-latest)

**What it runs:** `scripts/check-test-userdefaults-suite-literal.sh`, a
static grep over `Tests/*.swift` — no Xcode/xcodegen needed.

**Why this lane exists:** catches the
[#1727](https://github.com/Anglesite/Anglesite/issues/1727) bypass **at
review time**, before any test even runs. The separate
`check-test-userdefaults-leak.sh` step in `build-test` (after both of its
test steps) and `concurrency-tsan` catches the *leak itself*,
after the fact, from a process that already ran — see
[#1745](https://github.com/Anglesite/Anglesite/issues/1745). The two checks
are deliberately redundant (static lint + runtime leak detection).

**What a red usually means:** a test uses `UserDefaults(suiteName: "...")`
directly instead of `AnglesiteTestSupport`'s `TemporaryUserDefaults` /
`withTemporaryUserDefaults`. Fix at the source — see `CONTRIBUTING.md` ▸
Testing.

**Also in this lane:** `scripts/check-owner-error-text.sh` and its fixture
test ([#2292](https://github.com/Anglesite/Anglesite/issues/2292)). It fails on
any `localizedDescription` in `Sources/AnglesiteApp`. (It began as a per-file
ratchet; #2292 cleared the baseline, so it is now a plain ban.) It matches only
the word `localizedDescription`, so `"\(error)"` or `String(describing: error)`
in owner text gets past it: green is not proof that no raw error reaches the
owner. A red names each line. Fix it one of these ways:

- Owner text: write the message with
  `OwnerFacingCopy.failure(_:safe:next:error:)` and show the error with
  `FailureDetailsView` or `FailureNote`.
- A Debug-pane (`LogCenter`) line: use `OwnerPhrasing.technicalDetail(for:)`.
- An `os.Logger` line or a comparison that must keep `localizedDescription`:
  add the marker `owner-error-text: not shown` on the same line.

## AppIntents schema conformance — `ios-build`'s last step

*Was the separate `appintents-schema` job until #1865.*

**What it runs:** builds only the `AnglesiteIntents` target via `xcodebuild`
(never `swift build`/`swift test`, since the AppIntents metadata processor
only runs during an actual Xcode *build* phase), which runs
`appintentsmetadataprocessor --validate-assistant-intents`.

**Why this step exists:** an `AppSchema` conformance regression (e.g.
`SiteEntity` dropping a required `.wordProcessor.document` property) passes
every SwiftPM lane and would otherwise surface only on a contributor's
local `xcodebuild`.

**What a red usually means:** a genuine required-property regression in an
`AppSchemaEntity` conformance — the validator's own error message
("Missing required property … from AppSchemaEntity …") names the exact gap.
If it fails at "Install XcodeGen (pinned)" or the Xcode-selection step, see
the shared notes above (toolchain selection, XcodeGen pin sync).

## `reuse-lint` — REUSE licensing lint (ubuntu-latest)

**What it runs:** `pipx run --spec reuse[charset-normalizer]==6.2.0 reuse
lint` against the whole tree — **not** gated on the `changes` path filter,
since REUSE compliance is a whole-tree property and the lint costs only
seconds.

**What a red usually means:** a new file lacks licensing coverage under
`REUSE.toml`'s `path = "**"` default annotation, or you vendored
third-party code without adding its license text to `LICENSES/` and its own
`[[annotations]]` block. See `CONTRIBUTING.md` ▸ License for the vendoring
recipe (`reuse download <SPDX-ID>`) and why `REUSE.toml`'s `precedence =
"override"` matters for vendored files specifically. If `REUSE.toml` is
absent entirely, this lane skips gracefully with a `::warning::` — that's
expected only until [#1467](https://github.com/Anglesite/Anglesite/issues/1467)
lands; if you see the skip warning after that PR merged, something removed
`REUSE.toml`.

## `workflow-lint` — no `pull_request_target` / `workflow_run` (ubuntu-latest)

**What it runs:** `scripts/check-workflow-triggers.sh` over every `*.yml` /
`*.yaml` under `.github/workflows/` and `.github/actions/`, then its own test,
`scripts/check-workflow-triggers.test.sh`. Not gated on the `changes` path
filter: a new workflow file matches no path group, so a gated lane would skip
the very PR that adds one
([#2363](https://github.com/Anglesite/Anglesite/issues/2363)).

**What a red usually means:** a file uses the `pull_request_target` trigger,
uses the `workflow_run` trigger, or reads `github.event.workflow_run.head_*` /
`workflow_run.pull_requests` (dot or bracket notation). All of these can run
fork-controlled code or artifacts with this repo's secrets
([GitHub Security Lab: "pwn requests"](https://securitylab.github.com/resources/github-actions-preventing-pwn-requests/)).
Switch to plain `pull_request`. If the workflow truly needs the trigger and
never runs the pull request's code or artifacts, add
`# workflow-trigger-check: allow <pull_request_target|workflow_run> -- <reason>`
to the file and get it reviewed. The check ignores full-line comments only: a
trailing `# … pull_request_target` comment on a code line also fails, so move
that comment to its own line. A red in the test step means the check script
itself changed behaviour.

## The JS/Node lanes (`wysiwyg-engine`, `safari-extension`, `import-engine`, `css-properties`, `template-worker`, `workers-tests`, `help-book-links`)

These are the straightforward `ubuntu-latest` lanes: `npm ci` +
lint/typecheck/test (plus Playwright e2e for `wysiwyg-engine`, and
`build`/`check:packs`/`build:packs` for `template-worker`). They have no
special CI-only behavior beyond the standard `npm run lint && npm run
typecheck && npm test` cycle described in `CONTRIBUTING.md` ▸ Development
setup — a red run here reproduces locally in the corresponding directory
(`JS/wysiwyg-engine`, `JS/safari-extension`, `JS/import-engine`,
`Resources/Template`, `Workers/<project>`). `template-worker`'s last step,
`scripts/check-emdash-overlay.sh`, builds an EmDash site from the overlay
and then boots it on workerd with a local D1
(`scripts/check-emdash-gate-runtime.mjs`, #2089) to prove `anglesite-gate`
cancels a publish; a red there prints the preview server's log under
`--- astro preview log ---`, and reproduces with
`scripts/check-emdash-overlay.sh /tmp/emdash-site` (keep the work dir, then
re-run only the boot with
`node scripts/check-emdash-gate-runtime.mjs /tmp/emdash-site/Source`). `help-book-links` builds
the Help Book's industry pages from their data, tests them, and checks each link
(`scripts/check-help-links.sh`, bash and `python3` only). It is kept as its own
lane so a Help Book-only change doesn't pay for a full npm
install/lint/typecheck/test cycle just to reach it. `css-properties` has only a
test and a check that `Resources/CSSProperties/properties.json` is what
`JS/css-properties` makes: when the check is red, run `npm run generate` there
and commit the file.

These lanes also report test coverage (#2523), the same way `linux-build-test`
reports Swift coverage (#2282): each vitest run passes `--coverage`, and the
`.github/actions/js-coverage` step adds a per-directory table
(`scripts/js-coverage-report.sh`) to the job summary and uploads the lcov as a
`js-coverage-*` or `workers-coverage-*` artifact. It is report only; no
threshold fails a lane. The packages use `@vitest/coverage-v8`, configured in
each `vitest.config.ts`, so `npm test -- --coverage` reproduces the numbers
locally. The template's worker suite is the exception: it runs on workerd,
where v8 coverage does not work, so `template-worker` installs
`@vitest/coverage-istanbul` with `--no-save` (the template's `package.json`
ships into every new site) and passes the coverage options on the command
line, with the report written to `$RUNNER_TEMP` so nothing lands inside the
template (`scaffold.sh` also skips any `coverage/` folder). `anglesite-gate` has no coverage: its tests run the plugin as a bundle
built outside vitest, so neither provider can see its source. If the
coverage step itself goes red with "no lcov file", the test step before it
ran without `--coverage` or the package's `coverage.reporter` lost `lcov`.

`older-sites` checks that the app can update a site made with an older
template (#2642). `linux-build-test` makes such sites, plain and EmDash,
(`scripts/check-older-sites.sh make`) and opens them with the app's own code
(`OlderSitesUpdateTests`), and `older-sites` then installs and builds them. A
red there usually means that a template change needs something in a site's own
files, which the app doesn't change: `tsconfig.json`, the npm scripts, a page
or a root config file. Make that change at site open (`ExistingSiteMigration`,
or `StaticSiteWorker` for what the Worker code needs). An EmDash site has the
opposite case too: the app replaces its article pages but not its layouts, so
such a page must also work with an older layout (#2768). To reproduce it, run
`make`, the test with `ANGLESITE_OLDER_SITES` set to the folder, and `build`.

The `template` job and `older-sites` also run `scripts/check-static-worker.sh`
on the built site. It puts the config that the app writes for a static site
(`Tests/AnglesiteCorePortableTests/Fixtures/StaticSite/`) into the site, as a
publish does, bundles the Worker with the site's `cf` and compares the files
that the app's own `cf` would upload with `dist/`. It uploads nothing. A red there means that a publish
would fail or send other files than the pre-deploy check scanned: look at the
template's `cf` and `@cloudflare/vite-plugin` versions first.

`linux-build-test` (portable SwiftPM targets, `swift:6.3.3-noble`
container) is the Linux counterpart to `build-test`, but only compiles and
tests the subset of targets that are Darwin-independent so far
(`AnglesiteSiteModel`, `AnglesiteQuickLookSupport`, `AnglesiteCore`,
`AnglesiteBridgeCore`, and the Linux and Windows shells' `AnglesiteShellCore`
as of this writing — the portable set expands as more of the cross-platform
port lands). Its `swift test` is what runs `AnglesiteShellCoreTests`
(`ShellModel`'s site-lifecycle suite, #1968) on every Swift PR; the
GTK/WebKitGTK adapter code in the `AnglesiteLinux` executable itself is still
only built by the non-required Flatpak lane. A red here is either a
genuine cross-platform-purity regression, or a change that needs the
target's Linux compatibility explicitly extended in `Package.swift`.

Like `build-test`, this lane runs its tests in two `swift test` processes:
the main `Test` step skips `TIMING_SENSITIVE_TEST_FILTER`
(`scripts/lib/timing-sensitive-tests.sh`), and
`Test (timing-sensitive suites, isolated process)` runs
`scripts/test-timing-sensitive.sh` with only those suites, away from the
parallel load. On Linux only the portable suites in that list exist (for
example `ProcessSupervisorRunLoggingPortableTests`); the Darwin-only names
match nothing. A red in the isolated step is a real failure of a suite with
a wall-clock bound, not cross-suite contention: reproduce it with
`scripts/test-timing-sensitive.sh` in the `swift:6.3.3-noble` container.
Both Linux test steps also tee their output and, on failure, run
`scripts/annotate-swift-log.sh` (#2394), as `build-test` does: a test-target
compile error shows as an annotation with a repo-relative path, and the job
summary has the error digest. A failing *test* is annotated on its source
line too, and listed in the summary above the log tail (#2405; see the
`build-test` "failing test" bullet above).

## `windows-build-test` — portable targets on Windows (non-required, own workflow)

`.github/workflows/windows.yml` builds and tests the portable SwiftPM targets
on a `windows-2022` runner with Swift 6.4.4 (#568). They are the same targets as
in `linux-build-test`, without the Linux shell. It is not part of `ci.yml`, so
the `ci` check does not include it: a red run shows on the pull request, but
does not block the merge. The Windows app is in work (#569), and the lane is
there so that a change cannot break the shared code on Windows unseen.

It runs for a change to the package, the sources, the tests or the template. It
skips a change that is only in the Mac app and its two test targets. It has no
build cache on purpose: a Windows cache would take space from the caches that
the macOS lanes need, and a run from clean takes 10 to 15 minutes.

What a red usually means:

- **A compiler error such as "cannot find 'kill' in scope".** The code uses a
  call that only Unix has. Look in `Sources/AnglesiteCore/Platform/` for the
  shared version first (`WindowsProcess`, `HostTool`, `TreeEnumerator`), and
  only then add an `#if os(Windows)` branch.
- **A test fails here and passes on Linux.** The usual causes: a path made with
  `/` and compared as text, a file mode (Windows has none), a file that is
  replaced while it is open, or a program at a fixed path such as
  `/usr/bin/git`. A test that is about Unix itself can have
  `.enabled(if: HostPlatform.isPOSIX)`.
- **"used by another process", or "did not end in … minutes", in the build.**
  These are faults of Swift 6.4's build system on Windows: one of its steps
  still holds a file that another step needs, or it stops for ever while it
  plans the build. `scripts/windows-swift.ps1` starts `swift` for this lane. It
  has a time limit, and it tries a build again when there is no compiler error.
  A yellow warning on a green run says that a second try was necessary. If all
  tries fail, run the job again.
- **"Get the app's own git" fails.** `packaging/windows/get-git.ps1` downloads
  the small git that the app brings from the Git for Windows releases on GitHub,
  and the tests use it too. A wrong checksum means that the file changed: look
  at the release's own page before you change the checksum in the script.
- **"Install Swift" fails.** The installer comes from swift.org, and the step
  stops if Apple did not sign it. If swift.org is down, run the job again.

The test window (`ANGLESITE_WINDOWS_SHELL=1`) is not built here. To run the
tests on your own Windows PC, see "Developing on Windows" in the README.

## `windows-window` — the Windows app (non-required, own workflow)

`.github/workflows/windows-window.yml` builds the Windows app in
`Sources/AnglesiteWindows` (#569) and uses it with the keyboard: on an Intel
machine with two sites in two windows and real containers, and on an ARM machine,
which has no WSL, the first start of a PC. It keeps pictures in the run's
`windows-window-pictures` artifacts. It runs only for a change to the app, to
`AnglesiteShellCore` or to `packaging/windows/`, so another change to the shared
code can break the app unseen: start it by hand for such a change.

What a red usually means:

- **"has a different checksum" or "Could not download".** Microsoft's package or
  the tool on NuGet. The versions and checksums are in
  `packaging/windows/WindowsUI/generate.ps1` and
  `packaging/windows/install-runtime.ps1`.
- **A compiler error in `Sources/Generated`.** The tool made code that Swift does
  not accept, usually after a change to `types.txt` or to a version. Put the type
  in `excluded-types.txt`, or repair the code in `generate.ps1`.
- **"The app stopped with exit code …" or "did not write".** Look at the
  pictures and at the lines that start with `W|`, which are the app's own log.
- **"The app did not end one minute after its last window closed".** A container
  did not stop. The last lines of the log say how far its stop came.

## `windows-container` — a large site in our container on Windows (non-required, own workflow)

`.github/workflows/windows-container.yml` opens a large made-up site on Windows
in the same way as the app will (#569), two times, and measures it:
`scripts/windows-container-probe/README.md`. It needs the `windows-2025` runner,
because that is the only standard one that can run WSL containers. It runs for a
change to the container's own code, and not for a change to the rest of the
shared code, so start it by hand for a change to `LocalContainerSiteRuntime` or
`HostSourceSync`.

What a red usually means:

- **"has a different checksum" or "Could not download".** Microsoft's package on
  NuGet. The version and the checksum are in
  `packaging/windows/get-wslc-sdk.ps1`.
- **"FAILED: …" in "Open a large site two times".** The line says which step
  failed. The lines above it, with the time in front, are the app's own log:
  `[clone]`, `[astro]` and `[mcp]` are from the container.
- **A result with "BAD".** The job stays green: a slow machine is not a fault.
  Start it again, and look for a cause only when it stays slow.

## Release build (`main` and manual runs only)

`build-test`'s `swift build -c release` step does not run on pull requests.
It cost about 5.5 of the job's 22 minutes on every push, to catch a rare
kind of error: code that compiles in debug but not with optimization (a
declaration that only exists under `#if DEBUG` used outside it, or an
optimizer crash). It runs on every push to `main` that runs `build-test`,
and on manual runs. So if `build-test` is red on `main` at "Build (release,
not on pull requests)" while the PR that introduced the change was green,
that is this trade-off, not a flake: the fix goes in a follow-up PR, and
`swift build -c release` reproduces it locally. Two things to know when
reading `main`'s history: a `main` run that was superseded while still
pending never ran the step, so the first red run may cover several merges;
and the step runs after the cache save, so a release failure does not cost
later PRs their build cache. To check a risky branch before merging, start
the workflow on it by hand (Actions ▸ CI ▸ Run workflow).

## Self-hosted Mac runner

One Apple-silicon Mac, registered to this repository with the label
`anglesite-ci`, runs two things:

- **`macos-selfhosted-nightly.yml`**: every suite under Xcode 27 with the
  container suites enabled, against `main`, every night and on manual runs.
  Like `build-test`, it runs the timing-sensitive suites in a second step, in
  their own process
  ([#2840](https://github.com/Anglesite/Anglesite/issues/2840)). After the
  tests it makes a clean Debug build of the full Mac app with `xcodebuild`, and
  checks that the container folders are in the app and in its Anglesite Remote
  helper, and that the JavaScript bundles are in the app. It is the only place
  the `ANGLESITE_CONTAINER_TESTS` suites execute
  ([#1822](https://github.com/Anglesite/Anglesite/issues/1822)) and the only
  place the full app is built
  ([#1825](https://github.com/Anglesite/Anglesite/issues/1825)). The
  `ANGLESITE_CONTAINER_E2E` cases are left off: `swift test`'s runner cannot
  carry the virtualization entitlement, so they run only through
  `scripts/run-container-probe.sh`. It never
  blocks a PR; a failure opens or updates the issue titled "CI: macOS
  self-hosted nightly failing (Xcode 27 + container suites)". Then it builds the
  iPhone app too, and collects the texts of both apps: see
  ["The pull request with the app's texts"](#the-pull-request-with-the-apps-texts).
- **Any of `ci.yml`'s four macOS jobs that the `SELFHOSTED_MAC_JOBS`
  repository variable names**, for pushes to `main`, for pull requests
  from branches in this repository, Dependabot's included, and for the runs
  that this repository's own workflows start. `gh variable set SELFHOSTED_MAC_JOBS --body "ios-build"` moves
  one job; the value is a comma-separated list of job ids (`build-test`,
  `concurrency-tsan`, `xcode27-compile`, `ios-build`). Fork PRs, and
  manual runs that a person starts, always use hosted runners. `main` moved here because
  GitHub gives up on a hosted Mac job after 15 minutes in the queue, which left
  `main` red with nothing wrong in the code. Dependabot PRs moved for the same
  reason (owner decision, 2026-12-23).

  When `dependabot-attributions.yml` pushes new manifests to a Dependabot
  branch, the new commit gets two CI runs. The one it starts itself uses the Mac
  (owner decision, 2026-12-27), and so does the run that
  `dependabot-nightly.yml` starts on `main` after it merges. The other is a
  `pull_request` run that waits until someone approves it. It tests the same
  change, so you can leave it. The approval is not a security gate:
  Dependabot's own first run of the PR needs none, so the packages already run
  on the Mac then.

  A run started by a workflow uses the `ci.yml` of the branch that it tests. So
  a Dependabot branch from before 2026-12-27 still asks for a hosted Mac:
  comment `@dependabot recreate` on that PR, or approve its waiting run.

  The job "Regenerate attribution manifests" itself stays on a hosted Mac. It
  runs dependency code, and its last step has a token that can write to the
  repository, which must not be on a Mac that is never wiped. If GitHub has no
  Mac free within 15 minutes, the job is cancelled. Then it pushes no manifests
  and starts no CI run, and the PR stays red on `build-test`'s manifest check.
  Re-run that job.

**If macOS jobs sit "Queued" with no runner picking them up,** the Mac is
off, asleep or the runner is stopped, and the variable still points jobs at
it. A queued job waits up to 24 hours. Send the jobs back to hosted runners
with `gh variable delete SELFHOSTED_MAC_JOBS`, then re-run them. Check the
runner with `gh api repos/Anglesite/Anglesite/actions/runners`.

**What differs from a hosted runner.** Its Xcode 27 and macOS 27 can be other
versions than the `xcode-27` image has, so compare the "Show toolchain
versions" steps when a job fails in one place only. Each runner on it runs one
job at a time. A second runner in the same account (see "Setup and
removal") lets two jobs run at once. Each runner sets its own
`ANGLESITE_TEST_SCRATCH_DIR`, so one job's UserDefaults leak check does not
see the other job's live test suites. The test steps still take turns:
build-test runs them through `scripts/swift-test.sh`, whose lock in `/tmp`
covers the whole Mac and the nightly, so builds and the other steps overlap
but build-test's test runs do not (the ThreadSanitizer suites, a small
filtered set, are not locked). It is not wiped between jobs:
`actions/checkout` cleans the workspace, but anything a job leaves elsewhere
in the account's home is still there for the next one. For the test
`UserDefaults` suites that a crashed or cancelled run leaves, each job that
checks for leaks first runs `scripts/check-test-userdefaults-leak.sh
--clean-leftovers`. The account has no `sudo`, which is why the "Select
latest available Xcode" steps use the Xcode the machine already has
selected. Its tests share the machine-wide `scripts/swift-test.sh` lock with
anyone else testing on that Mac.

**"errno=12 (Cannot allocate memory)" from the linker** while the packages
resolve is not a fault of the code. It occurred 3 times in 116 jobs on
2026-12-31 and 2027-01-01, each time while the other runner deleted its last
build folder. `scripts/ci-retry-no-memory.sh` runs that command once more for
this error only. If the second run fails too, look at the memory of the Mac.

**Security.** A workflow on any branch of this repository can target the
runner, so anyone who can push a branch can run code on that Mac. That is
why it runs as a dedicated standard account (jobs cannot read the owner's
files or keychain, and cannot become admin), why the repository requires
approval before any fork PR's workflows run (Settings ▸ Actions ▸ General),
and why the routing in `ci.yml` checks that the PR's branch is in this
repository. The account still has the Mac's network access. The runner is
also persistent, and its own files belong to that account: a malicious job
could alter the runner and so affect later jobs, including the nightly,
whose token can write issues (and nothing else). Moving to a fresh VM per
job would close that; until then, treat push access to this repository as
access to that account. Dependabot PRs add to this risk: their package code
runs there before anyone has reviewed it. `build-test` installs the npm
packages with `--ignore-scripts`, so no install script runs, but the tests that
build the template still run the packages. The option does nothing for a Swift
package bump: its manifest is evaluated, and its code is compiled and run in the
test jobs there. To send Dependabot PRs back to hosted runners, add
`&& github.event.pull_request.user.login != 'dependabot[bot]'` to the four
`runs-on` conditions again, and remove their `workflow_dispatch` part. Do not put
secrets in that account, and do not relax the fork-approval setting while
the runner is registered.

**The runner needs a logged-in session.** It runs as a LaunchAgent in the
`anglesite-ci` account's own login session, and that account stays logged in
behind Fast User Switching. The keychain, pasteboard and security-scoped
bookmark tests need that session: without it the login keychain does not
exist (`errSecWrPerm`, -61), the pasteboard reads back nothing and bookmark
creation fails. The nightly's "Require a logged-in session" step stops the
run with an error when `launchctl managername` is not `Aqua`. If it fails,
log in to the account again (after every restart, because FileVault turns off
automatic login) and, if the runner was installed as a LaunchDaemon by an
older version of the setup script, run that script again with `< /dev/null`;
it removes the daemon and installs the agent.

**The tests must not need OpenSSL 3.** This Mac's `openssl` is macOS's own
LibreSSL, which lacks some OpenSSL 3 options, such as `pkey -check`. Hosted
runners have Homebrew's OpenSSL 3 first on `PATH`, so a test that uses such an
option passes there and fails here.

**Setup and removal:** `scripts/setup-selfhosted-mac-runner.sh` (usage at the
top of the file). For a second runner, run it again with
`ANGLESITE_CI_RUNNER_INDEX=2` and a new registration token.

## Dependabot nightly

`.github/workflows/dependabot-nightly.yml` merges the Dependabot PRs that are
ready, once a night. It is planned for 08:23 UTC, about midnight in California,
but GitHub can start it hours late. The code is `scripts/merge-dependabot-prs.py`.

**It merges a PR when all of these are true:**

- Every commit is Dependabot's own, with GitHub's signature. The one exception
  is the commit in which `dependabot-attributions.yml` regenerates the
  attribution manifests.
- The update is a minor or a patch version. A new major version waits for the
  owner. To let it merge too, set `MERGE_MAJOR_VERSIONS` to `'true'` in the
  workflow.
- "CI required checks" passed on the newest commit, and CodeQL is complete and
  found nothing. No other check failed, such as Windows. The Flatpak lane is the
  exception, because it is non-blocking by design. After regenerated manifests,
  GitHub holds back CodeQL until a person approves it. Then its result on
  Dependabot's own commit counts.
- There is no conflict, no open review thread, and no label "🚫 Blocked". Add
  that label to hold a PR.
- CI on `main` did not fail in its last complete run.

**After regenerated manifests the nightly reports CI itself.** GitHub holds back
the `pull_request` run of a commit that a workflow pushed, so
`dependabot-attributions.yml` starts `ci.yml` and `windows.yml` with
`workflow_dispatch`. GitHub
[does not count](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks)
the checks of such a run for the ruleset: the PR shows "CI required checks" as
"expected" although it passed. So when all the rules above are true, the nightly
adds a commit status with that name, which links to the passed run, and then
merges. To merge such a PR sooner, approve its waiting workflows on the PR's page.

No person reads these updates before they are on `main`, and the license
overrides that `dependabot-attributions.yml` carries forward are merged in the
same way.

**What it cannot merge it lists** in one issue, "Dependabot and security reports:
these need a person". The issue gets a comment when the list changes, and it
closes when the list is empty. Two entries need an explanation:

- **"Comment `@dependabot recreate` on it."** Dependabot stops its own rebases
  after another account commits to its branch, and it does not obey the
  workflow's account. The command makes the PR again from `main`, and discards
  every other commit on the branch.
- **"It changes a workflow file."** These are the updates of GitHub's actions. A
  workflow's own token can never change `.github/workflows/`.

**CI on `main` after a merge.** GitHub starts no `push` workflow for a merge
that a workflow made. So the nightly starts `ci.yml` on `main` by hand. Its
input `base` is the last commit on `main` that passed, so the run tests all that
came after it. If one night cannot start that run, the next night does. It does
not start `windows.yml`: a PR with a red Windows check is not merged, and the
next push that matches its paths runs it. That run of `ci.yml` uses the
self-hosted Mac, as a push to `main` does. If it fails with nothing wrong in the
code, start it again, because the next night merges nothing until `main` has a
green run.

**Security reports.** The issue also gives the number of open Dependabot alerts
and code scanning alerts, with links to GitHub's private pages. This repository is
public, so the workflow must never print more than the number. A workflow's token
cannot read secret scanning alerts or privately reported problems, so these are
not counted.

To see what it would do without a change, run it by hand with "Only say what it
would do" (Actions ▸ Dependabot nightly ▸ Run workflow).

## The pull request with the app's texts

Feature pull requests don't change the `Localizable.xcstrings` files
(`CONTRIBUTING.md` ▸ "Leave the String Catalogs alone"). The Mac nightly
(`.github/workflows/macos-selfhosted-nightly.yml`) does that, in two steps:

1. **On the Mac,** `scripts/sync-string-catalogs.sh` gives the `.stringsdata`
   files of the two complete builds to Apple's `xcstringstool sync`. New texts go
   in. A text that is no longer in the code goes out, or is marked as stale when
   it has translations. The translations stay.
2. **On a GitHub runner,** `scripts/open-string-catalog-pr.py` commits the two
   files to the branch `automation/string-catalogs`, opens a pull request, starts
   CI, and merges when CI passes. Each night uses the same branch, so there is
   never more than one. It first puts back each text that the code of the app
   still has, because the nightly is a Debug build.

**A new text that only a Release build has** (`#if !DEBUG`, or the `#else` of an
`#if DEBUG`) is not collected. Give it to a constant outside the `#if`, such as
`String(localized: "…")`, and use the constant inside.

**To hold it:** add the label "🚫 Blocked", or make it a draft.

**No pull request came:** the log of "Pull request with the app's new texts" says
why. All texts can be there already. Or a catalog changed on `main` after the
build, and then the next night has both. Or a build failed: then the nightly's
issue is open. "GitHub Actions is not permitted to create or approve pull
requests" means that Settings ▸ Actions ▸ General ▸ "Allow GitHub Actions to
create and approve pull requests" is off.

**CI failed on it:** the pull request stays open, and the next night replaces its
commit. A `warning:` about owner vocabulary in the `localization-catalog` lane
never fails it: rewrite that text in the code.

**The checks say "Expected" or wait for approval:** GitHub holds back the runs of
a branch that a workflow pushed. The job starts CI itself and reports the result
as a commit status, as [Dependabot nightly](#dependabot-nightly) does.

## Cache-key troubleshooting (all lanes)

Every SwiftPM-caching lane (`linux-build-test`, `build-test`,
`xcode27-compile`, `concurrency-tsan`)
keys its `.build` cache on a namespace specific to that lane (`swiftpm-linux-…`,
`swiftpm-macos-…`, `swiftpm-xcode27-…`, `swiftpm-tsan-macos-…`) plus the
toolchain version and `Package.resolved` hash — sharing a cache namespace across lanes that
produce genuinely different object files (different Xcode version,
different sanitizer flags, different SDK) would just churn without ever
hitting. If you ever see a cache-restore step pull in stale-looking object
files (e.g. "missing required module 'SwiftShims'" referencing an old
workspace path), the key's version segment (`v1`/`v2`/…) needs bumping —
this has happened once already, after the `Anglesite-app` → `Anglesite`
repository rename baked the old workspace path into cached `.pcm` files;
bump the segment again if it recurs after a similar structural change.

**Caches are written only from `main` (#1865).** Each lane *restores* its
cache on every run (`actions/cache/restore`, prefix `restore-keys`) but only
*saves* it (`actions/cache/save`, keyed on the restore step's
`cache-primary-key` output) when the run is a push to `main`. Before this
split, every PR push saved a fresh ~1 GB sha-suffixed cache per lane and the
repo's 10 GB cache cap evicted everything within a few pushes — and a cache
saved on a `refs/pull/N/merge` ref is invisible to every other PR anyway.
So "Cache not found" on a PR is expected until `main` has completed a run
since the last `Package.resolved` or toolchain change; check
`gh cache list` for entries on `refs/heads/main`. Because a cancelled `main`
run never reaches its save step, `main` runs are no longer cancelled by the
next push (GitHub keeps one running + one pending per concurrency group).

**The self-hosted Mac uses none of the macOS caches.** Its two runners check
out to different directories, and a cached `.pcm` file embeds that path, so a
cache saved by one would break the other. The restore and save steps of
`build-test`, `xcode27-compile` and `concurrency-tsan` therefore run only on
hosted runners. While `SELFHOSTED_MAC_JOBS` sends `main` to the Mac, pushes do
not refresh the macOS caches, so a hosted run (a fork PR or
a person's manual run) can start cold and take longer. To warm all three, run the
workflow by hand on `main` (Actions ▸ CI ▸ Run workflow), and put a commit from
before the last change of `ci.yml` in "Test what changed since this commit": a
change to `ci.yml` starts every job, and runs that a person starts are hosted.
With that field empty, `main` is compared with itself and no Mac job starts. The
Linux cache is not affected.

**It does keep the downloaded Swift packages.** Each of those three jobs got
all packages again and unpacked WebRTC, about 45 seconds before its build
started. Now a job that passes moves them to `swift-packages` beside the
checkout, and the next job on that runner moves them back
(`scripts/ci-swift-packages.sh`). Only the packages move, never build products,
so every job still compiles everything. A job that is cancelled or fails keeps
nothing, and the job after it says "No packages kept" and is slower. That is not
a fault. To make a runner start with new packages by hand, delete that
`swift-packages` folder while no job runs on it.

**The npm download caches follow the same rule.** The JS lanes install
through the local `.github/actions/npm-ci` action instead of setup-node's
`cache: npm`, which saved from every ref: each PR left about 950 MB of npm
caches that only that PR could read, and four of them were enough to push
the repo to its cap and evict a SwiftPM cache (measured 2026-12-08, when
the ThreadSanitizer lane's cache disappeared that way). Entries are named
`npm-<os>-<arch>-<project dir>-<lockfile hash>`. If `gh cache list` shows
`node-cache-…` entries on `refs/pull/…` again, some lane has gone back to
setup-node's built-in caching.

**A restored cache only helps if file times match.** SwiftPM decides what
to recompile from each source file's modification time, and a fresh
checkout stamps every file with the current time. Until
`scripts/ci-stable-source-mtimes.sh` was added, a cache hit skipped the
dependencies but recompiled every module in this repo. The four caching
lanes run that script straight after checkout; it gives each tracked file
a time derived from its git blob hash, so unchanged files match the cache
and changed ones do not. To check it is working, count the first-party
`Compiling` lines in a PR's `Build (debug)` log: a PR that touches one
file should rebuild that file's module and whatever depends on it, not all
of `AnglesiteCore`. The benefit starts with the first `main` run that
saves a cache *after* the script landed; a cache built before it has
checkout-time stamps and matches nothing. If a lane ever reuses a stale
object for a changed file, bump the cache key's version segment and look
here first.

## Related tracking issues

[#646](https://github.com/Anglesite/Anglesite/issues/646),
[#855](https://github.com/Anglesite/Anglesite/issues/855),
[#1344](https://github.com/Anglesite/Anglesite/issues/1344),
[#1762](https://github.com/Anglesite/Anglesite/issues/1762),
[#1865](https://github.com/Anglesite/Anglesite/issues/1865) are the primary
"why is this lane shaped this way" issues referenced above. Reopen the
relevant one (rather than filing fresh) if a new failure matches its
pattern exactly; file a new issue if it's a genuinely new failure mode for
that lane.
