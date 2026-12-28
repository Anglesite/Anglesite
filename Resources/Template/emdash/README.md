# EmDash site overlay

Files here replace the template's own when Anglesite creates an **EmDash site** (#2050).
`EmDashScaffold.applyTemplateOverlay` copies this tree over the new site's `Source/`, file by
file, after `scripts/scaffold.sh` has copied the template. `scaffold.sh` leaves this directory
out, so an Anglesite site never gets it.

After that, everything under `src/` and `astro.config.ts` stays the app's (#2177), as does the
template's `worker/`, which `src/worker.ts` imports. Opening an existing EmDash site brings those
files up to date with this directory, and publishing restores any that were changed. Edit them
here, not in a site. `package.json` and its lockfile are kept current by dependency sync;
`seed/` and `first-pages/` are used once, when the site is made.

`first-pages/` goes over the new site's `src/`. It has the template's home page and header links
with the articles in place of the blog, and a note for the owner about where to write. After that
these files are the owner's.

The overlay turns the template into a server-rendered Astro site on Cloudflare Workers, with
EmDash as the source of every article
([ADR](../../../docs/specs/2026-09-28-external-cms-content-source-decision.md), decisions 2
and 4):

- `astro.config.ts`: the template's config plus the Cloudflare adapter and the EmDash
  integration (D1 `DB`, R2 `MEDIA`). Every page that doesn't read EmDash stays prerendered.
  `anglesite-gate` is registered here, in code, so an EmDash administrator can't remove it, and
  so is `scripts/anglesite-build-manifest.ts`. The pre-deploy gate uses its
  `anglesite-build.json` (in `dist/` on adapter 14, `.cloudflare/` on adapter 15; see
  `scripts/build-output.ts`) to confirm the Worker was built with the gate (#2055 slice 2).
- `src/live.config.ts`: EmDash's live content collection.
- `src/pages/articles/`: the article index and article pages, rendered on request from the
  EmDash `articles` collection with the template's h-entry markup. An article's main picture
  (`src/lib/MainImage.astro`, #2754) keeps the original's address in `src` and offers smaller
  WebP copies beside it, unless `WEBP_COPIES=off` is in `.site-config`. EmDash's image endpoint makes them when a visitor asks for one,
  with the Worker's `IMAGES` binding (Cloudflare Images), as it does for the pictures in the text.
  Cloudflare's free plan converts 5,000 a month, and after that the endpoint sends the original.
- The routes that list articles render on request from EmDash too (#2133), with the template's
  renderers and markup: the site and article feeds (`rss.xml`, `atom.xml`, `feed.json`, each also
  under `articles/`), the article sitemap (`sitemap-articles.xml`) and the tag pages (`tags/`).
  `sitemap.xml` is a prerendered index of that sitemap and of `sitemap-pages.xml`, the template's
  own sitemap of the pages. Feed bodies are Portable Text rendered by
  `src/lib/portable-text-html.ts`; `src/lib/article-listings.ts` maps an article onto the
  template's feed, sitemap and tag shapes, and `src/lib/article-sources.ts` queries EmDash.
- `src/pages/articles/standard-site.json.ts`: the published articles as Publish Site needs them to
  write their Standard.site records to the owner's Bluesky account, a page at a time. The app holds
  that account's credential, so the Worker can't write them. An article whose page the render
  backstop would withhold is left out. An article published in EmDash after the last Publish Site
  gets its record at the next one, and until then its page has no link to a record
  (`src/lib/standard-site-articles.ts`).
- `astro.config.ts` also captures `.site-config` and `utm-codes.json` into the server bundle: a
  page rendered in the Worker has no site files to read, so `readConfig` and `readUTMCodes` fall
  back to that copy (#2133).
- `src/middleware.ts`: wires in the render backstop (`scripts/emdash-gate/render-backstop.ts`,
  #2055 slice 4). Every page and feed rendered on request is checked for secrets,
  restricted-audience content and admin routes before it is served, and withheld with a `503`
  if it fails. The whole response is read before it is sent, so these aren't streamed.
- `src/worker.ts`: the Worker entry. It adds EmDash's cron handler, which publishes scheduled
  articles when they come due. It also runs the site's social endpoints (Webmention, IndieAuth,
  ActivityPub…) in the same Worker (#2162). A request for one of the template Worker's routes
  (`ROUTES` in `worker/worker.ts`) goes to that Worker's handler, and so do its queues and crons.
  Everything else goes to Astro. Publish Site writes their bindings into the same Worker config
  (`Config/cloudflare.config.ts`).
- `src/lib/syndication-plugin.ts`: `anglesite-syndication` (#2168), a native EmDash plugin the
  config registers beside `anglesite-gate`. When an article is published, in EmDash's admin or on
  schedule, it sends the article out from the Worker:
  - to ActivityPub followers: as a new post the first time, then as an `Update` of that post
    when an edit is published, and as a `Delete` when the article is unpublished or deleted
    (#2174). `src/lib/federation-record.ts` keeps which applies, in the plugin's KV;
  - as Webmentions to the sites it links to. When the article is unpublished or deleted, its URL
    answers `410 Gone` through an EmDash redirect rule (listed in EmDash's admin under "Removed
    articles (Anglesite)"), and those sites are sent its Webmentions again so they drop theirs
    (#2221). Moving it to the trash counts. Publishing it again lifts the rule, and the article
    goes out 35 s later from a one-shot EmDash task, once no cached copy of the rule can answer.
    `src/lib/removal-record.ts` keeps the path each article was published at, since a deletion
    doesn't say;
  - as a WebSub notice for the feeds.
  `src/lib/published-article.ts` maps EmDash's entry onto what `syndicatePublishedPost` in
  `worker/worker.ts` sends.
- `seed/seed.json`: the EmDash schema a new site starts with. It maps the `articles` collection
  onto Anglesite's `articles` content type.
- `package.json` / `package-lock.json`: the template's dependencies plus EmDash's. The owner
  approved the additional packages for EmDash sites only. This lockfile is also the input to
  `Resources/Attributions/emdash-site.json`, the set an EmDash site's `THIRD-PARTY-NOTICES.md`
  is written from (#2088): regenerate it with `scripts/generate-attributions.sh` after a
  dependency change here, or CI's manifest check fails.

The Worker's configuration is not here. Anglesite writes it from its own provisioning state
into the site's `Config/` and stages it next to the build: `cloudflare.config.ts`, which
`@astrojs/cloudflare` builds the Worker from and `cf deploy --prebuilt` deploys. The build writes
Cloudflare's Build Output v1 to `.cloudflare/output/` (see `scripts/build-output.ts`).
