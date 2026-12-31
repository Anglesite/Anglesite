# `anglesite.json` schema

`Source/anglesite.json` is a git-tracked file recording the domain, DNS, edge-hardening,
email, and Workers configuration Anglesite has actually applied to a site. It lives beside the
site's Astro project, travels with the repo, and is safe to hand-edit — see
[`docs/superpowers/specs/2026-07-31-domain-config-in-git-investigation.md`](superpowers/specs/2026-07-31-domain-config-in-git-investigation.md)
for the full design rationale.

A site with no file, or an empty `{}`, has no declarations — this is the normal state for a
freshly scaffolded site. Every top-level section is optional,
but fields *within* an array item (e.g., a DNS record's `type`/`name`/`content`, or a WAF rule's
`description`/`expression`/`action`) may be required once that section is present.

The file is read in three places, so a hand edit has an effect:

- **The app** shows and changes these declarations (Connect a Domain, Email Setup, Harden, Site
  Settings). A publish takes from here where to publish (`deployTarget`, `githubPages`) and what the
  site's Worker does (`workers`, `experiments`, `experimental.mcp`, `fediverse`,
  `email.inboxForwardAddress`).
- **The template's build** reads `experimental`, `experiments`, `fediverse` and `typography`.
- **The check before a publish** refuses a file that it can't read or that has a wrong value in
  `version`, `experimental` or `experiments`, and reads `typography.sourceCheck`. A publish to
  Cloudflare also compares `domain`, `dns` and `edge` with the live zone. See
  [Deploy-time validation](#deploy-time-validation-1173).

The app writes through `DomainConfigStore.update`, which reads the file, merges the change and keeps
every key it doesn't know. [`architecture.md`](architecture.md#who-owns-each-kind-of-state) says
which state belongs here and which doesn't.

## What never appears in this file

Secrets, API tokens, Cloudflare zone/account IDs, and provisioned resource IDs (D1 database IDs,
KV namespace IDs, R2 bucket names, queue names) are never written here — those stay in the app's
private `Config/` directory or the system Keychain, and are scoped to one account. This file is
portable: it should make sense read on its own, cloned to a different machine or a different
Cloudflare account.

DNS records the owner already had before Anglesite touched the zone are never mirrored into
`dns.managedRecords` — only records Anglesite itself created appear here.

## Top-level fields

| Field | Type | Meaning |
|---|---|---|
| `version` | number | Schema version. Currently always `1`. Missing is tolerated and treated as `1`. |
| `domain` | object | See [Domain](#domain). |
| `dns` | object | See [DNS](#dns). |
| `edge` | object | See [Edge](#edge). |
| `email` | object | See [Email](#email). |
| `workers` | object | See [Workers](#workers). |
| `fediverse` | object | See [Fediverse](#fediverse). |
| `deployTarget` | string | Where the site publishes: `"cloudflare"` or `"githubPages"`. Missing, or a value this version doesn't know, means Cloudflare. |
| `githubPages` | object | See [GitHub Pages](#github-pages). |
| `experiments` | object | See [Experiments](#experiments). |
| `experimental` | object | See [Experimental](#experimental). |
| `typography` | object or boolean | See [Typography](#typography). |

Every section is optional. A field the app has never written is simply absent — never `null`.

## Domain

| Field | Type | Meaning |
|---|---|---|
| `hostname` | string | The owner's declared domain, e.g. `"example.com"`. |
| `choice` | string | How the owner is getting this domain: `"buy"`, `"transfer"`, or `"later"`. Readers should treat any other value as unrecognized rather than erroring — this field intentionally isn't a closed set at the schema level. |
| `attach` | boolean | Whether the owner intends this domain attached to the site's deployment. The Cloudflare-side receipt of *actually* attaching stays in `.site-config`'s `CF_DOMAIN_ATTACHED` key — this field is intent, not confirmation. |
| `registrar` | string | The company that the domain is registered with, from a public lookup. An empty string means not known. |
| `expiresAt` | string | When the registration ends, as the lookup gave it (ISO 8601). An empty string means not known. |

## DNS

| Field | Type | Meaning |
|---|---|---|
| `managedRecords` | array of [DNS record](#dns-record) | DNS records Anglesite created and therefore owns. |

### DNS record

| Field | Type | Meaning |
|---|---|---|
| `type` | string | The DNS record type, e.g. `"MX"`, `"TXT"`. |
| `name` | string | The record name, e.g. `"@"`, `"_atproto"`. |
| `content` | string | The record's value. |
| `priority` | number | Optional. Used by record types like `MX` that carry a priority. |
| `purpose` | string | Optional. A namespaced tag describing why Anglesite created this record, e.g. `"email:icloud"`, `"verification:bluesky"` — mirrors the `comment` field Anglesite stamps on the live Cloudflare record, so declared and live records can be matched up. |

## Edge

The edge-hardening posture Anglesite has applied. Reflects exactly what was applied, never an
aspirational target — if a field is present, the app made that change; if it's absent, the app
hasn't touched that setting (which is different from the app having explicitly turned it off).

| Field | Type | Meaning |
|---|---|---|
| `dnssec` | boolean | Whether DNSSEC is enabled. |
| `alwaysUseHTTPS` | boolean | Whether Always-Use-HTTPS is enabled. |
| `hsts` | object | See [HSTS](#hsts). |
| `cloudflare` | object | See [Cloudflare edge](#cloudflare-edge). Cloudflare-specific settings live under this key rather than at the top level of `edge`, since Cloudflare is the only v1 deploy target but not necessarily the only future one. |

### HSTS

| Field | Type | Meaning |
|---|---|---|
| `maxAge` | number | The `Strict-Transport-Security` `max-age` value, in seconds. |
| `includeSubdomains` | boolean | Whether the `includeSubDomains` directive is set. |
| `preload` | boolean | Whether the `preload` directive is set. |

### Cloudflare edge

| Field | Type | Meaning |
|---|---|---|
| `botFightMode` | boolean | Whether Cloudflare Bot Fight Mode is enabled. |
| `wafRules` | array of [WAF rule](#waf-rule) | Custom WAF rules Anglesite has applied. |

### WAF rule

| Field | Type | Meaning |
|---|---|---|
| `description` | string | A human-readable label for the rule. |
| `expression` | string | The Cloudflare WAF rule expression. |
| `action` | string | The action Cloudflare takes when the expression matches, e.g. `"block"`. |

## Email

| Field | Type | Meaning |
|---|---|---|
| `provider` | string | The email provider the owner chose, e.g. `"icloud"`. |
| `dmarcReportEmail` | string | The address DMARC aggregate reports are sent to. |
| `inboxForwardAddress` | string | The address that messages from the site's contact form are forwarded to. Missing means no forwarding, even when `dmarcReportEmail` is set. |

## Workers

| Field | Type | Meaning |
|---|---|---|
| `active` | array of string | The catalog IDs of the Workers the owner has activated for this site, e.g. `["webmention-receive", "micropub"]`. |

The Workers Settings tab toggle writes this array here (in addition to the app-private
`Config/settings.plist` it always wrote), and deploy reads it from here — falling back to
`Config/`'s copy if this file is missing, unparsable, or hasn't caught up with a `Config/` change
yet, so a deploy never fails or silently activates the wrong set just because the two haven't
synced. A hand edit to `active` takes effect on the next deploy. The one exception is a site whose
`Config/` copy changed without reaching this file: `Config/` wins there until the next toggle in the
Workers tab, which writes both.

## Fediverse

The text and banner of the site's Fediverse profile (#2671). The Move from Mastodon assistant writes
this section when the owner copies the old profile. The name, the handle and the picture are not
here: they come from the site's title and from `.site-config`'s `AP_USERNAME` and `AP_ICON`. An
account that is older than the site's Anglesite Worker keeps its address with `AP_ACTOR_SLUG` there
([design](superpowers/specs/2026-08-04-fediverse-handle-design.md)). Its join date is `AP_PUBLISHED`
there, in UTC such as `2026-12-23T23:45:00Z`. The publish that makes an account writes that line. For
an older account, add it by hand.

With `MASTODON_API_WRITES_SINCE` in `.site-config` (**Site Settings ▸ Workers ▸ Mastodon Apps**), the
owner can also change the profile in a Mastodon app. Such a change is kept in the account's own
storage on Cloudflare, not here, and it wins over this section until the setting is off again.

| Field | Type | Meaning |
|---|---|---|
| `bio` | string | The bio, as plain text. A blank line starts a new paragraph. |
| `banner` | string | A path on the site such as `/fediverse-banner.jpg`, or an `https` address. |
| `links` | array of object | Labelled values, each `{ "name": …, "value": … }`. A value that is a web address is also a `<link rel="me">` on the home page (#2695), as typed, so that services such as Gravatar can see that the profile is the owner's. |

A publish sends the section to the Worker as one variable, `AP_PROFILE`, so a change takes effect at
the next publish. Cloudflare limits a variable to 5 KB. A profile over that loses links from the
end, and then the bio. Without this section the Worker serves its own one-line bio.

## GitHub Pages

The public repository that a GitHub Pages publish sends the built site to. It is never the
repository that holds `Source/`. The first such publish creates it and writes this section.

GitHub serves the site in a folder with the repository's name. So this publish makes the addresses
in the built pages relative (`scripts/relative-links.ts`). To put a site in a folder on another host,
run `npm run build`, then `npx tsx scripts/relative-links.ts --base /folder/`. Forms, webmentions and
the other parts that need the site's Worker don't work there. Canonical links, the feeds and the
sitemap name `SITE_URL` in `.site-config`, so give it the folder too: `https://example.com/folder`.

| Field | Type | Meaning |
|---|---|---|
| `owner` | string | The GitHub account or organization. |
| `repo` | string | The repository's name. |

## Experiments

The site's A/B experiments (#1270). This section says what the site serves. The counts are in the
Worker's D1 database, and the results of ended experiments are in `Config/experiment-history.json`.

| Field | Type | Meaning |
|---|---|---|
| `active` | array of experiment | Only one can have the status `"running"`. The check before a publish refuses more. |

Each experiment:

| Field | Type | Meaning |
|---|---|---|
| `id` | string | Letters, digits and hyphens. It names the cookie and the database rows, so don't change it while the experiment runs. |
| `name` | string | The name that the owner sees. |
| `page` | string | The page under test. |
| `variant` | object | The other version: its `id` (not `"control"`), `name` and `page`. |
| `split` | number | The share of visitors who see the original page, between 0 and 1. The app writes `0.5`. |
| `goal` | object | What counts as success. `kind` is `"pageview"` or `"route"` (with `path`), `"scroll"` (with `depth`, 1 to 100 percent), or `"visible"` (with `selector`, a CSS selector). |
| `status` | string | `"draft"` or `"running"`. |
| `startedAt` | string | The date it started (ISO 8601). Missing for a draft. |

## Experimental

| Field | Type | Meaning |
|---|---|---|
| `mcp` | boolean | Adds the site's read-only MCP server and its server card. Off by default. |
| `webmcp` | boolean | Registers the site's WebMCP tool pack (`anglesite_search_posts`, `anglesite_fetch_post_markdown`) with the browser's `document.modelContext`, if present. Off by default. Experimental: it depends on a browser API only Chrome 146+ ships behind `document.modelContext` — nothing happens in a browser without it. Read at build time only (`readAnglesiteConfig`); flipping it requires a rebuild/redeploy, not just a page reload. Like the `/search` page's own Pagefind index, `anglesite_search_posts` finds nothing under `astro dev` — it only works after a full `astro build` plus the `postbuild` step that generates the Pagefind index. |

## Typography

Automatic typography (#2557): at build time the site's Markdown prose, titles and descriptions get
curly quotes, the right dashes, ellipses, apostrophes and no-break spaces, by the rules of each
page's language ([polytypo](https://polytypo.dev/locales/)). Only the built pages change: the
site's source files keep what the owner typed. Code, code blocks, links' addresses and raw HTML
are never changed. Read at build time only (`scripts/typography.ts`); a change needs a rebuild.

On by default: a missing `typography` section means on. `"typography": false` is shorthand for
`{ "enabled": false }`. The owner changes these in the site's Website Settings ▸ Website ▸
Typography: a switch for the whole site, one checkbox per rule, and the source check. The app
always writes the object form with explicit values (`"enabled": true`, not a missing key), because a
save merges over the file and a missing key would leave an earlier `false` in place; a
`"typography": false` it hasn't changed stays as written.

| Field | Type | Meaning |
|---|---|---|
| `enabled` | boolean | `false` turns typography off for the whole site. |
| `rules` | object | Turns single rules on (`true`) or off (`false`): `quotes`, `apostrophe`, `dashes`, `ellipsis`, `nbsp`, `spaces`, `symbols`, `hyphen`, `ranges`, `quote-punctuation`. All are on by default except `quote-punctuation` (moves a period or comma inside closing quotes, US style). An unknown name or a non-boolean value is ignored with a build warning. |
| `sourceCheck` | boolean | Off unless `true`. Has the safety check before publishing point out plain punctuation (straight quotes, `--`, `...`) in the site's own Markdown files under `src/content/` and `src/pages/`: one advisory per file, never a blocker (`scripts/typography-source-gate.ts`), not even under `npm run build:ci`, whose `--strict` makes every other warning a failure (`STRICT_EXEMPT_CATEGORIES` in `scripts/pre-deploy-check.ts`). Each advisory offers to fix that one file in place (`npm run typography:fix -- <file>`, or the app's Fix Punctuation button), the one time Anglesite changes the source for typography, and only when the owner asks. Ignored while typography is off. Owner switch: Settings ▸ Website ▸ Typography ▸ "Check my writing for plain quotes before publishing". |

The language is the entry's `lang` frontmatter, else the site's (`.site-config` `LANG`). A
language polytypo has no rules for gets no changes at all, rather than English rules. Any content
entry (a blog post, note, article, event and the rest) or a Markdown page under `src/pages/` opts
out with `typography: false` in its frontmatter and is then shown exactly as written. A missing key
means on; the app's editors show it as "Site default".

On a Markdown site the titles and summaries that feeds, collection index pages, the timeline and
tag pages list are typeset too, by each entry's `lang` and opt-out (`src/lib/typeset-text.ts`,
#2605); feed bodies stay as their Markdown renders, without these rules. The template's `src/lib/`
loads polytypo only while the build runs, so a site that hasn't installed it yet builds with those
texts as typed and one build warning.

A Markdown site made before December 21, 2026 got these rules for its Markdown bodies only through
its own `astro.config.ts`, which is the site's file. When the site opens, the app makes the
template's change to it (`MarkdownTypographyMigration`, #2605): it imports `remarkTypography` from
`scripts/remark-typography.ts`, runs it first, and turns Astro's `smartypants` off. The change
waits until `polytypo` and `remark-polytypo` are in the site's `package.json` (dependency sync puts
them there, at any version) and the app has synced the template's typography scripts, and is made
only while the config still has the template's own lines, which it had from July 30 to December
21, 2026. It doesn't wait for the packages to be installed: a build that runs before the next
install (a deploy's or an audit's, or a resumed preview) leaves the Markdown bodies as typed, with
one build warning, because `remark-typography.ts` loads both packages when the config loads and
falls back when they're missing. That fallback is the chosen default; recording what the preview's
install put in place, or checking the preview's `node_modules` once it's running, would let the
change wait for the packages instead. A config that was changed there, or that sets
`smartypants`, is left as it is: its Markdown bodies keep Astro's English-only SmartyPants, and
this section and `typography: false` don't reach them until someone makes that change by hand
(the site log says what to change). Such a site's layouts and pages are its own files too, so
their titles keep what they printed before.

The collections in such a site's `src/content.config.ts`, also its own file, didn't know the
`typography` key either, and one entry with it stopped the build. When the site opens, the app adds
the field to each collection there that still starts its fields as the template does
(`EntrySettingsMigration`, #2741). A collection written in another way still refuses the key:
the app's editor doesn't show the setting for it, and the site log says what to add.
A site made before August 1, 2026 gets the `lang` field in the same way (#2766), and the events,
reviews and announcements of an older site get `draft`, if the site's own entry page leaves drafts out.

An EmDash site's articles get the same rules as they render, in the site's language
(`scripts/typeset-portable-text.ts`): the article page's title, summary and body, and the titles
and summaries on the article index, the feeds and the tag pages (their bodies and excerpts stay as
typed, to keep those requests within a Worker's CPU time). EmDash keeps what the writer typed. A
Worker reads this section from the copy the build bundles, so a change shows after the next deploy.

```json
{ "version": 1, "typography": { "rules": { "dashes": false } } }
```

## Compatibility

Unknown keys — either a whole section this version of Anglesite doesn't recognize, or an extra
field inside a section it does — are preserved when the app rewrites this file. A hand edit, or
a field written by a newer Anglesite version, survives being loaded and re-saved by an older one.

The app-side store fails to load a malformed or type-mismatched file with a specific `DecodingError`.
`typography` is the one deliberate exception: a value of the wrong type there reads as unset (on)
instead of failing the whole document, because the template's build accepts any value there and
treats one it can't read as on, so the app shows what the build will do. Don't turn that back into
a throw. The template's build-time reader (`readAnglesiteConfig`, consumed mid-build) handles parsing and
shape mismatches more gracefully: it warns via `console.warn` and continues with defaults, so a
hand-edit error never breaks the build itself. The pre-deploy check (below) is stricter, precisely
because a silently-defaulted declaration at *that* point would mean the rest of the deploy — including
the declared-vs-live check — runs against the wrong assumptions.

## Deploy-time validation (#1173)

Two independent checks run before the site is uploaded, closing the gap `DeployCoordinator.resolveSiteURL`
used to document bluntly: a configured domain "is never verified to be live."

- **Structural (template-side, network-free).** `pre-deploy-check.ts`'s `checkAnglesiteConfig`
  re-parses `anglesite.json` strictly: it must be valid JSON, a JSON object, and declare a
  recognized `version` (unlike `readAnglesiteConfig`, an unrecognized or malformed value here is a
  build-blocking failure with a fix-it, category `anglesite-config-invalid`, in the same versioned
  scan envelope every other pre-deploy check reports through). A missing file is not an error —
  the normal "no declarations yet" case. Unknown top-level keys are still tolerated (the hand-edit
  rule); this check only rejects fields it understands but finds malformed.
- **Declared-vs-live (app-side, one Cloudflare read).** `DeployCommand` grades the declared
  `domain`/`dns`/`edge` sections against a fresh Cloudflare zone read via the same
  `DomainConfigAudit.evaluate` the Domain Config Audit sheet uses (#1171). Any drift blocks the
  deploy (`DeployCommand.Result.domainConfigDrift`) with a sheet pointing at that audit sheet to
  reconcile — remediation happens there, not as a deploy-time side effect. A site with no declared
  `domain.hostname`, or a Cloudflare read that fails outright, skips this check (fails open) rather
  than blocking an otherwise-good deploy on a transient API hiccup.

There's currently no way for the app to "un-declare" something it previously wrote. A field or
section the app has declared stays in the file even after a later app action stops setting it —
the app-side writer only ever adds or overwrites fields it knows about, it never removes one on
your behalf. If a declaration goes stale (e.g. you stop using a Worker but `workers.active` still
lists it), removing it requires hand-editing the file.

Unknown-key preservation only applies to JSON objects, not arrays. `dns.managedRecords` and
`edge.cloudflare.wafRules` are replaced wholesale whenever the app writes to their containing
section — a hand-added record or rule, or an unrecognized field inside one, does not survive a
save that touches that array.
