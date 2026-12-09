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

#### Triage of a libgit2 release

The weekly check does step 1 itself. When [OSV](https://osv.dev) lists an advisory against the
pinned tag that the latest release fixes, the issue title says "fixes N security advisories" and
the deadline is 7 days: go to step 5. Otherwise OSV may only lag behind, so whoever picks up the
issue does steps 2 to 5 on the day they see it:

1. **Find the advisories that affect the pinned version** (the check does this every week). By
   hand, with the pinned tag from the issue (here `v1.9.7`):

   ```bash
   curl -s https://api.osv.dev/v1/query -d '{"version":"v1.9.7","package":{"name":"https://github.com/libgit2/libgit2.git","ecosystem":"GIT"}}' | jq -r '.vulns[]?.id'
   ```

   No output means OSV knows of no advisory against that tag.
2. **Read the release notes** of every release after the pin, up to the latest
   ([libgit2 releases](https://github.com/libgit2/libgit2/releases)). Look for "security", "CVE",
   "GHSA" and "vulnerability".
3. **Read the [libgit2 security advisories](https://github.com/libgit2/libgit2/security/advisories)**
   for anything published since the pinned release. A new advisory can appear in this list before
   OSV has it.
4. **Pick the row.** If step 1, 2 or 3 finds a fix in a newer release, the deadline is 7 days. If
   you cannot tell, it is 7 days. Do not extend the deadline because the app may not call the
   affected code: that analysis takes longer than the update.
5. **Write down the result** as a comment on the issue: the row, the advisory IDs (or "none
   found"), the date the release appeared, and the due date. Use a comment, because the weekly
   check replaces the issue body.
6. **If the deadline is 7 days**, start the update the same day (see Consequences for the two
   changes it needs). If it will miss the deadline, tell the owner in the issue before the due date.

### WebRTC

- The pin may be at most **1 milestone behind Chrome stable**
  ([Chromium Dash](https://chromiumdash.appspot.com/schedule)). The check measures this and opens
  the issue at 2 or more.
- Take a new `stasel/WebRTC` release within **14 days** of it appearing, even when the pin is
  still within 1 milestone.
- Take a new `stasel/WebRTC` build within **7 days** when it brings Chrome's fix for an advisory
  that names WebRTC and the pinned build lacks it. The 7 days count from the later of the build's
  release and the advisory's publication. As for libgit2, do not extend this because the app may
  not use the affected code.
- If `stasel/WebRTC` publishes no build within the milestone limit, or none with a security fix,
  the owner decides between waiting and building WebRTC ourselves; the issue stays open until then.
- OSV has no entries for WebRTC as a package, so the weekly check reads OSV's Chromium advisories
  that name WebRTC ("… in WebRTC in Google Chrome prior to 157.0…") and takes the fix milestone
  from them. When a newer `stasel/WebRTC` build has fixes the pin lacks, the issue title says
  "fixes N security advisories", the body lists them, and the 7-day deadline applies.
  The run report also lists fixes with no `stasel/WebRTC` build yet, and fixes in a later point
  release of the pinned milestone. For those, the check reads the WebRTC branch and commit the
  pinned build was made from: `stasel/WebRTC`'s `release.py` writes them into the release notes
  ("WebRTC Branch", "WebRTC Commit") from the build's `git rev-parse HEAD` (#2435). It compares
  that commit with the current head of the branch on `webrtc.googlesource.com`. The same commit
  means the build has every WebRTC fix of the milestone, and the report says so. A different
  commit (the branch moved after the build), or a lookup that fails, is reported as "may lack
  them"; triage it like an issue.

## Consequences

- The weekly check enforces the WebRTC milestone limit (`MAX_WEBRTC_MILESTONES_BEHIND` in the
  script) and finds the security fixes that OSV knows for both components. OSV can be late, so a libgit2 issue
  without "security advisories" in its title still needs the triage steps above.
- An OSV advisory that affects both the pin and the latest release has no fix to take. The check
  reports it in its run summary and opens no issue for it alone.
- A libgit2 update is two changes: move the submodule in Anglesite/SwiftGit2, then raise the pin
  here and regenerate `Resources/Attributions/app-binary.json`.
- To change a limit, update this record and the script together.
