# E2E Acceptance — Part 4: Publish to Cloudflare (no custom domain)

**Sequence:** Part 4 of 5 — requires Part 3's exit state (edited site, preview ready).
**Scope:** first deploy of the site to Cloudflare on the `*.workers.dev` subdomain only — the "Set this up later" domain path. Custom-domain attach, Harden, and Domain wizards are out of scope.

## Landed blockers (code fixes in; this run still owes manual verification)

Two app-side gaps used to mean a freshly scaffolded site couldn't complete this journey without manual intervention. Both now have code fixes on `main` — this Part 4 run still needs to execute and confirm the acceptance matrix below (case 6, 8, 11 in particular) against a real deploy:

1. **#701 — no wrangler config is materialized.** Fixed: `SiteScaffolder` now writes `Source/wrangler.toml` at scaffold time via `WorkerComposition.generateWranglerToml`, with a per-site-unique `name` (the same slug the wizard's uniqueness check runs against) and `CF_PROJECT_NAME` recorded in `.site-config`. The old `worker/wrangler.toml.template` (with its unsubstituted `{{SITE_NAME}}`) has been removed — it's superseded, not rendered.
2. **#702 — `SITE_URL` is never written by the app deploy.** Partially fixed: `DeployCommand.deploy` now persists `SITE_URL` into `.site-config` after a successful deploy (skipped when a custom `DOMAIN`/`SITE_DOMAIN` is already set). Because `dist/` is built *before* the URL is known, a site's **first** deploy still ships with the `https://example.com` placeholder — every deploy after that carries the real host. Case 8 should be re-run against a second deploy to see the corrected canonical URLs.

## Purpose

Verify the deploy pipeline end-to-end: readiness gating, first-run Cloudflare sign-in, build → pre-deploy scan → `cf` inside the container, the no-override blocked path, and a live `*.workers.dev` site surfaced in the deploy drawer.

## Preconditions

- Parts 1–3 passed on the same site; preview `.ready` (deploy runs **inside** the container — it is a hard dependency).
- A Cloudflare account the tester controls; **no** Cloudflare sign-in or token in Keychain and no `CLOUDFLARE_API_TOKEN` in the environment (fresh-state reset).
- Network access from the guest.

## Acceptance Matrix

| # | Case | Result | Notes |
|---|---|---|---|
| 1 | Deploy affordance gating + tooltips |  |  |
| 2 | Sign in with Cloudflare: happy path |  |  |
| 3 | Sign in with Cloudflare: failure + cancel semantics |  |  |
| 4 | Deploy progress drawer |  |  |
| 5 | Blocked deploy: no override |  |  |
| 6 | Success: live workers.dev URL |  |  |
| 7 | Completion notification (quiet) |  |  |
| 8 | Published-site content sanity |  |  |
| 9 | Re-deploy idempotence |  |  |
| 10 | Negative: container stopped / `cf` failure |  |  |
| 11 | Second-site subdomain uniqueness |  |  |

## Test Cases

### 1. Deploy affordance gating + tooltips

- Toolbar **Publish Site** (paperplane, prominent, paired with the health badge) and **Website ▸ Publish Site…** (⇧⌘P) are enabled only when: site valid, preview runtime ready, and no backup/audit in flight.
- Stop the dev server → Publish Site disables with tooltip "Open the preview first to start the runtime before publishing". Restart it before continuing.
- The button is labeled **Publish Site** ("Publish" is the owner-facing verb per #334; the private copy of a site is **Keep a Copy on Cloudflare…** (Part 5), and "deploy" survives only in the debug pane and logs).

### 2. Sign in with Cloudflare: happy path

Click Publish Site with no stored Cloudflare sign-in, on a site that has never been published.

Expected:

- The setup wizard opens at **Cloudflare Account**, with six steps on the left. After the sign-in it goes on: **Title and Language**, **License**, **Publish**. **Publish Site** there closes the wizard and starts the deploy. After the first success the wizard comes back at **Address**.
- **Finish Later** at any step closes it, and nothing is published. **View ▸ Show Setup Tasks ▸ Continue Setup…** opens it at the step that is left.

Then sign out in **Settings ▸ Hosting**, and click Publish Site again, on the published site.

Expected:

- The deploy parks and the **"Connect to Cloudflare"** sheet appears. It gives the reason ("Publishing needs a one-time sign-in to your Cloudflare account."), says what Anglesite uses the access for, and has **Cancel** and **Sign in with Cloudflare**. It has no field for a token.
- Click **Sign in with Cloudflare**: the system's sign-in window opens at Cloudflare. Approve the access there. Then the sheet shows a green **"Connected to <account>"** and closes, and **the parked deploy starts by itself** (no second Publish click).
- The sign-in is written to Keychain **only after** Cloudflare accepts it (check Keychain afterwards); no part of it appears in any log line.

### 3. Sign in with Cloudflare: failure + cancel semantics

- Close Cloudflare's window, or decline the access on its page → the sheet stays open with no error, Keychain is untouched, and **Sign in with Cloudflare** works again.
- (Simulate offline) → the sheet stays open with a red message, and Keychain is untouched. Record the text.
- Leave Cloudflare's window open for more than 20 seconds → the sheet says "Still waiting for Cloudflare" and how to try again.
- **Cancel in the sheet while a sign-in is in flight** → the sheet closes, and no deploy may launch afterwards, even if that sign-in later succeeds (the specifically-tested race). Click Publish Site again: the sheet comes back.

### 4. Deploy progress drawer

On a running deploy, the slide-up drawer shows in order: **"Building site…"** → **"Running pre-deploy checks…"** → **"Deploying to production…"** → **"Finishing up…"**, with a live monospaced log tail (stderr in red, auto-scroll), a spinner header, and Dock-icon determinate progress. Deploy, Backup, and Audit remain mutually exclusive while running; double-clicking Deploy is a no-op.

### 5. Blocked deploy: no override

Seed a violation — e.g. paste a real-looking email address into page copy (PII scan) — and deploy.

Expected:

- The pipeline stops after the scan; **`cf` never runs**.
- The blocked sheet says **"Nothing was published — your live site hasn't changed, and your edits are saved."**, lists each finding in owner terms (e.g. "A personal email address", with the page it's on such as "On /contact/") and keeps the scan's file paths and suggested fix under **Show Details**, and offers **only "OK"** — there is no bypass/override control anywhere (hard product rule, #2211).
- Remove the violation, redeploy → scan passes. Non-blocking warnings (e.g. OG-image absence) appear in the warnings section without stopping the deploy.

### 6. Success: live workers.dev URL

Expected on completion:

- Drawer header becomes the deployed URL — shape `https://<name>.<account>.workers.dev` — subtitle "deployed in N.N s", with **Copy URL**, a ShareLink, and **Open in browser** (opens the default browser at the live site).
- The drawer **never auto-dismisses**; it closes only via **Dismiss**.
- Edge case to note: if `cf` exits 0 but the URL can't be parsed, the app reports "Anglesite couldn't confirm this publish went through" — a deploy may be live despite this error (parser fragility, see overview).

### 7. Completion notification (quiet)

A deploy-finished notice arrives **provisionally** in Notification Center — no permission dialog is ever raised. Honors the General "Notify when site operations finish" toggle.

### 8. Published-site content sanity

Visit the live URL in a browser:

- Homepage shows the Part 3 edits (headline, image); `/about` and `/blog/` (with the Part 3 post) render; `/rss.xml` serves.
- No dev-only surfaces: `/keystatic` must not exist in production output.
- Canonical URLs / feed self-links reference the deployed host — **expected to still show `https://example.com` on the first deploy** (the `SITE_URL` fix persists post-deploy, so `dist/` is built before it's known); re-check after a second deploy, which should carry the real host. Record actual values either way.
- The health badge reflects the passed scan ("Ready to deploy" green after a recheck).

### 9. Re-deploy idempotence

Make a small visible edit (Part 3, case 3 style), deploy again.

Expected: no sign-in sheet (Keychain hit); same URL; the edit is live after completion; drawer state from the prior run (logs, milestone) fully resets.

### 10. Negative: container stopped / `cf` failure

- Stop the dev server and attempt Site ▸ Deploy: it must refuse/disable rather than attempt a host-side deploy ("Container isn't running — open/start the site's preview first." if it reaches exec). There is **no host fallback** (host Node is retired).
- Force a `cf` failure (e.g. revoke Anglesite's access in the Cloudflare dashboard, then deploy): drawer shows "Deploy failed" + reason, red stderr lines, a **Copy log** button, and the on-device AI failure summary labeled "AI summary — verify against the log below" (summary is device-gated; its absence on non-AI hardware is not a fail).
- Turn off the Mac's network, then publish a site that was never published: the drawer says that Anglesite couldn't check if another site on the Cloudflare account has this site's name, or that it couldn't reach Cloudflare. It shows **no** AI summary, because no tool ran.
- Put a mistake in a page's code (e.g. an unclosed `{`), then publish: the drawer says that Anglesite couldn't build the site. The AI summary, if there is one, is about the build and names no other step.

### 11. Second-site subdomain uniqueness

Create a second site (Part 2 abbreviated) and deploy it.

Expected: it must land on a **different** workers.dev subdomain than "QA Bakery" — not overwrite it. With the current placeholder/template gap, two sites sharing a hand-copied config name **will** clobber each other; this case is the acceptance test for the wrangler-config fix (per-site unique `name`).

## Run closeout

- File the evidence (matrix, timings, URL, screenshots) on the tracking issue for this run, #706.
- On full PASS: close #586, #491, and #656 with links to the Part 3 evidence; report Part 4 results on #701 and #702.
