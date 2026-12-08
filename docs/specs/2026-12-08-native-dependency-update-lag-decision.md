# Acceptable update lag for libgit2 and WebRTC

**Date:** 2026-12-08
**Status:** current
**Issue:** #2383 (related: #2364, #1208)

## Context

Two native libraries ship inside the app binary but are invisible to Dependabot:

- **libgit2** — a git submodule of [Anglesite/SwiftGit2](https://github.com/Anglesite/SwiftGit2),
  which the app pins in `Package.resolved`. Upstream: [libgit2/libgit2](https://github.com/libgit2/libgit2/releases).
- **libwebrtc** — a prebuilt binary from [stasel/WebRTC](https://github.com/stasel/WebRTC/releases),
  used by the P2P runtime (#1208). Its versions follow Chrome milestones (e.g. `158.0.0` = M158).

Dependabot alerts cover neither, so a security fix upstream does not reach us unless someone looks.
`.github/workflows/upstream-versions.yml` looks every week (`scripts/check-upstream-versions.py`)
and keeps one open issue per component that needs an update. This record sets how far behind
each may be before that issue is overdue.

## Decision

Deadlines count from the day the upstream release appeared, and end when the update is merged on
`main` (not when it is released to users).

### libgit2

| Upstream release | Merged within |
|---|---|
| Fixes a security advisory (GHSA/CVE, or the release notes say "security") | **7 days** |
| Any other patch release (`1.9.x`) | **30 days** |
| A new minor release (`1.10.0`) | **90 days** |

Any newer release opens the issue; the table sets the deadline. A security fix that needs a minor
update still has the 7-day deadline.

### WebRTC

- The pin may be at most **1 milestone behind Chrome stable**
  ([Chromium Dash](https://chromiumdash.appspot.com/schedule)). The check measures this and opens
  the issue at 2 or more.
- Take a new `stasel/WebRTC` release within **14 days** of it appearing, even when the pin is
  still within 1 milestone.
- WebRTC security fixes come through Chrome milestones, so the milestone limit is the security
  limit. If `stasel/WebRTC` publishes no build within the limit, the owner decides between waiting
  and building WebRTC ourselves; the issue stays open until then.

## Consequences

- The weekly check enforces the WebRTC milestone limit (`MAX_WEBRTC_MILESTONES_BEHIND` in the
  script). It does not know whether a libgit2 release is a security fix: the person who triages
  the issue reads the release notes and applies the table above.
- A libgit2 update is two changes: move the submodule in Anglesite/SwiftGit2, then raise the pin
  here and regenerate `Resources/Attributions/app-binary.json`.
- To change a limit, update this record and the script together.
