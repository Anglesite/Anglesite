# EmDash sites: a separate, server-rendered site kind

**Date:** 2026-09-28
**Status:** current
**Issue:** #2050 (related: #2051, #2052, #2053; precedent: #72, #799)

## Context

"Decision D1/D4/D5" below refers to the owner decisions in the
[2026-09-08 product direction review](2026-09-08-product-direction-review-decisions.md): D1
(Anglesite manages infrastructure; the owner never adjudicates git or infra), D4 (the block editor
is the only editing surface) and D5 (the pre-deploy gate is pinned and cannot be bypassed).
Unprefixed "D1" and "R2" are Cloudflare's database and object storage.

A writer-heavy team (the motivating case is a local news outlet) needs browser logins, roles,
drafts, review and scheduling for a dozen writers, none of whom should need a Mac, the app, or
git. [EmDash 1.0](https://blog.cloudflare.com/emdash-cms-plugin-registry/) (MIT, Astro-based,
Workers + D1 + R2, runs the Cloudflare Blog) provides that. #2050 proposed letting a site hand
some of its collections to EmDash, and posed two options:

- **A — Git mirror.** An EmDash publish triggers an export (Portable Text → Markdown +
  frontmatter). The export is committed to `Source/`, and the site builds from `glob()` as today.
- **B — Live source.** The build reads EmDash's API through an Astro content-layer loader.

The owner decided four things on 2026-09-28:

1. **No hybrid sites.** A site is either an Anglesite site or an EmDash site. A news site
   publishing dozens of illustrated articles a day quickly grows too large for the git-backed
   model. Per-collection mixing, and any continuous content export into `Source/`
   ([§C.1](../superpowers/specs/2026-07-17-blog-markdown-editor-publishing-design.md#c1-invariant),
   [§C.4](../superpowers/specs/2026-07-17-blog-markdown-editor-publishing-design.md#c4-the-cms-data-path-per-site-worker-users-cloudflare-account)),
   would carry that volume into the repo.
2. **EmDash sites are server-rendered.** A static bake that rebuilds every page per publish only
   moves the growth problem from repo size to build minutes.
3. **Decision D5's gate is re-scoped** to fit a site with no complete build output (§ Gate below).
4. **Both provisioned and bring-your-own EmDash are supported** (decision 7 below).

Option A is rejected (git as the build input is the growth problem), and so is the static-bake
form of option B.

## Decision

1. **Site kind is chosen once, for the whole site.** When a site is created, it is either an
   **Anglesite site** or an **EmDash site**:
   - An **Anglesite site** is today's model: git-backed files, or the self-hosted §C.4 CMS mode.
   - An **EmDash site** takes *all* of its authored content and media from EmDash.

   Collections are never split between sources. The kind is identity-level, recorded in the
   package marker (`Info.plist`) rather than `Config/settings.plist`, so a clone or import reads
   it back unambiguously. Changing kind is a migration (export from one, import into the other),
   not a toggle.

   The key is `AnglesiteSiteKind` (`anglesite` | `emdash`), modelled by
   `AnglesitePackage.SiteKind`. A marker with no key is an Anglesite site, which covers every
   package made before site kinds existed. EmDash markers are stamped `AnglesiteFormatVersion` 2,
   and Anglesite markers stay at 1. A build that predates site kinds (and ignores unknown keys)
   therefore keeps opening Anglesite sites normally. It opens an EmDash site read-only, through
   the existing too-new path, instead of treating its content as git-backed and deploying a
   static build over it. A kind this build doesn't recognise also opens read-only. The app's
   `Info.plist` editor exposes only the site title, so the kind can't be edited in-app.

   New Site offers an EmDash site only as the **Newsroom** starter (owner decision 2026-12-31). Every
   other starter, and the blank site, is an Anglesite site. Until then the window asked each owner
   **Writers: Me, in Anglesite / A team, in EmDash** before anything else. Most owners had no reason
   to answer that, they couldn't change the answer later, and "A team" also described a few people who
   share a small site. The starter says who it is for: several writers who sign in with a browser, and
   many articles a day. A search for "news" or "newspaper" shows it, but chooses a starter for one
   writer, so an owner gets an EmDash site only by choosing Newsroom (`NewSiteWizardModel.Choice`
   sets `NewSiteDraft.siteKind`). An EmDash site is scaffolded without the template's starter
   entries (`EmDashScaffold`), per decision 2. It publishes only as its EmDash Worker (decision 7):
   `DeployCommand` refuses any target whose `rendersOnServer` doesn't match the site's kind
   (`SiteEditingSurfaces.deployRefusal`), because a static build would replace the live site with
   one that has none of its articles.
2. **In an EmDash site, EmDash is canonical for content and media.** The app never copies
   articles or artwork into `Source/`. Git holds only what the site *is* (theme, templates,
   configuration the template reads). By the
   [file-ownership test](2026-09-08-site-file-ownership-classification-decision.md), it stays a
   correct description of the site whatever the content volume.
3. **Media stays in EmDash's R2.** The site references it by URL. It is never localized into
   `Source/` or into the build output.
4. **EmDash sites are server-rendered.** The site runs as Astro SSR on Workers against EmDash,
   using KV / Workers Cache (how the Cloudflare Blog runs). Pages that don't depend on content
   (`/.well-known/*`, `robots.txt`, `rsl.xml`, static pages) stay **prerendered**, so they remain
   files the deploy gate can scan. Corrections and retractions take effect when the cache is
   purged on publish or unpublish.

   The cache is [Workers Caching](https://developers.cloudflare.com/workers/cache/), and only on
   accounts on the Workers Paid plan (#2116, owner decision 2026-10-01). It bills every request
   to the Worker, static files included, so on the Free plan it would only use up the daily
   request limit sooner. Anglesite can't read an account's plan with the token it holds, so
   Publish Site asks the owner once, in cost terms (`EmDashWorkersPlanSheetView`), and records
   the answer in `SiteSettings.emdashWorkersPaidPlan`; the Website inspector's Workers Paid plan
   toggle changes it later, from the next publish on. A connected install with a `LOADER`
   (a Paid-plan feature) records it without asking, and a background publish never asks and
   leaves the cache off. `EmDashWorkerConfig` writes `[cache] enabled` from the answer, and the
   overlay's `astro.config.ts` gives Astro `cacheCloudflare()` only when that table is `true`,
   since with a provider EmDash purges on every publish. The article pages set EmDash's tags plus
   a one-hour max-age, and only for a page that renders, so a 404 is never cached. Astro adds
   cache headers after middleware returns, so the render backstop opts a page it withholds out of
   the route cache (`cache.set(false)`). Otherwise the 503 would reach the cache as `public`.

   The template's EmDash overlay ([`Resources/Template/emdash/`](../../Resources/Template/emdash/))
   is how a new EmDash site gets this. `EmDashScaffold.applyTemplateOverlay` renames the
   template's `astro.config.ts` to `astro.anglesite.config.ts` and copies the overlay on top. The
   overlay's config adds the Cloudflare adapter and the EmDash integration (D1 `DB`, R2 `MEDIA`)
   and keeps Astro's default static output, so only routes that opt out render on request: the
   article index and article pages, rendered from EmDash's `articles` collection with the
   template's h-entry markup; the routes that list articles (the site and article feeds, the
   article sitemap and the tag pages, #2133), with the template's renderers; and EmDash's own
   admin and API. `/sitemap.xml` is a prerendered index of the article sitemap and of the
   template's page sitemap (`sitemap-pages.xml`). A page rendered in the Worker has no site files,
   so the overlay's config captures `.site-config` and `utm-codes.json` into the server bundle for
   `readConfig` and `readUTMCodes`. `seed/seed.json` maps that
   collection's fields onto Anglesite's `articles` type. The overlay brings its own
   `package.json` and lockfile (the extra packages are approved for EmDash sites only), and
   dependency sync tracks it for EmDash sites. The Worker config stays out of `Source/`:
   provisioning writes it into `Config/`.

   The overlay's code and routes are app-owned on an existing EmDash site, like the template's
   `scripts/` and `src/lib/` (#2177, owner decision 2026-10-30). These are everything under the
   overlay's `src/`, its `astro.config.ts`, its `tsconfig.json`, and the template's `worker/`
   that its entry imports. (`tsconfig.json` joined the set on 2026-12-01, #2259: it decides which
   program type-checks `worker/`, so the two have to reach an existing site together. A site
   whose copy is the one the app shipped is refreshed without a notice; one the owner edited is
   restored and reported. Accepted trade-off: an owner who added their own `paths` aliases or
   similar to `tsconfig.json` loses them, and `astro check` then fails in the files of theirs
   that used them.)
   `TemplateScriptsManifest.appOwnedFiles` maps each from its template path to its site path.
   Site-open sync keeps them current, and the deploy gate pins and restores them, so an owner's
   edit to one is replaced on publish. The overlay's own routes under `src/pages/` (articles,
   feeds, sitemaps, tags) are therefore the app's. Pages the overlay doesn't supply, the
   layout and the theme stay the owner's. A restore is reported when the site opens, in the
   same notice as a restored script ("Restored, because this copy had been changed: Article
   pages…").
   - A file a later overlay (or template) drops is removed from an existing site when it
     opens, if the site's copy is still the app's, and the removal is committed (#2179). A
     dropped file the owner had changed stays, as theirs: the app stops keeping it, and the
     notice says so ("Kept as yours…"). A rename is a drop plus a new file. A file the
     template still ships but no longer counts as the app's is kept and released, never removed;
     nothing is removed under a template root that wasn't read (`scripts/`, `src/lib/`, the
     overlay's `src/`, `worker/`), or on a site of unknown kind. Known cost: a site opened by an
     older app build removes files a newer build added, and the newer build adds them back, so
     the two builds' updates alternate in the site's history, as refreshes already do.
5. **Portability comes from EmDash, not a git mirror.** EmDash is MIT-licensed and open source,
   and its content lives in the owner's own D1/R2. Leaving EmDash means reading that store
   through EmDash's API or a database dump via the Portable Text rung (#2051), into a new
   Anglesite site. Nothing about portability relies on a continuously growing mirror.
6. **App editing surfaces.** An EmDash site hides the app's typed-content editors entirely and
   offers "Open EmDash" instead. Writers and editors work in EmDash's admin. The block editor
   (decision D4) stays the owner's surface for what git still holds: pages, layout and theme.

   `SiteEditingSurfaces` (AnglesiteCore) maps the site kind to these surfaces. The app reads it
   to disable or hide New Post, New Link Post, collection entries, the typed inspector form,
   Publish Post, Move to Drafts and link capture. `ContentCreationWorkflow` re-checks the
   package marker on every typed-content write, so Shortcuts and AppleScript are refused too.
   Pages, components and the site's h-card are not gated. Website ▸ Open EmDash opens
   `SiteSettings.emdashAdminURL` (https only), which provisioning or connecting EmDash writes.
7. **Two ways to get an EmDash site, one runtime.** Both end in the same shape: an EmDash Worker
   in the owner's Cloudflare account, serving Anglesite's template server-side, with
   `anglesite-gate` registered.
   - **Provisioned.** Anglesite creates EmDash (Worker + D1 + R2) in the owner's account and deploys
     it with the template. The owner never configures it (decision D1). This is the default for a
     new EmDash site.

     `EmDashDeployTarget` (#2103) does this on Publish Site. Before the build it creates
     `<site>-cms` (D1, `DB`), `<site>-cms-media` (R2, `MEDIA`) and `<site>-cms-session` (KV, the
     adapter's `SESSION`). Each is recorded in `SiteSettings.emdashResources` and looked up by name
     before it's created, so an interrupted publish adopts what already exists. It then writes
     `Config/wrangler.toml` (`EmDashWorkerConfig`: `main` is the overlay's `src/worker.ts`, with a
     one-minute cron for scheduled publishing). It pushes `EMDASH_ENCRYPTION_KEY`, generated once
     and held in the Keychain, only when the Worker doesn't already hold one, so publishing from a
     second Mac never replaces the key EmDash's plugin secrets are encrypted with. Provisioning
     comes before the pre-deploy gate because the build needs the ids. A first publish the gate
     refuses therefore leaves the empty resources in place; nothing is published, and the next
     publish reuses them. The container
     stages that config before the build, because the Cloudflare adapter reads it then and copies
     the bindings into `dist/server/wrangler.json`, which `wrangler deploy` follows. After deploy it
     records `emdashAdminURL`, and `emdashD1DatabaseID` is recorded with the database. EmDash
     applies its own migrations on first request, and the owner creates the first account at
     `/_emdash/admin/setup`. The site's social endpoints run in the same Worker (#2162, below).
   - **Bring your own.** The owner connects an existing EmDash install that runs in a Cloudflare
     account they control, through the same token onboarding Anglesite already uses for
     deploys. Anglesite then takes over the site's frontend deploy and registers `anglesite-gate`.
     The install's content, users, roles and other plugins are kept. Before connecting, the app
     says in plain terms that the site's design will switch to the Anglesite theme.

     `EmDashInstallFinder` (#2106) finds installs in the account: a Worker is one when a D1
     database it's bound to holds EmDash's schema (`_emdash_collections`). Its bindings come from
     the Worker's settings, and its plugins from `_plugin_state`. `EmDashConnection` records the
     install's database, media bucket, session store and `LOADER` binding in
     `SiteSettings.emdashResources`, and its Worker name as `CF_PROJECT_NAME`. Publish Site then
     deploys to that same Worker through `EmDashDeployTarget`, creating only a session store if
     the install has none. Publishing to the same Worker keeps its secrets (EmDash's encryption
     key is never overwritten), its custom domains and routes, and so its writers' passkeys.
     Owner decisions (2026-10-01):
     - Marketplace plugins are kept. The template registers EmDash's sandbox runner and exports
       `PluginBridge`, so a Worker with a `LOADER` binding runs them sandboxed. Without one they
       stay off, as they did before.
     - Plugins written into the install's own code are replaced with it. The pre-connect notice
       names them, and the owner confirms or cancels.
     - The owner connects from the New Site wizard. After the Newsroom starter they choose
       "Connect One I Already Have"; the wizard signs in to Cloudflare if needed
       (`EmDashSearchSignIn`, the same credential Publish Site uses), lists the account's
       installs (`EmDashInstallSearch`) and, before creating the site, asks the owner to confirm
       that its design will switch and which plugins will stop. The scaffolder records the
       install (`NewSiteDraft.emdashInstall`) before the site's first commit.
   - **Refused:** installs Anglesite can't deploy to, such as EmDash hosted by a third-party
     platform. Anglesite can't guarantee the gate there, so it offers #2051's import into a new
     site instead.

## Gate: decision D5 re-scoped for server rendering

Today [`pre-deploy-check.ts`](../../Resources/Template/scripts/pre-deploy-check.ts) runs one
scan over the full `dist/` before every deploy. On an EmDash site, articles don't exist at deploy
time, so the gate moves to **wherever content becomes public**. D5's properties are unchanged
across all three layers:
- It is deterministic and has no LLM.
- The check code is pinned by hash.
- The owner cannot override it.
- Failures are shown to the person who can fix them.

**One pinned check module.** The per-document checks are already pure functions of
`(content, file)`: `checkSecrets`, `checkPII`, `checkEmbedMedia`, `checkMixedContent`,
`checkSRI`, `checkExternalLinkRel`, `checkNoRestrictedContentIn*`, and the blocked-script and
blocked-route patterns. Move them into a runtime-neutral module under `scripts/` (no `node:`
imports) so Node and Workers run the *same* code. The module is part of the app-owned
`scripts/` set, so decision D5's hash pin covers it.

| Layer | When | What it scans | Checks | On failure |
|---|---|---|---|---|
| **1. Deploy** (`build:ci`, unchanged entry point) | Before every deploy of code/theme | `Source/` (the existing `--source` sweep), prerendered `dist/` files, and the **server bundle** | Everything today, except that per-article checks apply only to what exists (templates, prerendered pages, bundle). Additionally: the bundle's check module matches the pin, and the publish-gate plugin is registered | Deploy refused (as today) |
| **2. Publish** (`anglesite-gate` EmDash plugin) | `content:beforePublish` and `content:beforeSchedule`, re-run when a scheduled post comes due | The draft's fields: text (Portable Text spans, link targets) and the URLs a page would load | Content checks: secrets, PII, embed-media hotlinks, mixed content, restricted-visibility content. Same severity policy as `build:ci --strict` | Publish cancelled via `{ cancel: true, reason }`, with the reason in writer terms in EmDash's editor |
| **3. Render backstop** (SSR Worker) | Before a rendered page enters the cache | The rendered HTML response | Error-severity checks only: secrets, restricted content, blocked admin routes | Page withheld (not cached, served as unavailable) and the owner is alerted. It fails closed |

**Layer 1 on a server-rendered build (#2055 slice 2).** `pre-deploy-check.ts` recognises the
server layout by any file only a server build writes: the Worker entry
(`dist/server/entry.mjs`), the adapter's `dist/server/wrangler.json`, or the build manifest. A
server build without the Worker entry fails rather than falling back to the static checks. On a
server-rendered build it does the following:
- It reads the public files from `dist/client/` and runs every existing check on them, reported
  under the `dist/…` paths they are served at.
- It runs the secrets check on the server bundle. The PII checks don't run there: the bundle mixes
  the owner's templates with library code, so a match says nothing about the owner's data.
  Owner-authored rendered pages are covered at render time (layer 3).
- It refuses the deploy unless the server bundle was built from the site's pinned
  `scripts/gate-checks.ts` and `scripts/emdash-gate/`, unchanged since the build, and registers
  `anglesite-gate`. Those facts come from `dist/anglesite-build.json`, which the pinned
  `scripts/anglesite-build-manifest.ts` integration writes from the bundler. Each gate source is
  hashed as Vite loads it for the server build. Registration is read from EmDash's compiled
  `virtual:emdash/plugins` module, which carries a descriptor only for each registered plugin.
  The manifest sits outside both `dist/client/` and `dist/server/`, so it is neither served nor
  uploaded.
- It lists public chunks made entirely of EmDash's own code (its admin UI) in the same manifest:
  every module is under `node_modules/` or is one of EmDash's admin-UI modules
  (`virtual:emdash/admin-registry`, `virtual:emdash/auth-providers`, and the
  `virtual:emdash/admin-loader` / `virtual:emdash/admin-entry` stubs EmDash 1.7 added). The
  deploy scan skips only the email and phone patterns for those chunks, which match their
  placeholder addresses and minified constants. It does the same for Pagefind's vendored files.
  EmDash's other generated modules are built from the site's config and seed, so a chunk
  containing one is never treated as vendored.

**Layer 3 on an EmDash site (#2055 slice 4).** The pinned
`scripts/emdash-gate/render-backstop.ts` checks every page and feed the Worker renders on
request, before a reader or a cache gets it. The overlay's `src/middleware.ts` wires it in.
- It runs the error-severity checks from the shared module: secrets, restricted-audience
  content and blocked admin routes. PII stays a publish-time and deploy-time check, so a
  reporter's published contact line doesn't take a page down.
- A failing page is replaced by a plain `503` with `Cache-Control: no-store` that says nothing
  about why. If the page can't be read or checked, it is withheld too, so the backstop fails
  closed.
- Feeds rendered on request are checked like pages (#2133): a feed carries whole article
  bodies, so it can expose what a page would. Sitemaps are not: they carry only URLs and dates,
  and an article sitemap can list 50,000 of them. One article that fails withholds the whole
  feed, which fails closed like a page. The restricted-audience check reads attribute markup,
  which a feed carries escaped, so on a feed it is the secrets check that matters; EmDash sites
  offer no audience-limited posts in any case (§ Consequences).
- EmDash's own authenticated routes (`/_emdash/…`) and other responses (images, scripts, plain
  JSON) are skipped. Prerendered pages are skipped too: the deploy layer already scanned them as
  files.
- The deploy layer lists the backstop in `REQUIRED_GATE_MODULES`, so a server build without it
  is refused.
- The owner is alerted in two places. The Worker's log gets one
  `anglesite.render-backstop.withheld` line per withheld page, naming the path, the check
  categories and their messages; the messages say what was found but never quote it. The site's
  D1 database (EmDash's `DB`) gets one row per withheld path in `anglesite_withheld_pages`
  (#2097). It is written only when a page is withheld, and refreshed at most every five minutes,
  after the 503 has been sent (`waitUntil`), so a slow database never delays the reader.
  The app reads that table (`EmDashWithheldPages`, via `SiteSettings.emdashD1DatabaseID`) and
  shows a banner in the site window: which pages, why in owner terms, and Open EmDash. When a
  listed page answers `200` again, or is gone (`404`/`410`, deleted or unpublished), the app
  clears its row, so the notice goes away on its own. It only probes a path on the site's own
  host. This matters because a false positive (a token-shaped string in an article about
  security, say) takes a page down with a 503 the writer can't see.
- Checking a page means reading all of it first, so server-rendered pages are no longer
  streamed as they render. That is deliberate: nothing reaches a reader or a cache before the
  whole page has been checked.
- A response with no body (a `304` revalidation, a `HEAD` request) passes through unchanged.
  A content-encoded body can't be read as the page's text, so it is withheld. Astro renders
  uncompressed; Cloudflare compresses later, at the edge.

Why three layers:
- **Publish** is the real gate. It stops the problem before a reader can see it, and it tells the
  writer, not the owner, what to fix.
- **Render** covers what bypasses publish hooks: API or database writes, a template change that
  exposes a field, or a plugin misconfiguration. It is limited to error-severity checks so that
  its per-render cost, amortized by the cache, stays small.
- **Deploy** still guards the code, the part of the site git holds.

**The CSP inline checks stay deploy-only (#2233).** The deploy layer also reports inline
`<script>` bodies, event-handler attributes and `javascript:` URLs that the site's CSP would block
(`checkInlineScripts`, `checkInlineHandlers`; #2228, #2232). Layers 2 and 3 don't run these checks,
because article content can't produce them. EmDash's `PortableText` escapes every span, keeps
link targets to `http`, `https`, `mailto`, `tel` and on-site paths (`sanitizeHref`), and passes
raw-HTML and embed blocks through `sanitize-html` (`sanitizeContent`). That strips scripts,
`on*` attributes and `javascript:` URLs. A dead inline script is also inert, not a leak, so it
would not justify withholding a page. `scripts/check-emdash-gate-runtime.mjs` keeps this true:
it publishes an article carrying all three and runs the deploy layer's checks on the rendered
page. An EmDash upgrade that loosens its sanitizer, or a template block that renders raw markup,
fails CI there.

**The plugin is not optional.** `anglesite-gate` is registered in the site's configuration (code),
not installed through EmDash's admin, so an EmDash administrator can't remove it. Removing it is a
code change, and layer 1 refuses to deploy one. Its manifest requests only
`hooks.content-policy:register`, with no content, schema or network access: the policy hooks hand
it the draft being published
([EmDash plugin capabilities](https://github.com/emdash-cms/emdash/blob/main/skills/creating-plugins/SKILL.md),
[hooks](https://github.com/emdash-cms/emdash/blob/main/skills/creating-plugins/references/hooks.md)).
On an EmDash site Anglesite scaffolds, it is registered in `plugins: []` from its pinned
source (`scripts/emdash-gate/plugin.ts`) rather than in `sandboxed: []`. A sandboxed entry must
be a prebuilt bundle, which would put an unpinned build step between the code the D5 hash pin
covers and the code that runs. EmDash still limits it to the capabilities it declares. The
packaged bundle (`JS/anglesite-gate/`) is for registering it on installs Anglesite doesn't
scaffold. It never registers `content:beforeUnpublish`: a
correction, retraction or takedown must never be blocked by the gate.

## Rationale for server rendering

| | Static bake (loader seam, Worker-triggered builds) | **Server rendering (chosen)** |
|---|---|---|
| Fits the growth constraint | ✗ full rebuild per publish grows with the archive | ✓ per-request render + cache |
| Retractions and corrections | Wait for the next bake | Take effect on cache purge |
| Reuses Anglesite's template | ✓ as-is | Mostly: the template runs under an SSR adapter, with content-free routes prerendered |
| Pre-deploy gate (decision D5) | ✓ unchanged | Re-scoped to three layers (above) |
| mf2 / JSON-LD / feeds ([C.1 content-model decision](2026-06-29-c1-indieweb-content-model-decision.md)) | ✓ unchanged | Rendered server-side from the same schemas |
| Hosting | Static assets + social Worker | EmDash Worker + D1 + R2 + cache, provisioned by Anglesite (decision D1) |

## Consequences

- **#2050** narrows from "external CMS per collection" to "EmDash as a server-rendered site
  kind". The `CMS_CONTENT_API_URL` loader seam remains §C.4 CMS mode's path and is not used by
  EmDash sites.
- **#2051** (the Portable Text import rung) becomes the main way out of an EmDash site. Its
  Portable Text → HTML renderer is shared with the publish gate.
- **Gate work.** Extract the check module, add bundle and prerender scanning to layer 1, build
  `anglesite-gate` (layer 2), and add the render backstop (layer 3). This lands as its own issue
  before any EmDash site can deploy.
- **Composition.** The EmDash Worker *is* the public site. The per-site social endpoints
  (Webmention, ActivityPub, IndieAuth) run in that same Worker. Owner decision (2026-10-27,
  #2162): one Worker, not a second one routed in front of it.
  - The overlay's `src/worker.ts` sends the template Worker's routes, queues and crons to its
    handler, and everything else to Astro.
  - `EmDashDeployTarget.prepare` provisions their resources, secrets and D1 migrations before
    the build, through `SocialWorkerProvisionTarget.provision`. The build copies the bindings
    into the server bundle.
  - `WorkerComposition.Host.emdash` writes their bindings without the generic `DB`, which
    EmDash's database holds, and `EmDashWorkerConfig` merges them and their crons in.
  - Micropub is left off: it writes posts into git, and its `MEDIA` binding is EmDash's bucket.
    Inbox Capture, experiments and MCP are left off too. The publish log names what was left off.
  - **Syndication on publish** (#2168). Owner decision (2026-10-27): an EmDash publish hook.
    Publish Site's post-deploy passes read the site's git content, which holds no articles, so
    the overlay registers a native EmDash plugin, `anglesite-syndication`. Its
    `content:afterPublish` hook runs after the publish response, for editor and scheduled
    publishes alike, and calls the template Worker's `syndicatePublishedPost` in-process.
    - ActivityPub: the article goes to followers through the actor's outbox as a new post the
      first time. The plugin's KV records the post's object IRI before it is sent; the IRI is
      chosen in the outbox's namespace, so the outbox serves it. A failed post gives its claim
      back, and a claim left unconfirmed past any hook's run time is taken over under the same
      IRI. Publishing again sends an `Update` of that object. Unpublishing or deleting sends a
      `Delete` and clears the record, so publishing it again posts afresh (#2174).
    - Accepted narrow cases. If an article is unpublished while its first post is still being
      sent, the `Delete` goes out and the outbox serves a `Tombstone`. A follower's server could
      still receive the `Create` after the `Delete`. Articles first posted before #2174 have no
      recorded IRI, so their edits and removals aren't sent (the plugin logs this).
    - Webmention: sent to the article's links on every publish.
    - WebSub: the hub is told the feeds changed.
    - POSSE and Standard.site stay with Publish Site, because they use credentials held in the
      app's Keychain. For Standard.site, Publish Site reads the published articles from the site
      after the deploy (`/articles/standard-site.json`) and writes their records, so an article
      published in EmDash gets its record at the next Publish Site (2026-12-22).
    - Removal (#2221). Unpublishing or deleting an article makes its URL answer `410 Gone`
      through an EmDash redirect rule. The plugin has `redirects:write`, and its rules are
      grouped as "Removed articles (Anglesite)" in EmDash's admin. The sites the article linked
      to are then re-sent its Webmentions from the D1 sent-log (Webmention §3.1.5), so they drop
      their mentions. The re-send and the followers' `Delete` run side by side, so a slow re-send
      can't cost followers the `Delete`. Moving an article to the trash counts as removal;
      EmDash restores it as a draft, so it is never live behind its `410`.
      - Publishing it again lifts the rule. The article then goes out from a one-shot EmDash task
        35 s later, once no isolate's redirect cache can still answer `410` to a site fetching it.
      - A redirect the owner made for the path, at either spelling (with or without the trailing
        slash), is never touched, and a turned-off rule counts as none.
      - The plugin's KV keeps each article's path, which a deletion's event doesn't carry.

      Accepted narrow cases:
      - EmDash caches redirect rules per isolate for up to 30 s, so a re-fetch in that window
        can see the route's `404`.
      - An article published before #2221 and deleted without being unpublished first has no
        recorded path, so its linked sites aren't told.
      - Coming back under a new slug leaves the old URL at `410`.
- **Audience-limited posts** (#1568) aren't offered on EmDash sites until the render backstop and
  an IndieAuth read gate exist on the SSR path. The restricted-content check is what enforces
  that.
- **Schema mapping is explicit.** EmDash collections map to `ContentTypeRegistry` types.
  Unmapped fields fail loudly rather than silently dropping.
- **Other EmDash plugins are EmDash's concern**, running in its own sandbox. #2052 and #2053
  cover Anglesite's Worker integrations.
- **Wording.** `CLAUDE.md`/`AGENTS.md` and `CONTRIBUTING.md` are amended in the same change:
  - Git is canonical for code/theme on every site, and for content on Anglesite sites.
  - The gate is enforced at deploy, and on EmDash sites also at publish and render.

## Alternatives rejected

- **A — Git mirror as build input.** Carries the full content and artwork volume into the repo,
  which is what the owner constraint forbids.
- **Hybrid sites and continuous export of EmDash content to git.** Ruled out by the owner
  constraint for the same reason.
- **Static bake for EmDash sites.** Build time grows with the archive (owner decision above).
- **Deploy-only gate with a scheduled crawler.** Detects problems after readers have seen them.
  Decision D5 requires the gate to stand in front of publication.
- **Two-way sync between EmDash and git.** Two writers with a merge in between is exactly the
  adjudication decision D1 says the owner must never face.
