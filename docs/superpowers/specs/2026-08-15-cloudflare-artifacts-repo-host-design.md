# Cloudflare Artifacts as default site-repo host — design (#1266)

**Status:** approved design. Slices 1–3 are built; the two amendments below
replace the parts of this text that they name.
**Issue:** [#1266](https://github.com/Anglesite/Anglesite/issues/1266) (becomes the epic).
**Reference:** [Cloudflare CI/CD announcement](https://blog.cloudflare.com/ci-workflows/).

## Amendment, 2026-12-22 (slice 3)

- **Artifacts is the default; GitHub is an advanced option** (owner decision,
  2026-12-22: Cloudflare is the preferred provider for every service). This
  restores §2's provider mix; slice 3 shipped first with GitHub as the default.
  Settings ▸ Advanced ▸ Copies of your sites sets the place for sites without a
  copy (`AppSettings.siteCopyHost`). The Cloudflare sign-in and failure sheets
  offer GitHub for one site under Other Options. `origin` decides for a site
  that has a copy, so no site moves.
- **Every Cloudflare account can use it** (owner decision). Artifacts became
  generally available on 2026-12-10, on Workers Free too, with 32 MB for each
  repository, 100 MB in all, and 1,000 operations a day
  ([limits](https://developers.cloudflare.com/artifacts/platform/limits/)). The
  app can't read an account's plan, so it doesn't predict whether a site fits:
  when the first push fails, it deletes the empty repository, removes `origin`,
  and points to GitHub under Other Options.
- **The real API differs from §2–§3's assumptions.** Repositories live in a
  namespace (`accounts/{id}/artifacts/namespaces/{ns}/repos`; Anglesite uses
  `anglesite`). The remote is
  `https://{account}.artifacts.cloudflare.net/git/{ns}/{repo}.git`. Git doesn't
  accept the Cloudflare token: each push or fetch makes its own token for that
  one repository, which lasts 15 minutes (`ArtifactsGitAccess`).
- **The probe (§6) also stands for permission.** The registered OAuth client
  has allowed `artifacts.write` since 2026-12-22, and the app asks for it. A
  sign-in made before that fails the probe, and "Keep a Copy" then asks the
  owner to sign in again, once. This replaces §6's silent fallback to GitHub.
  An outage says so and asks for no sign-in.

## Amendment, 2026-12-25 (changes made outside the app)

A change can reach a site's copy from outside the app: from a clone, a code editor or
an agent. This amendment says how that change gets online. It replaces §4, the
"Deploy pipeline" and "CI definition ownership" rows of §1, the CI parts of §1, §5, §7
and §8, and slices 4 and 5 of §9. No code starts before the real check in
[PR #2659](https://github.com/Anglesite/Anglesite/pull/2659) passes on a real
Cloudflare account.

### Owner decisions

1. **The Mac app publishes these changes.** Workers Builds comes later, as an option for
   owners who want to publish while the Mac is off. The CI Workflow of §4 is not built.
2. **Pages, posts and pictures publish by themselves.** Code, packages and settings ask
   first.
3. **Each publish also updates the copy.** Today only Back Up does.

### Costs

Prices are from Cloudflare's pages on 2026-12-24. The examples use a build of 3 minutes,
which is an estimate: nobody has measured a site build on Cloudflare.

| Way | Cost to the owner | Works while the Mac is off |
|---|---|---|
| The Mac app (chosen) | $0 | No. The site must be open in Anglesite. |
| [Workers Builds](https://developers.cloudflare.com/workers/ci-cd/builds/limits-and-pricing/) (later, as an option) | $0 for 3,000 minutes a month. On Workers Paid: 6,000 minutes, then $0.005 a minute. | Yes |
| CI Workflow (§4, not built) | [Containers](https://developers.cloudflare.com/containers/platform/pricing/) need Workers Paid, $5 a month minimum. Then about $0.02 a build after the included use. | Yes |

Each fetch or push is one [Artifacts operation](https://developers.cloudflare.com/artifacts/platform/pricing/),
and five new tokens are one more. A check every 15 minutes, all day, is about 115
operations for each site. Workers Free allows 1,000 a day. Workers Paid includes 10,000
a month, then costs $0.15 for each 1,000.

### Facts that set the design

- **The app never brings a change back from the copy.** If something else publishes a
  change that the Mac doesn't have, the next publish from the Mac removes it. So the Mac
  must read the copy in every way above, also with Workers Builds.
- **The copy can be older than the live site**, because a publish doesn't update it.
- **The copy can't be published alone.** `cloudflare.config.ts` stays in `Config/`
  ([file ownership](../../specs/2026-09-08-site-file-ownership-classification-decision.md)).
- **There are two kinds of copy.** Most copies hold the site's full history, so the copy and
  the site have commits in common. A *snapshot copy* holds commits with only the current
  files (`SnapshotBackup`), and each names its local commit in an `Anglesite-Snapshot`
  trailer. The app makes one only when the environment-file check stops a push and the
  owner chooses to send the current files only.

### How it works

1. **After a publish, update the copy.** Use the same path as Back Up, with
   `SourcePublishGate`. A failure doesn't change the publish result. Back Up refuses `main`,
   so this slice must also allow `main` for a copy on Cloudflare. Without that, a site on
   `main` never updates its copy. "When the copy isn't updated" below covers failures.
2. **Look for a change** when the site opens, and every 15 minutes while it is open. Fetch
   to `refs/remotes/origin/*` only. The site's files don't change in this step.
3. **Sort the change before it enters `Source/`.** The preview runs the files in `Source/`,
   so code must wait outside until the owner agrees. "Content" below says what publishes by
   itself.
4. **Combine it with the site.** Use a three-way merge. "The base of the merge" below says
   which commit is the base. Make the copy's tip a parent of the merge commit: then the next
   backup is accepted, for both kinds of copy. Give the merge commit a trailer that names
   the tip. The merge and the conflict sheet of iCloud sync (`SyncEngine`,
   `SyncConflictResolver`) are the model.
5. **Publish in the usual way**, through `InvisiblePublishQueue`, with the same checks and
   no override. While publishing is paused, the change waits.

#### The base of the merge

The base is the newest work in the copy that this Mac already has. It isn't always the
commit in the newest snapshot trailer: with that base, a merge can bring back text that the
owner removed. Walk back from the copy's tip, and stop at the first commit that is one of
these:

- A commit in `HEAD`'s history. It is the base.
- A snapshot whose trailer names a commit in `HEAD`'s history. The named commit is the base.

If the outside work has merges, the walk can stop at more than one commit. When none of them
is a snapshot, use git's own merge base. Otherwise, and when the walk finds nothing, don't
merge: the drawer says that the change can't be combined, and offers to keep the site as it
is.

`SnapshotBackup.detect` reads only the tip, and an outside commit has no trailer. It must
look for a trailer in the whole history of the copy instead. Then a snapshot copy stays one
on every Mac, with no stored flag.

#### Content, which publishes by itself

- **Markdown (`.md`) in `src/content/` and `src/pages/`.**
- **Pictures**, but not SVG, because an SVG can hold scripts.
- **Text in an `.astro` page.** Its frontmatter, expressions, scripts and component tags are
  code.

These ask first, also in a content file:

- A deleted or renamed file, because a page or a picture goes away or changes its address.
- A change of `draft` or `visibility` that lets more people see an entry.
- Raw HTML in Markdown, because HTML can hold scripts.
- A link or picture address with a scheme other than `http`, `https`, `mailto` or `tel`, such
  as `javascript:`. An address with no scheme is content.
- `layout:` in the frontmatter of a Markdown page, because it imports a component.
- All other files, `.mdx` included. If the app can't tell, it asks.

If one change has both kinds, all of it asks. An EmDash site keeps its content in EmDash, so
its copy holds only code and always asks.

#### When the owner says no

"Keep My Site As It Is" makes a merge commit that has the site's files and has the copy's tip
as a parent. The outside work stays in the history, it never enters the site's files, and
the next update of the copy works. The app doesn't ask about that change again. This commit
doesn't get the trailer of step 4, because the site has no outside change.

While a question waits, publishing goes on, but the copy can't be updated:
`SnapshotBackup.prepare` refuses, or the push is rejected. That isn't a failure to report,
because the drawer already shows the question.

#### When the copy isn't updated

- **A check stops the push.** A retry doesn't clear this, so the drawer shows it at once,
  after the publish: "Your site is live. Its copy on Cloudflare wasn't updated." It lists the
  problems. For an environment file in the history, it offers the same current-files-only
  choice as Back Up.
- **Cloudflare can't be reached, or the sign-in is too old.** The next publish tries again.
  When the copy is more than one day behind, the drawer shows the same text, with the reason.

### What the drawer shows

| When | Text (draft) |
|---|---|
| The app must ask first | "A change from outside Anglesite is ready." Buttons: Publish, Keep My Site As It Is, See What Changes |
| It publishes | The usual four steps, and "This includes a change from outside Anglesite." |
| It is online | "Your site is live, with a change from outside Anglesite." |
| Both sides changed the same text | "This page changed on your Mac and outside Anglesite. Choose what to keep." |
| The change can't be combined | "A change from outside Anglesite doesn't fit this version of your site." Button: Keep My Site As It Is |
| A safety check stops it | The usual list of problems. The live site doesn't change. |

"See What Changes" doesn't show files or a diff. It lists the pages that change, and says
what the change can do, such as "This change adds code that runs on your site."

The publish history marks these publishes, so the owner can go back to the version before.
`PublishHistoryEntry` gets a new optional field, such as `includesOutsideChange`, and `origin`
keeps an existing case. A new `Origin` case would make the whole history unreadable in
builds that don't know it.

`InvisiblePublishQueue` doesn't change. At a publish, the app looks for the merge trailer of
step 4 in the commits after the last published `sourceCommit`. So the drawer and the history
know about the outside change after a restart too. If that commit isn't known, they don't
mention it.

### Later: Workers Builds

These must be solved before Workers Builds can be an option:

- It builds [only the branch `main`](https://developers.cloudflare.com/workers/ci-cd/builds/git-integration/artifacts-integration/)
  of an Artifacts repository.
- Cloudflare documents that connection only in its dashboard. On 2026-12-24 the
  `provider_type` values in its API schema don't include Artifacts.
- The build needs the values of `cloudflare.config.ts`, a build token that stays in the
  owner's account, and one more OAuth scope (`workers-ci.write`).
- The docs don't say what occurs when the free minutes end. The drawer must show that the
  change waits.
- `npm run build:ci` and `BuildLogEnvelope` are ready for it: they run the same checks and
  read the result from a build log.

### Tests

- The base of the merge, for a full copy and for a snapshot copy with one and with several
  snapshots, for outside work with merges, and for a copy with no base.
- An undo stays undone: a snapshot copy gets outside commit X, the app merges X, the owner
  removes X's text, and outside commit Y lands on X before the copy is updated. The merge of
  Y must not bring X's text back.
- A snapshot copy stays a snapshot copy after an outside commit.
- The sort of content and code, with one case for each line of both lists and one mixed
  change.
- "Keep My Site As It Is": the site's files don't change, the app doesn't ask again, and the
  next update of the copy works.
- A copy that can't be updated: each case above, and a question that waits.
- An older build reads a publish history that has the new field.
- A code change doesn't reach `Source/` before the owner agrees.
- Changes on both sides: different files, the same file, and the same text.
- Paused publishing, a failed check, and a copy that can't be read: nothing is published.

### Slices

- **4a.** Each publish updates the copy.
- **4b.** The app reads the copy, sorts the change, and combines it.
- **4c.** The app publishes the change, and the drawer and the publish history show it.
  This includes slice 5.
- **4d, later.** Workers Builds as an option.

Slice 6 stays. GitHub copies stay out of scope (§10).

## 1. Problem and goal

Publishing a site today requires two accounts: Cloudflare (deploy, DNS,
analytics — already integrated via `CloudflareOAuthSignIn`) and GitHub (repo
hosting for the site's `Source/` git repo, via `RepoProvider`). For Anglesite's
non-technical owners the GitHub signup is pure friction: they never see the
repo; it exists because git is the source of truth (#72).

**Goal:** a site owner publishes with only their Cloudflare account. New
sites bootstrap their `Source/` repo to **Cloudflare Artifacts** (Cloudflare's
git hosting product). GitHub remains a fully supported provider for existing
sites and by preference — no forced migration. Edits pushed from outside the
app (clone, VS Code, CLI) deploy automatically via a **CI Workflow** in the
user's Cloudflare account; in-app Publish keeps today's local
`DeployCoordinator` path.

### Decisions (owner, 2026-08-15)

| Question | Decision |
|---|---|
| Scope of "replace GitHub" | User-site repo hosting (app feature), not this repo's own CI/hosting |
| Provider mix | Artifacts is the default for new sites; GitHub kept, no migration |
| Deploy pipeline | App-local deploy stays primary; CI Workflow is a fallback that catches external pushes |
| Private beta | Design + build behind a capability probe; UI hidden for accounts without access |
| CI definition ownership | Template-owned (versions inside each site repo), per #1053 ownership rules |

## 2. Provider generalization

`RemoteRepo.parse` (AnglesiteCore/RepoBootstrapTypes.swift) currently rejects
any host that is not `github.com`. It generalizes to a `RepoHost` enum:

- `case github` — browse URL `https://github.com/{owner}/{name}` (today's behavior, unchanged).
- `case cloudflareArtifacts` — host + browse-URL shape per the Artifacts API
  (exact host TBD against the real API surface; the enum isolates it).

Unknown hosts still return `nil` — the "is this site published?" invariant
stays conservative. `RemoteRepo` gains a `host: RepoHost` property so
consumers (Settings, deploy drawer, advisories) can label the provider
without re-parsing URLs.

A new `ArtifactsRepoProvider: RepoProvider` implements the existing
two-method seam (`isAuthenticated()`, `createAndPush(name:isPrivate:source:)`):

- `isAuthenticated()` — Cloudflare OAuth token present with the Artifacts scope.
- `createAndPush` — create the repo via the Artifacts REST API, set `origin`,
  push over https with token auth. Errors map to `RepoBootstrapError` with
  owner-facing reasons, mirroring `HTTPRepoProvider`.

**Provider selection at bootstrap:** Artifacts when the capability probe (§6)
passes and the user is signed in to Cloudflare; otherwise the existing GitHub
flow, untouched. The choice is recorded implicitly by the `origin` remote —
no new per-site config key.

## 3. Auth

Reuse `CloudflareOAuthClient` / `CloudflareOAuthTokenSource`, extended with
the scope(s) Artifacts requires. Git push authenticates with the same token
over https (credential supplied per-invocation through the existing
`RepoCommandRunner` path — not written to the user's global git credential
store). No new PAT prompt; the GitHub token flow is unchanged for the GitHub
path.

## 4. CI workflow (template-owned)

A new template file — working name `Resources/Template/scripts/ci.ts`, final
name/shape per the CI SDK's conventions — ships in every new site's `Source/`
repo and defines the pipeline in TypeScript:

1. **SHA guard:** fetch the currently-deployed commit SHA (from deployment
   metadata recorded by the deploy step, both local and CI); exit successfully
   if the pushed SHA is already live. This is what makes app-driven publishes
   (local deploy, then push) cost only a no-op CI run instead of a double
   deploy.
2. Install dependencies (cached).
3. Run `scripts/pre-deploy-check.ts` — the **same file** the app runs locally.
   One gate implementation; CI makes it unbypassable even for edits the app
   never sees. Gate failures fail the run; there is no override input.
4. `astro build`.
5. Deploy (wrangler/API), recording the deployed SHA.

At bootstrap the app's only CI provisioning job is enabling CI on the
Artifacts repo. The pipeline itself versions with the template, so template
updates carry pipeline updates through the existing template-drift story.
Existing GitHub-hosted sites get no CI workflow (out of scope; no forced
migration).

## 5. App UX

- **Publish:** visually unchanged. Local deploy remains primary; the
  subsequent push triggers a CI run that no-ops on the SHA guard.
- **Deploy drawer:** learns to show CI-originated deploys — status and logs
  via the Workflows observability API — so a site updated from outside the
  app never changes silently.
- **Settings:** shows the site's repo provider (derived from `origin`).
- **Copy:** owner-language only ("where your site's files are kept safe"),
  never git/CI jargon, per the advises-not-delegates rule. Where the app
  knows the answer (which provider to use), it decides; it does not ask.

## 6. Beta gating

`CloudflareCapabilityProber` gains an Artifacts check that doubles as the
private-beta gate: accounts without access never see Artifacts UI and
bootstrap falls through to GitHub. The probe remains a permanent
availability check after GA (API outage ⇒ same graceful fallback). No
feature flag or settings toggle is needed beyond the probe.

## 7. Error handling

- Probe or repo-creation failure → clean fallback to the GitHub offer, with
  the owner-facing reason attached (`RepoBootstrapError` channel).
- Push failure → existing `RepoBootstrapError` surfacing, unchanged.
- CI failure on an external push → surfaced as an advisory in the app (same
  channel as pre-deploy gate failures today; `AdvisoryForwarding`), never
  swallowed. Logs stream to the debug pane per the logs-are-sacred rule.
- Beta API instability is contained behind `ArtifactsRepoProvider` and the
  probe; nothing outside AnglesiteCore touches the Artifacts API directly.

## 8. Testing

- `RemoteRepo` host generalization: exhaustive parse cases (both hosts, ssh
  + https forms, hostile inputs), extending the existing suite.
- `ArtifactsRepoProvider`: mocked-runner + stubbed-HTTP tests mirroring the
  existing `HTTPRepoProvider` suite; no network.
- Template `ci.ts`: `node:test` via `npx tsx --test` per template convention,
  with the deploy step stubbed; SHA-guard and gate-failure paths covered.
- E2E against real Artifacts: opt-in behind an env flag
  (`ANGLESITE_ARTIFACTS_E2E=1`), following the container-test pattern.
- `swift test` required for any template change (Swift tests couple to
  template contents).

## 9. Slices (epic breakdown)

1. **Host-agnostic `RemoteRepo` + provider selection** — pure refactor, no
   behavior change; unblocks everything else.
2. **Artifacts API client + OAuth scope + capability probe** — AnglesiteCore
   only, fully mockable.
3. **`ArtifactsRepoProvider` + bootstrap default** — new sites land on
   Artifacts when the probe passes.
4. **Template CI workflow** — `ci.ts` + SHA guard + enable-on-bootstrap;
   includes teaching the local deploy path (`DeployExecutor`) to record the
   deployed SHA the guard reads.
5. **CI surfacing** — deploy drawer status/logs + failure advisories.
6. **Settings/provider UI + docs** — polish and owner-facing copy.

Slices 1–2 can land before beta access exists (probe simply fails). 3–5
need a real API surface to verify against; the epic stays open until then.

## 10. Out of scope

- Migrating existing GitHub-hosted sites to Artifacts.
- Moving this repo's own hosting/CI/issues off GitHub.
- Retiring the GitHub providers (`GHRepoProvider`, `HTTPRepoProvider`).
- CI for GitHub-hosted sites (GitHub Actions templates).
