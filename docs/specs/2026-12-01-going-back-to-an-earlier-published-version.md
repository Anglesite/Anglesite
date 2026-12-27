# Going back to an earlier published version

**Date:** 2026-12-01
**Status:** draft
**Issue:** #2213 (related: #357 background publishing, #2212 publish status, #2211 blocked-publish sheet, #2255 publish committed work, #72 git as source of truth, decision D1)

## Context

Background publishing (#357) removed the confirmation step: three seconds after the owner stops
editing, `InvisiblePublishQueue` publishes (`Sources/AnglesiteCore/Container/InvisiblePublishQueue.swift`,
`recordEdit()` → debounce → `beginPublish`). With no confirmation, WCAG 2.2 SC 3.3.4 (error
prevention) has to be met by making a publish **reversible**, and today it isn't:

- Nothing records which version of the site is live. `SiteSettings.lastPublished` holds one
  `{url, date}` (`Sources/AnglesiteCore/Site/SiteConfigStore.swift`). The deploy runs plain
  `npx wrangler deploy` (`Sources/AnglesiteCore/Cloudflare/DeployExecutor.swift`), with no tag or
  message, and no code reads back the Cloudflare version it creates.
- The commit a publish is built from (#2255, `PublishCheckout`) is only written to the log.
- Background publishing can't be paused. The queue has no paused state, and `stop()` runs only
  when the window closes.

The owner needs three things from this design: a list of recent publishes they recognize, a way
to put the live site back to one of them, and an assurance that the next edit won't silently
publish over the version they went back to.

## What Cloudflare provides

Each site deploys as a Worker with Static Assets. The facts this design rests on, from
Cloudflare's documentation:

- **A version is the whole site at a point in time.** It covers the code, the static assets
  (each version has its own asset manifest), the bindings and the compatibility settings. A
  **deployment** chooses which version serves traffic. `wrangler deploy` makes a version and
  deploys it at 100%.
  ([Versions & deployments](https://developers.cloudflare.com/workers/configuration/versions-and-deployments/),
  [Static Assets](https://developers.cloudflare.com/workers/static-assets/))
- **Rolling back creates a new deployment at 100%, right away**, for an earlier version
  ([Rollbacks](https://developers.cloudflare.com/workers/configuration/versions-and-deployments/rollbacks/)).
  The API has no dedicated rollback call. The same effect comes from
  `POST /accounts/{account_id}/workers/scripts/{script_name}/deployments` with that version at
  100%, plus a `workers/message` annotation of up to 1000 bytes
  ([Deployments API](https://developers.cloudflare.com/api/resources/workers/subresources/scripts/subresources/deployments/)).
- **Limits.** Only the **100 most recent** versions can be rolled back to. Versions older than
  **30 days** are deleted unless they are among those 100 or currently deployed. A rollback is
  refused when a Durable Object class changed between the two versions, or when the older
  version binds a KV namespace, R2 bucket or queue that no longer exists. Bindings themselves are
  not changed by a rollback.
  ([Rollbacks](https://developers.cloudflare.com/workers/configuration/versions-and-deployments/rollbacks/),
  [Versions & deployments](https://developers.cloudflare.com/workers/configuration/versions-and-deployments/))
- **Stored data is not versioned.** KV, R2, D1 and Durable Object contents stay as they are, so
  going back changes the pages and code, not the stored data.
- **Pages already open during a rollback** can ask for files the restored version lacks
  ([Version skew](https://developers.cloudflare.com/workers/versions-and-deployments/version-skew/)).
  A reload fixes them.
- **Variables and secrets belong to the version, and secrets are guarded.** This isn't
  documented; it was measured on a throwaway Worker (2026-12-07, see "Spike: secrets and
  variables on going back" below). Rolling back restores the earlier plain-text variables. If
  any secret changed since that version, Cloudflare refuses the rollback (error 10220) unless
  `?force=true` is passed, and a forced rollback serves the **old** secret values.
- **Secret edits need the newest version live.** While an older version serves traffic, a secret
  edit is refused
  ([error 10215](https://developers.cloudflare.com/workers/observability/errors/#secret-modification-with-worker-versions-10215)).
  That includes the `wrangler secret put` the app's provisioning runs.

The app already holds an OAuth token with `workers_scripts` edit
(`Sources/AnglesiteCore/Security/AnglesiteTokenTemplate.swift`) and an HTTP client for the
Cloudflare API (`HTTPCloudflareClient`). Going back can therefore run from the app with a few API
calls, with no container and no `wrangler` needed.

## Design

### 1. Keep a publish history

Each successful publish appends an entry to `Config/publish-history.json`. Like the other deploy
markers (D6), it is app-owned state, never in `Source/`:

| Field | From |
|---|---|
| `versionID`, `deploymentID` | `GET …/workers/scripts/{name}/deployments` after `wrangler deploy` returns: the newest deployment and its 100% version. Reading the API avoids parsing wrangler's text output, which has no `--json` for deploy. |
| `publishedAt` | the deployment's `created_on` |
| `sourceCommit` | the commit `PublishCheckout` pinned for this attempt (#2255), which today is only logged |
| `changedPages` | the pages whose files differ from the previous entry's: an `.html` file added, removed or changed between the two asset manifests, as routes (`/`, `/menu/`). `nil` when either manifest is missing. |
| `origin` | `edit` (background publish), `manual` (Publish Now) or `wentBack` (§3) |
| `assetManifest` | a reference to the static-asset manifest this publish uploaded (path → `{hash, size}`), or `none` when it couldn't be recorded or verified. See "Asset manifests" below. |
| `restoredFrom` | `wentBack` only: the `versionID` of the entry gone back to. Going back makes a **new** version (§3), so this links it to the version it reproduces. A `wentBack` entry copies that entry's `sourceCommit` and points at the same `assetManifest` (a reference, not a copy; a version that was built again (§3) has a manifest of its own), so the resume question (§4) has a commit to restore and the next publish's `changedPages` compares against the pages actually live. |

The deploy also gains `--tag anglesite --message "<summary>"`, so the history reads sensibly in
Cloudflare's own dashboard. The summary is plain text built from the same manifest comparison as
`changedPages`, naming up to ten routes ("Changed /, /menu/ and 3 more", within Cloudflare's
1000-byte limit), "No page changes", or "Published with Anglesite" for the first recorded
publish. On an EmDash site it is "Design or code changed" (§2). Owner-facing page names come with
the Earlier Versions window (slice 3).

The file keeps the entries for versions Cloudflare still has, and is trimmed to the 100 most
recent. Versions published before this feature, or from outside the app (e.g. `wrangler deploy`
in a terminal), have no entry and no manifest, so they can't be gone back to on a Static Assets
site. The list leaves them out (§2).

#### Asset manifests

Cloudflare doesn't report a version's asset manifest (measured, see "Spike: static assets"), so
going back (§3) depends on the app's own copy.

- **Where the hashing runs.** In the site's container, next to `wrangler deploy`, as a template
  script (`scripts/asset-manifest.ts`) run just before it. A manifest entry's hash is the first 32
  hex characters of BLAKE3 over the file's base64 content plus its extension: wrangler's
  `createFileHasher`, an internal detail rather than a documented contract. Apple's frameworks
  have no BLAKE3, and computing it in `AnglesiteCore` would mean a new Swift dependency or a
  hand-written hash. The container already runs Node. The script uses `hash-wasm`, the
  library wrangler bundles (wrangler doesn't export it, and the `blake3-wasm` in today's tree
  arrives only through a nested older wrangler), pinned exactly to wrangler's copy. The owner
  approved it as a template dependency on 2026-12-08 (#2213).
- **Drift from what wrangler sent.** The script leaves out what wrangler leaves out
  (`.assetsignore`, `_headers`, `_redirects` and whatever `.assetsignore` lists). It fails where
  wrangler checks a file or `.assetsignore` and would refuse (a Pages `_worker.js`, a file over
  the size limit, an `.assetsignore` that isn't UTF-8), but not on wrangler's plan-dependent file
  count. `.assetsignore` takes gitignore patterns; the script reproduces only those that name
  paths outright (plain names, a leading or trailing `/`, CRLF lines), which is what the EmDash
  build writes. For any other pattern, or any other failure (including a site that doesn't have
  `hash-wasm` installed yet), it records no manifest rather than guess, and that publish gets
  `assetManifest: none`. Two checks keep a mismatch from turning into the wrong owner message.
  First, CI runs the script's test, which runs the pinned wrangler (the template pins it exactly)
  against a fake Cloudflare API on sample files and compares the manifest wrangler sends with
  the script's. Second, right
  after each publish, the app opens an assets upload session for the manifest it recorded and
  abandons it: `buckets` must be empty, since wrangler has just uploaded every file. If they
  aren't, the app logs an internal "manifest drift" error to the Debug pane and stores
  `assetManifest: none` for that entry. A manifest is therefore only kept once it has been
  verified, and §3's "Cloudflare asks for files" case can only mean that Cloudflare dropped them.
- **Storage.** Consecutive manifests are nearly identical, and `Config/` lives in iCloud Drive by
  default (#865), so manifests aren't stored whole per publish. Each distinct `{hash, size}` pair
  is kept once, in a content-addressed store (`Config/publish-manifests/`), and each entry stores
  only its path → hash map as a diff from the previous entry, with a full map every 20th entry.
  An edit that changes two pages then adds a few lines. Trimming the history drops only the pairs
  that no remaining entry uses. A `wentBack` entry references its `restoredFrom` entry's
  manifest, so that manifest is kept for as long as either entry is. In `PublishHistoryStore`,
  `publish-manifests/<versionID>.json` holds a map or its changes and `publish-manifests/files.json`
  holds each hash's size; a manifest whose base is trimmed is rewritten as a full map.

### 2. Earlier Versions window

**Website ▸ Earlier Versions…** (a menu item, as `docs/mac-assed-app-spec.md` expects) and a
"See earlier versions" link in the publish-status popover (`PublishStatusView`) open a sheet on
the site window:

- **List**, newest first. Each row shows when it was published and what changed, e.g. "Today,
  3:12 PM — Changed Home, Menu". On an EmDash site it says "Design or code changed" instead: its
  pages render on request, so the asset manifests don't show which ones changed, and article
  edits never make a version. The live version is marked "Live now". A `wentBack` entry isn't
  a row of its own: it marks the row it `restoredFrom` as "Live now", so the list shows the
  version the owner chose, not a copy of it. Rows that can't be gone back to are not shown:
  versions Cloudflare no longer keeps and, on a Static Assets site, versions with no verified
  `assetManifest` (§1). A footnote says "You can go back to your last 100 publishes."
  (open question 3).
- **Detail** for the selected row:
  - what going back will undo, as page names: "Your site will lose these changes: Menu (edited
    today), About (edited yesterday)". Left out on an EmDash site, for the same reason as the
    list's page names;
  - the address it affects (the live URL from `lastPublished`);
  - on an EmDash site, the line "Your articles stay as they are; this changes the design and
    pages only", because article content lives in EmDash and is not part of a version.
- **Action:** **Go Back to This Version**. There is no confirmation dialog: going back is itself
  reversible, and §4 explains how. Errors use owner language (see §5).

Copy follows decision D1 and the owner-vocabulary lint
(`scripts/check-localization-catalog.sh`). It uses "version", "published", "go back", "pause"
and page names, and never "commit", "deployment", "rollback" or "Worker".

### 3. Going back

1. **Pause background publishing** (§4) first, so no debounced publish can land in the middle
   of going back or right after it. Going back takes several API calls, and on a Static Assets
   site an assets upload as well. The pause is persisted, so it survives a relaunch. If going
   back fails, the queue returns to its earlier state (paused or not).
2. Check that the chosen version is still within the 100 most recent and not deleted. If not,
   remove it from the list, say so, and return publishing to how it was before step 1.
3. **Make a new version from the chosen one, keeping today's secrets**, rather than putting the
   old version itself live. Read the chosen version's code
   (`GET …/workers/scripts/{name}/content/v2?version={id}`) and its bindings and compatibility
   settings (`GET …/versions/{id}`). Upload them with the secret bindings left out and
   `keep_bindings: ["secret_text", "secret_key"]`, so Cloudflare carries the current secrets
   over. Runtime settings map as measured in "Spike: going back on a configured site".
   A name that was plain text then and is a secret now would be both sent and kept, which
   Cloudflare refuses ("the site's settings have changed"). A name that was a secret then and
   isn't one now would leave the old code without it, so the read-back check also requires every
   secret the chosen version had, and stops going back if one is missing. The new version's own
   message says it's a copy; "Went back to…" goes on the deployment, so a copy that is never
   put live doesn't claim the site went back. The app
   never sends or needs secret values.
   The static files come from the chosen entry's `assetManifest`: open an assets upload session
   (`POST …/workers/scripts/{name}/assets-upload-session`) with that manifest, and put the
   completion token it returns in the upload's `assets` metadata.
   - **Upload:** the versions upload (`POST …/workers/scripts/{name}/versions`), then
     `POST …/deployments` at 100%. Measured: the versions upload honours `keep_bindings`, and the
     deploy needs no `force`. Both calls also carry the
     `"workers/message": "Went back to the version from <time>"` annotation the
     [Deployments API](https://developers.cloudflare.com/api/resources/workers/subresources/scripts/subresources/deployments/)
     documents. The spike sent it, but didn't read it back.
   - **Alternative:** the script upload (`PUT …/workers/scripts/{name}`), which makes the version
     and deploys it in one call. Also measured to keep the newest secrets, but it can't separate
     the upload from the switch.
   - **If Cloudflare asks for files** (the session's `buckets` aren't empty), it no longer holds
     some of the chosen version's files: the manifest was verified at publish (§1), so it can't
     be drift. The app then builds the version again (#2483, owner decision 2026-12-24), as it
     does when Cloudflare no longer has the version at all:
     - The build is of the entry's `sourceCommit`, in a checkout of its own in the container
       (`PublishCheckout.Earlier`). `Source/` isn't touched.
     - The packages are the ones installed today, so the checkout keeps today's `package.json`,
       lockfile and tool settings. It also keeps today's `scripts/`, `src/lib/`, `worker/` and `utm-codes.json`
       (which the Worker imports), and an EmDash site's other app-owned files, because the app pins
       them (#1958) and the Worker and its settings are today's. So the pages can differ a little
       from the ones first published.
     - It is a publish like any other (`EarlierVersionRebuild`): the pre-deploy check runs and can
       refuse it, `cf deploy` puts it live, and the history gets a `wentBack` entry with a manifest
       of its own. Cloudflare keeps the Worker's secrets. The `/.well-known/` check compares that
       version's files with the routes of the Worker that is live, so a file can't hide one. If
       Cloudflare doesn't show the new deployment yet, the entry is made without it: the history
       must know that the live version isn't the current work, or Resume Publishing wouldn't ask.
     - The owner can close the sheet, the window or the app meanwhile. A failure shows the sheet
       again. The saved pause says that it belongs to a go-back, so when the site opens next, it
       ends unless the history shows that the go-back happened.
     - Nothing is asked first, because going back can be undone. The sheet says that the version is
       being built again and that its pages can look a little different, and the live row says so
       for as long as that build is live (`EarlierVersion.isRebuilt`).
     - It needs the site's preview running and no backup or site check at work. An entry without a
       `sourceCommit` can't be built, and gets the "no longer kept" messages (§5).
   - **Not a fallback: re-sending values.** The app does hold the ActivityPub signing key and
     the publish token in `SecretStore` (`ActivityPubKeyProvisioning`), but not every secret: some
     are set outside the app (e.g. IndieAuth's). Copying held values into an upload would make
     correctness depend on that partial set, so the design doesn't do it.
4. On success, record a history entry with `origin: wentBack` and `restoredFrom` (§1), and
   update `lastPublished` and the status (§4).

A plain rollback to the old version was measured and rejected for step 3. If a secret changed
since that version (the ActivityPub keys or the publish token, #2168), it is refused without
`force`. With `force`, it brings back keys that may since have been revoked or rotated. And
while it is live, every secret edit (error 10215) fails, including the app's own provisioning.
A new version built from the old one has none of these problems. The newest version is the live
one again, so later publishes and secret edits work as usual.

Going back changes **only the live site**. The site's own files (`Source/`, the git repository)
still hold the newer work. That is deliberate: #72 makes git the source of truth, and silently
rewriting the owner's files to match an old publish would lose work. Section 4 is where the
owner decides what happens to that newer work.

### 4. Paused publishing, and resuming

- **Queue.** `InvisiblePublishQueue` gains a persisted `paused` state, stored next to its
  existing `Config/invisible-publish-queue.json`. While paused, `recordEdit()` only marks that
  changes are waiting. It never starts a debounce, and coming back online or `retryPending()`
  doesn't publish either.
- **Status.** `PublishStatus` gains `paused`. The toolbar word reads **"Publishing paused"**,
  with a neutral tone and the `pause.circle` symbol. VoiceOver announces it through the existing
  announcement rules. The popover says "Your site is showing the version from <time>. New
  changes won't be published until you resume." and offers **Resume Publishing…** and
  **See earlier versions**.
- **Resume asks one question**, phrased about the site rather than files ("The app advises; it
  does not delegate the decision"). It appears only when there is newer work than the live
  version; otherwise resuming just resumes:
  > Your site is showing the version from Tuesday. You have newer changes that aren't on it.
  > - **Publish My Newer Changes**: the newer work goes live and replaces Tuesday's version.
  > - **Keep Tuesday's Version and Edit From There**: your pages go back to how they were on
  >   Tuesday, and publishing resumes from there. Your newer changes stay in the site's
  >   history and can be brought back from Earlier Versions.
  > - Cancel
- **Publish Site asks the same question** while publishing is paused after going back (#2486,
  owner decision 2026-12-21), so one click can't replace the version the owner went back to.
  "Publish My Newer Changes" then runs that publish. With no newer work, or after a plain pause,
  Publish Site publishes at once. While a sheet is open on the window (ending an A/B test, a new
  link post), the question waits until the sheet closes, and going back again drops it. Starting an A/B test needs its publish to finish, so
  its sheet says to use Publish Site first instead.
- **Siri, Shortcuts and AppleScript** publish through the site's open window, without showing
  anything in it (#2604, #2616). By the same rule,
  Siri and Shortcuts say in their confirmation that the site is showing an earlier version and
  that publishing replaces it. AppleScript stops with an error instead, since no one may be there
  to answer. Such a publish is recorded in the publish history like any other, so the site no
  longer counts as showing the earlier version. It leaves automatic publishing paused, so the
  pause ends only when the owner ends it in the app.
- **"Keep … and edit from there"** makes a **new** git commit whose files match
  the `sourceCommit` the `wentBack` entry copied from the version it `restoredFrom`, then publishes normally. It never rewrites
  history, so the newer work remains recoverable (#72). It appears only when that entry has a
  `sourceCommit`.
- **Going forward again.** The version that was live before going back stays in the list, so
  "Go Back to This Version" on it undoes the go-back, again with no confirmation. Like any go-back,
  this makes a new version from that row (§3) rather than putting the old one live, and "Live now"
  moves back to that row. **Edit ▸ Undo
  Go Back** offers the same while the sheet is open, as Mac Undo conventions expect.
- **Manual pause.** **Website ▸ Pause Automatic Publishing** and **Resume Publishing** (one
  item that names what it will do, after Publish Site…) are available at any time, not only
  after going back. The pause is per site. This gives owners a way to hold publishing
  while they make a set of related changes.

### 5. Failures, in owner terms

| Cause | What the owner sees |
|---|---|
| Offline | "Going back needs an internet connection." The button is disabled, and it re-enables when the connection returns, the same rule as `waitingForConnection`. |
| Version past retention | The row is not listed. If it is chosen just as it expires, it is built again (below). Without a `sourceCommit`: "That version is no longer kept. Choose a more recent one." |
| Cloudflare refuses (Durable Object change, missing storage binding) | "This version can't be restored because your site's settings have changed since then." The details go to the Debug pane (Logs are sacred). |
| Cloudflare answers 10220 ("a secret has changed") | Never expected, because §3 doesn't roll back. It means the app sent the wrong request, so it is logged as an internal error: the generic "Going back didn't work. Your site is unchanged." with the details in the Debug pane, not the "settings have changed" copy, which would hide the bug. |
| An older version is live outside the app (someone rolled back in Cloudflare's dashboard), so secret edits fail with 10215 | The app notices that the live version isn't the newest one, both at publish and when provisioning's `wrangler secret put` fails with 10215, and shows the site as gone back: the status reads "Publishing paused" and the list marks the matching row "Live now". Going back to that row through §3 makes the newest version the live one again, so provisioning works afterwards. |
| Cloudflare no longer has the version, or some of its files (§3) | The version is built again. The sheet says so while it runs and afterwards. |
| The same, and the entry has no `sourceCommit` | "That version's pages are no longer kept. Choose a more recent one." The live site is unchanged, and publishing returns to how it was before. |
| The same, and the site can't be built right now | "Anglesite has to build that version again, and it can't do that right now. Wait until your site's preview is showing and any backup or site check has finished, then try again." |
| The pre-deploy check refuses that build | "That version didn't pass the checks that run before every publish, so it can't go live again. Your site is unchanged." The findings go to the Debug pane. |
| That build or its publish fails | "Cloudflare no longer has that version, and building it again didn't work. Try again, or choose a more recent one." |
| Sign-in expired | The existing sign-in flow, then retry. |
| A publish is in progress | Wait for it, then go back. The queue serializes them. |

### 6. Accessibility

Going back is reversible from the same place it started, so SC 3.3.4 is met without a
confirmation step. The sheet is fully keyboard-operable: a list with arrow keys, then Return on
the action. Every state change ("Went back to Tuesday's version", "Publishing paused") is
announced through `PublishStatus`'s VoiceOver rules, except "Publishing resumed", which is
announced the moment the owner resumes rather than after the next publish. Times are shown
relatively and spoken absolutely ("Tuesday, December 1 at 3:12 PM").

## Implementation slices

1. **History.** Add `--tag`/`--message` to the deploy, read the version and deployment after
   each publish, and write `Config/publish-history.json` with each publish's verified asset
   manifest (§1). It is `AnglesiteCore` plus one template script (`scripts/asset-manifest.ts`),
   tested against recorded API responses and a wrangler fixture. It is useful on its own:
   Cloudflare's dashboard becomes readable. The script lands first, on its own (#2335); the
   wiring follows (`PublishHistoryRecorder`, called from `CloudflareDeployTarget.publish` on
   every Cloudflare path, so a provision or EmDash publish is recorded too). Recording never
   fails a publish: each problem is logged and the entry is kept with what is known. It runs
   inline, during "Finishing up…", because the next publish's message reads the history it
   writes: usually one deployments read and one upload-session check, and at most three
   retries with 1 s, 2 s and 3 s back-off when Cloudflare doesn't show the new version yet. The
   version is matched by the `Current Version ID` wrangler prints, so a stale read of the
   previous publish is never recorded as this one.
2. **Pause.** Add the queue `paused` state, `PublishStatus.paused`, the menu items and the
   popover actions. This also needs no Cloudflare work. Until slice 3, the popover offers only
   **Resume Publishing** (no ellipsis: with nothing gone back to, resuming never asks), and
   "Waiting to publish" changes its Differentiate Without Color symbol to `hourglass`, so
   `pause.circle` means paused only. A publish already running when the owner pauses finishes;
   a success then settles on paused.
3. **Go back.** Add the new-version upload and the deployments `POST` (§3), the Earlier Versions
   sheet, the error mapping and the Undo. On a Static Assets site, only versions published
   after slice 1 can be gone back to. The engine (`PublishGoBack`, `AnglesiteCore`) lands
   first, tested against the responses recorded in "Spike: going back on a configured site";
   the sheet, menu item and Undo follow. In the sheet, the rows and "what going back changes"
   come from `EarlierVersions` (`AnglesiteCore`); page names come from routes (`/our-menu/` →
   "Our menu") until pages have titles to hand. Undo Go Back goes back to the row that was live
   and is offered only while the sheet is open; it has no Redo, since going back again from
   the list does the same. Offline shows the §5 message after the attempt rather than
   disabling the button ahead of it. Before deploying, the engine reads the new version
   back and compares its code, runtime settings and bindings with the chosen one's (secrets
   and `last_deployed_from` aside). Anything the copy didn't carry stops it before it goes
   live, and the details go to the log.
4. **Resume decision.** Add the resume question and "Keep … and edit from there", the new git
   commit restoring `sourceCommit`. `ResumeDecision` (`AnglesiteCore`) asks only when the newest
   history entry is a go-back and the site's files differ from its `sourceCommit` (or that
   couldn't be checked). A plain pause resumes as it paused. `SourceRestore` writes the earlier
   commit's files over the current ones and commits them on top, in-process (the sandbox can't
   run `git`). Uncommitted changes from another app (#2244) are committed first, on their own, so
   they stay in the history too. The preview catches up with `syncFromHost`, and resuming then
   publishes the site's files even if no edit was waiting. "Publish My Newer Changes" does the
   same without restoring. The version is named by weekday within the last week and by date
   before that.

Each slice ships behind the previous one. Slices 1–2 carry no risk to a live site.

## Spike: secrets and variables on going back

Measured 2026-12-07 on a throwaway Worker (`PLAIN` plain-text variable, `SECRET` secret,
deleted afterwards), through the API the app would use:

| Step | Live Worker sees |
|---|---|
| Version 1 live | `PLAIN=v1`, `SECRET=s1` |
| Both changed, version 2 live | `v2`, `s2` |
| Roll back to version 1 | **refused**, 10220: "A secret has changed since this version was active … add a ?force=true query parameter" |
| Roll back to version 1 with `?force=true` | `v1`, **`s1`** |
| Secret edit while version 1 is live | **refused**, 10215: "the latest version of your Worker isn't currently deployed" |
| While version 1 is still live, a script upload (`PUT …/scripts/{name}`, deploys at once) with `PLAIN=v3` and `keep_bindings: ["secret_text"]` | `v3`, **`s2`**: the newest secret, not the restored one |
| Versions upload (`POST …/versions`) of version 1's code and variables plus `SECRET=s2` sent explicitly, then deployed at 100% without `force` | **`v1`, `s2`** |
| Secret edit afterwards | works (`s3`) |

Version 1's code was readable with `GET …/content/v2?version={id}`. Secret values can't be
read back, which is why §3 keeps them with `keep_bindings` rather than sending them.

## Spike: static assets

Measured 2026-12-08 on a throwaway Static Assets Worker (one page, `PLAIN`, `SECRET`, deleted
afterwards). Its files went through the assets upload API, keyed by `{hash, size}`:

| Step | Result |
|---|---|
| Version 1 live: page "v1", `PLAIN=v1`, `SECRET=s1` | served as published |
| Version 2 live: page "v2", `v2`, `s2` | served as published |
| `GET …/versions/{v1}` | code, bindings and `assets` config (`serve_directly`, `base_path`) only: **no manifest, no file list** |
| New assets upload session with version 1's manifest, as the app kept it | `buckets: []`: Cloudflare still held every file, so **none was re-sent** and the session returned its completion token directly |
| Versions upload (`POST …/versions`) of version 1's code, `PLAIN=v1` and that token, with **no** secret binding sent and `keep_bindings: ["secret_text"]` | accepted; the new version lists `SECRET` |
| Deploy it at 100%, no `force` | page **"v1"**, `PLAIN=v1`, `SECRET=`**`s2`** |
| Secret edit afterwards | works (`s3`) |

The session ran minutes after version 2 replaced version 1, so it shows that files survive a
newer publish, not how long they survive (open question 1).

One limit was in this test environment only: its network proxy injects the API token on
`api.cloudflare.com`, which replaces the one-time upload token. The file uploads therefore went
to the upload service's own host (`api.workers.cloudflare.com/assets/public/upload`), which
Cloudflare's 401 names. The app and wrangler talk to Cloudflare directly and aren't affected.

## Spike: going back on a configured site

Measured 2026-12-08 on a throwaway Worker deployed by the template's pinned wrangler with the
settings an Anglesite site uses: `run_worker_first` routes, `html_handling`,
`not_found_handling = "404-page"`, `nodejs_compat`, a KV namespace, a plain-text variable, a
secret and observability (all deleted afterwards). D1 was left out: the account was at its
database limit.

| Step | Result |
|---|---|
| `GET …/versions/{v1}` | `resources.script` (`etag`, `handlers`, `last_deployed_from`), `resources.script_runtime` (`assets`, `compatibility_date`, `compatibility_flags`, `usage_model`) and `resources.bindings`. **Observability isn't versioned.** |
| `GET …/content/v2?version={v1}` | multipart, parts in no fixed order (`worker.js.map` first); the `cf-entrypoint` header names the main module |
| `script_runtime.assets` as read | adds read-only `static_routing` and `serve_directly`, and names the route list `raw_run_worker_first`. Sent back as read, **the routes were dropped** |
| Upload with `raw_run_worker_first` sent as `run_worker_first`, the two read-only fields left out, secrets kept with `keep_bindings` | read back identical to v1: script etag, runtime settings and bindings, plus today's `SECRET` |
| Deploy at 100%, no `force` | pages "v1", 404 page "v1", `/x/*` reached the Worker with `PLAIN=v1`, `SECRET=s2`, KV and `nodejs_compat` working; the deployments list shows the "Went back to…" message |

Each secret edit also makes its own unlabeled version and deployment. The Earlier Versions
list never shows them: it is built from the app's own publish history (§1), not Cloudflare's.

## Open questions

1. **How long Cloudflare keeps an old version's files.** *Resolved 2026-12-24 (owner, #2483): it
   doesn't matter, because a version whose files are gone is built again* from its `sourceCommit`
   (§3). The spike showed that files survive a newer publish, not for how long.
2. **What counts as "changed pages"** for a site whose pages render on request (EmDash).
   *Resolved 2026-12-21 (owner, #2484): nothing page by page.* Those sites show "Design or code
   changed" instead of a page list (§2).
3. **Retention wording.** *Resolved 2026-12-21 (owner, #2485): "You can go back to your last 100
   publishes."* Cloudflare also keeps versions for 30 days, but the app's own list
   (`PublishHistoryStore`) keeps only the 100 most recent publishes, so a rule that names a month
   would be wrong for a site that publishes more than 100 times in one.
4. **Manual pause scope.** *Resolved 2026-12-08 (owner): per site.* The pause lives in each
   site's `Config/invisible-publish-queue.json`.
