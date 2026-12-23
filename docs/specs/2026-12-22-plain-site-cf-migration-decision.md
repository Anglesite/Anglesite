# Plain sites: keep Wrangler, or move to `cf`

**Date:** 2026-12-22
**Status:** draft
**Issue:** #2081 (proposes an amendment to D6 in [`2026-09-08-product-direction-review-decisions.md`](2026-09-08-product-direction-review-decisions.md))

**Proposed. The owner has not chosen yet.** When the owner chooses, set the status to `current` and
write the choice under "Decision".

A *plain site* is a static Astro site, with or without the composed social Worker. EmDash sites are
not in this record. They moved to `cloudflare.config.ts` and `cf` in December 2026
([`2026-12-16-emdash-cloudflare-config-decision.md`](2026-12-16-emdash-cloudflare-config-decision.md)).
Item 6 of that record left plain sites on Wrangler. This record is about that item.

## Facts

What changed at Cloudflare since #2081 was opened:

| Question in #2081 | Answer | Source |
|---|---|---|
| Is `cf` released? | Yes. 1.0 came out on 8 December 2026. Cloudflare recommends it for new and existing projects. The npm version on 22 December is 1.3.0. | [Changelog](https://developers.cloudflare.com/changelog/post/2026-12-08-general-availability/), [npm](https://www.npmjs.com/package/cf) |
| When does Wrangler support end? | Cloudflare promises maintenance for 18 months after the `cf` beta ends, and one last major version that sends people to `cf`. It gives no calendar date. If the beta ended with 1.0, the date is **about 8 June 2028**. That date is our calculation. | [Launch post, "Migrating from Wrangler"](https://blog.cloudflare.com/cloudflare-cf-cli-launch/) |
| Does `cf` read `wrangler.toml`? | No. `cf dev`, `cf build` and `cf deploy` read only `cloudflare.config.ts`. With only a Wrangler file they stop when no person can answer, as in our container. `cf d1`, `cf kv` and other resource commands work without a config file. | [`cf` for Wrangler users](https://developers.cloudflare.com/cf/wrangler/#unmigrated-projects) |
| Does the test pool still need Wrangler? | It has a new name. `@cloudflare/vitest-pool-workers`, which the template pins at 0.23.0, is deprecated and gets no more updates. `@cloudflare/vitest-plugin` replaces it and does not depend on Wrangler. | [Migration guide](https://developers.cloudflare.com/workers/testing/vitest-integration/migration-guides/migrate-to-vitest-plugin/), [npm](https://www.npmjs.com/package/@cloudflare/vitest-pool-workers) |

### `cf build` does not work on a plain site as it is

`cf build` runs [the framework's own build command](https://developers.cloudflare.com/cf/projects/#how-cf-runs-your-project)
when it finds a framework. For a plain site that is `astro build`, which writes `dist/` and no
Cloudflare build output.

We tried each layout on 22 December with `cf` 1.3.0, Wrangler 4.177.0, Astro 7.5.1 and
`@astrojs/cloudflare` 15. The test site had one page and a small Worker with an assets binding, a
D1 binding and one Durable Object. "Works" means that the build and `cf deploy --prebuilt --dry-run`
passed. Nothing was deployed, and the template's real Worker was not tried.

| Layout | Result |
|---|---|
| `cf build` in the site's root, no Cloudflare adapter | **Fails:** "No Build Output found". |
| The same, with `@astrojs/cloudflare` 15 and `output: "static"` | **Fails at deploy.** The build leaves out the Worker code when every page is static. |
| The same, with `output: "server"` | Works, but adds a KV binding (`SESSION`) and an Images binding that a plain site does not need. |
| `cf build` in a small directory of its own that holds only the Worker's config and points to `../worker` and `../dist`, with Wrangler as the bundler | **Works.** `cf dev` works there too. |
| The same directory, with `@cloudflare/vite-plugin` 2 as the bundler | **Works**, with no Wrangler package. |
| `cf deploy ./dist`, for a site with no Worker | **Works.** Cloudflare [refuses this form](https://developers.cloudflare.com/cf/projects/#deploy-a-static-assets-directory) when the config names a Worker entry file. |

## Options

### A. Move plain sites to `cloudflare.config.ts` and `cf` (recommended)

The app writes `Config/cloudflare.config.ts` for plain sites, as it does for EmDash sites: app-owned,
data only, staged into the guest. The app stages it into a small directory of its own beside the
site's files, because of the result above. A site with no Worker uses `cf deploy ./dist`.

What it gives:

- One config format, one deploy tool and one set of provisioning commands for all sites.
- The work ends well before Wrangler support does.
- The writer (`CloudflareConfigScript`), the staging step, the `cf` provisioning commands and the
  secret path exist already.

What it costs:

- About five PRs (see "Work for option A").
- **"Go back to an earlier version" can lose reach on sites with a Durable Object** (ActivityPub,
  Solid pod, WebDAV). `cf` uses `exports` in place of `[[migrations]]`. The change
  [moves no data](https://developers.cloudflare.com/durable-objects/reference/durable-objects-migrations/#migrate-from-the-legacy-migrations-flow),
  but a rollback cannot cross a lifecycle change made with `exports`. Cloudflare does not say if the
  first switch counts as one. We must test this on a staging site first.
- `wrangler.toml` is also the app's record of resource IDs. `SocialWorkerProvisionCommand` reads the
  IDs back from its text. That record must move to JSON before the file can go.
- With Wrangler as the bundler, `cf` needs a `wrangler.config.ts`, which Cloudflare calls
  [experimental](https://developers.cloudflare.com/cf/projects/#how-cf-runs-your-project), and the
  template keeps the `wrangler` package. The Vite plugin removes both, but it changes how the Worker is
  bundled.

### B. Keep `wrangler.toml` and Wrangler for plain sites for now

What it gives: no work now, and no change for published sites.

What it costs:

- Two config formats, two deploy tools and two provisioning paths to test and repair until the move.
- The move does not go away. It must be done before about June 2028, with more sites to move.
- Cloudflare promises only maintenance for Wrangler. New features can come to `cf` alone.

If the owner chooses B, set a date in #2081 to decide again. We suggest 1 July 2027.

### C. Keep `wrangler.toml` and convert it in the guest with `cf migrate`

Not recommended. `cf migrate` is made for one run by a person, not for each publish:

- It [does not convert D1 migration directories](https://developers.cloudflare.com/cf/wrangler/migrate/#d1-migrations).
  It puts a `throw` in the new file instead, so the build stops until a person edits the file. A site
  with IndieAuth or a running experiment has such a directory. We saw this with `cf` 1.3.0.
- It changes `package.json` and the lockfile, and it stops if the repository has changes that are not
  committed.
- On an Astro project it also sets up the Cloudflare adapter, which gives the failed layout above.

### JSON in `Config/` and a script in the guest

This was option (b) in #2081. The EmDash record did not choose it, because it adds a second generator
in another language that the D5 gate must also pin. The same reason holds here.

## Recommendation

**Choose A. Start after the open deploy PRs (#2632, #2646, #2649) are on `main`, and finish before
June 2028.** The hard parts exist already for EmDash sites, and each month with two paths costs more
than it saves. Use Wrangler as the bundler first, because it is the bundler that these sites use now.
Change to the Vite plugin later, in its own PR.

## Decision

_Not made. The owner chooses A, B or C._

If the owner chooses A, the same PR also changes:

- D6: the app-owned file in `Config/` is `cloudflare.config.ts` for all sites.
- Item 6 of the EmDash record.
- The product direction note in `CLAUDE.md`, which names `wrangler.toml`.

## Work for option A

Each slice is one PR that leaves `main` deployable.

1. **Test pool.** Move the template to `@cloudflare/vitest-plugin`. This is useful with option B too.
2. **Record.** Keep the resource IDs in a JSON file in `Config/`, and read them from there.
   `wrangler.toml` becomes output only.
3. **Writer.** Let `CloudflareConfigScript` write a Worker with no entry file, and the assets settings
   (`runWorkerFirst`). Write the file for plain sites, with snapshot tests. Nothing reads it yet.
4. **Deploy and provisioning.** Add `cf` to the template. Stage the small directory. Use `cf` when the
   site has it, and Wrangler when it does not, as EmDash sites do. Test the Durable Object switch and
   "go back" on a staging site before any owner's site gets this slice. Check the pre-deploy gate, the
   asset manifest and `DeployLogDigest` against `cf` output.
5. **Local dev and the rest.** Replace the separate `wrangler dev` session with `cf dev` in the small
   directory. Move the source upload and the newsletter guide. Then remove the Wrangler path for sites
   that have `cf`.

The four Workers in `Workers/` use `wrangler.jsonc` and are deployed by hand. They can move one at a
time with `cf migrate`, with either option.

## Subcommand table

Each Wrangler command that Anglesite runs, and the `cf` command for it. "In use" means that EmDash
sites run it today. We read the arguments from `cf <command> --help` in `cf` 1.3.0. The general source
is Cloudflare's [Wrangler to `cf` reference](https://developers.cloudflare.com/cf/wrangler/reference/).

| Wrangler today | `cf` | State | Notes |
|---|---|---|---|
| `deploy --message …` | `cf deploy --prebuilt --no-provision --message …` | In use | Needs a build output first. `--no-provision` stops `cf` from [making resources](https://developers.cloudflare.com/cf/projects/#deploy) that the app does not know. |
| `deploy` for a site with no Worker | `cf deploy ./dist --no-provision` | New | Assets only. |
| `secret put <NAME>` | `--secrets-file /dev/stdin` on `cf deploy` | In use | For one secret alone: [`cf workers secrets update <NAME> --worker <WORKER> --type secret_text`](https://developers.cloudflare.com/cf/wrangler/reference/#secrets), value on stdin. |
| `secret list --format json` | `cf workers secrets list --worker <WORKER>` | In use | |
| `d1 create <NAME>` | `cf d1 create --name <NAME>` | In use | |
| `d1 list --json` | `cf d1 list --name <NAME>` | In use | |
| `d1 migrations apply <BINDING> --remote` | `cf d1 migrations apply <DATABASE_ID> --dir worker/migrations` | In use | Takes the ID, not the binding. [Remote is the default](https://developers.cloudflare.com/cf/wrangler/migrate/#d1-migrations). |
| `kv namespace create <TITLE>` | `cf kv namespaces create --title <TITLE>` | In use | |
| `kv namespace list` | `cf kv namespaces list --per-page … --page …` | In use | One page at a time. |
| `r2 bucket create <NAME>` | `cf r2 buckets create --name <NAME>` | In use | |
| `r2 bucket info <NAME> --json` | `cf r2 buckets get <NAME>` | In use | |
| `r2 object put <BUCKET>/<KEY> --file … --remote` | `cf r2 objects put <KEY> --bucket-name <BUCKET> --file …` | New | The source upload. Both tools have a limit of about 300 MB. |
| `queues create <NAME>` | `cf queues create --queue-name <NAME>` | In use | |
| `dev --local --config <PATH> --port …` | `cf dev --port …` | New | `cf dev` has no `--config`. Run it in the directory that holds the config. |

#2081 also lists `versions upload`. The app does not run it. The `cf` command is
[`cf workers versions create`](https://developers.cloudflare.com/cf/projects/#upload-a-version).

Three calls build `npx wrangler …` outside `WranglerInvocation`, which #2081 says is the single place
for it: the source upload (`DeployExecutor`), `secret put` (`ContainerCommandRunner`) and `wrangler dev`
(`ContainerizationControl`). Move them there in slices 4 and 5.
