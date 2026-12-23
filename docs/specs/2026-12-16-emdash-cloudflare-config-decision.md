# EmDash Worker configuration with `@astrojs/cloudflare` 15 and `cf`

**Date:** 2026-12-16
**Status:** current
**Issue:** #2081 (amends D6 in [`2026-09-08-product-direction-review-decisions.md`](2026-09-08-product-direction-review-decisions.md))

## Context

EmDash sites build with `@astrojs/cloudflare`. The template pins `14.4.11`, and
`.github/dependabot.yml` ignores its major updates.

[`@astrojs/cloudflare` 15.0.0](https://github.com/withastro/astro/blob/main/packages/integrations/cloudflare/CHANGELOG.md)
changes how a project gives its Worker configuration:

- It uses `@cloudflare/vite-plugin` 2, which reads only `cloudflare.config.ts` in the project
  root. It has no option to name another file.
- If the root has `wrangler.toml`, `wrangler.json` or `wrangler.jsonc` and no
  `cloudflare.config.ts`, the build stops (`assertWranglerConfigMigrated`).
- Wrangler is no longer a peer dependency. The project deploys with the
  [`cf` CLI](https://developers.cloudflare.com/cf/), which also reads only `cloudflare.config.ts`.
  Wrangler does not read `cloudflare.config.ts`.

Today the app writes `Config/wrangler.toml` (`EmDashWorkerConfig.toml`, plus the social Worker
part from `WorkerComposition`) and stages it into the guest before each `wrangler` call
(`WranglerInvocation.configStagingArgv`). D6 says this file is app-owned state in `Config/`.

So to take v15, the format of the staged file must change from TOML to `cloudflare.config.ts`.
#2081 gave three options:

- **(a)** The app writes a static `cloudflare.config.ts` in `Config/` and stages it into the
  guest, as it does `wrangler.toml` now.
- **(b)** The app writes JSON in `Config/`. A script in the guest turns it into TypeScript.
- **(c)** Keep TOML.

## Decision

**Option (a).** The owner chose it on 2026-12-16.

1. **The app owns `Config/cloudflare.config.ts` for EmDash sites.** It replaces
   `Config/wrangler.toml` for those sites. D6 still holds: the file is app-owned, it is not in
   the site's repository, and the app stages a copy into the guest before each call that reads it.
2. **The file holds data only.** It has one import (`cf/config`) and one `defineConfig` call.
   Every value is a literal that the app writes: names, IDs, flags, cron schedules, and the
   string `entrypoint: "./src/worker.ts"`. It has no functions, conditions, environment reads or
   other imports. This keeps it as safe to generate and to stage as the TOML file, and a reader
   can check it the same way.
3. **The writer stays in Swift.** `EmDashWorkerConfig` and the social part of
   `WorkerComposition` render `cloudflare.config.ts` for EmDash sites. Every string in the file,
   including cron schedules and `[vars]` values, goes through one escaping function. It writes a
   double-quoted literal that is also a valid JSON string, and escapes quotes, backslashes,
   control characters, U+2028 and U+2029. A value cannot leave its string because of how it is
   written, not because of what it holds, so item 2 holds for any value. The identifier checks
   (`isPlainIdentifier` and the rest) stay as a second layer.
4. **EmDash deploys move to `cf`.** `cf build` and `cf deploy` replace `wrangler deploy`. All `cf`
   calls go through the same seam as the `wrangler` calls (`WranglerInvocation`, #1821), with the
   same secret allowlist. Commands that name a resource use its ID (`cf d1 … <ID>`), not its name.
5. **Durable Objects move from `migrations` to `exports`.** `cf` does not use the `[[migrations]]`
   list. On the first deploy with `cloudflare.config.ts`, the file declares each live class with
   `exports.durableObject({ storage: "sqlite" })` (`ActivityPubObject`, `SolidPodObject`). Both
   classes use SQLite storage today, so no data moves. Cloudflare documents that this change
   [cannot go back to `migrations`](https://developers.cloudflare.com/cf/wrangler/migrate/).
6. **Plain sites stay on Wrangler.** The plain template is a static Astro build with no
   Cloudflare adapter, so v15 does not affect it. #2081 still tracks its move to `cf`.
   _Amended 2026-12-22:_ plain sites move to `cf` too, and the Wrangler path for EmDash sites goes
   away. See
   [`2026-12-22-plain-site-cf-migration-decision.md`](2026-12-22-plain-site-cf-migration-decision.md).

### Not chosen

- **(b)** adds a second generator in the guest, in a different language, that the D5 gate must
  also pin. It gives nothing that (a) does not.
- **(c)** is not possible with v15: the adapter and `cf` do not read TOML, and the build stops if
  only `wrangler.toml` is present.

## Consequences

The work is done in slices. Each slice is one PR that leaves `main` deployable.

1. **This record.**
2. **Writer.** `EmDashWorkerConfig` and `WorkerComposition` also render `cloudflare.config.ts`
   for EmDash sites, with snapshot tests for each binding kind (D1, R2, KV, queues, Durable
   Object exports, Worker Loader, send email, cron triggers, cache). Nothing reads the new file
   yet, so deploys do not change.
3. **Template and deploy path, together.** Bump `@astrojs/cloudflare` to 15, add `cf` as a dev
   dependency, update `@cloudflare/vitest-pool-workers` to a version that works with v15, and
   change the test pool and `astro.config.ts` (`stagedWorkerConfig` and
   `src/lib/worker-cache.ts` read the cache flag from `cloudflare.config.ts`). In the same PR,
   stage `cloudflare.config.ts`, run `cf build` and `cf deploy`, and check that the pre-deploy
   gate (#1958) and `DeployLogDigest` read `cf` output correctly. If an EmDash site has no
   `Config/cloudflare.config.ts` yet, the app writes it from the site's current IDs before the
   deploy, and keeps `Config/wrangler.toml` until that deploy succeeds. Remove the Dependabot
   ignore for the major version. These go together because v15 cannot build from `wrangler.toml`, so a
   template-only PR would stop EmDash deploys.

   Existing sites get the new packages through dependency sync (#1108). Since #1962 the app
   applies the template's bumps and additions when the site opens, without asking the owner
   (D1), so `@astrojs/cloudflare` 15 and `cf` reach `Source/package.json` and the next hydrate
   installs them. A bump can be held back when another package's peer range excludes it (#1440).
   So the app picks the deploy path for each site from its `Source/package.json`: adapter 15
   and `cf` present means `cloudflare.config.ts` and `cf`; anything else means `wrangler.toml`
   and `wrangler`, as today. A site with a held bump keeps deploying, and the owner sees the
   held-bump notice that already exists. The Wrangler path for EmDash sites stays until #2081
   closes.
4. **Provisioning, secrets and D1 migrations** through `cf`, by resource ID.
   - 4a: EmDash's own D1 database, R2 bucket, session KV namespace and `EMDASH_ENCRYPTION_KEY`.
     The app runs the site's own `cf` (never `npx cf`) when the site is on adapter 15 and `cf`,
     and `wrangler` otherwise. The key goes with the deploy as `--secrets-file /dev/stdin`
     (`cf deploy` and `wrangler deploy` both take it), so it is never on a command line or in a
     file. EmDash applies its own schema on first request, so 4a has no D1 migrations.
   - 4b: the social endpoints' resources, secrets and D1 migrations, with the same tool as 4a.
     On `cf`, their secrets (`AP_*`, `OIDC_SIGNING_KEY`, `WEBDAV_PEPPER`) go with the deploy beside
     the EmDash key, and `cf d1 migrations apply <DATABASE_ID> --dir worker/migrations` runs once
     for `AUTH_DB` and `EXPERIMENTS_DB`, which are one database. Like the wrangler path, the social
     resources are created without a lookup by name first.
5. **Local dev.** `cf dev` can't stand in for the separate `wrangler dev --local --config …`
   session: it has no `--config` flag, reads only `cloudflare.config.ts` in its working
   directory, and starts the project's framework dev command, which is `astro dev`. On adapter
   15 that `astro dev` already runs the site's own Worker (`src/worker.ts`, which routes the
   social endpoints) with the bindings in `cloudflare.config.ts`. So on a site with adapter 15
   and `cf`, the preview stages `Config/cloudflare.config.ts` into its clone before `astro dev`
   (`PreviewDevServer`), the local Worker URL is the preview URL, and no separate session
   starts. Every other site keeps the `wrangler dev` session. The bindings stay local: the
   Vite plugin simulates each one unless the config marks it remote, and the writer never does.

Risks:

- The Durable Object change in step 5 of the decision is one-way. Slice 3 must test it on a
  staging site before any owner site deploys with it.
- `cf` is new. If a deploy step has no `cf` command, that slice stops and asks the owner before
  it adds a Wrangler call back for EmDash sites.
