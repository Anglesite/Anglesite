# E2E Acceptance — Part 2: Create a New Website

**Sequence:** Part 2 of 5 — requires Part 1's exit state (running app, empty launcher).
**Scope:** File ▸ New ▸ Site through a live previewing site window: template chooser, scaffold on disk, container boot, first render.

## Purpose

Verify a user can create a `.anglesite` package end-to-end: the chooser asks exactly one question (which template, browsed by category — #1452), the scaffold lands a complete git-initialized `Source/` **with a real initial commit** (#697) named "Untitled" in the sites root, the site registers in recents, and the container runtime boots to a live preview of the owner's homepage without further user action.

## Preconditions

- Part 1 passed. Container artifacts provisioned and build entitled (overview doc) — otherwise every case from 7 on fails by design.
- Test inputs used throughout: the **Blank website** category (the chooser's starting selection) with a non-default built-in theme picked. There is no name/content/domain input — the site is created as **"Untitled"** (#1071) — and the only site-type input is the category sidebar (#1452).

## Acceptance Matrix

| # | Case | Result | Notes |
|---|---|---|---|
| 1 | Chooser entry points |  |  |
| 2 | Chooser: category sidebar, labels, selection |  |  |
| 3 | Sandbox grant + silent save location |  |  |
| 4 | Building checklist completes clean |  |  |
| 5 | Package layout + marker on disk |  |  |
| 6 | Git repo with initial commit (#697) |  |  |
| 7 | Site window opens; dev server auto-boots |  |  |
| 8 | Preview renders the owner's homepage |  |  |
| 9 | Recents, window chrome, Finder behavior |  |  |
| 10 | Window close tears down the runtime |  |  |
| 11 | Negative: Untitled numbering / cancelled grant |  |  |
| 12 | Negative: unprovisioned runtime messaging |  |  |

## Test Cases

### 1. Chooser entry points

All three routes present the same template-chooser sheet on the launcher window:

- **File ▸ New ▸ "Site"** (⇧⌘N) — note ⌘N is New Page, not New Site.
- Dock menu **"New Site"**.
- Launcher **Add Site → "Create new site…"**.

### 2. Chooser: category sidebar, labels, selection

One screen (fixed 720×480 sheet; footer **Cancel / Create**):

- **Left: category sidebar** (#1452) — a standard macOS sidebar list of six categories, each
  with an SF Symbol, in this order: **Business website, Personal website, Blog, Portfolio,
  Organization website, Blank website**. No "Hosted community" entry (communities are a
  separate creation flow). The chooser opens on **Blank website**. Arrow keys move the
  selection; a category can never be deselected.
- **Right: the grid** — title **"Choose a Template"**; theme cards filtered to the selected
  category. On Blank the styles appear under headings: **Digital** (Cyberpunk, Glassmorphism),
  **Clean and clear** (Formal / Technical, Structured / Conceptual, Blank CSS), **Warm and lively**
  (3D Corporate Memphis, Friendly / Approachable, Playful / Expressive), **1900 to 1979** (Arts and
  Crafts, Raygun Gothic, Atompunk, Space Age, Hippie, Brutalism) and **1980s and 1990s** (Cassette
  Futurism, Silicon Dreams, Global Village Coffeehouse, Old Web, Food Court). Each card
  is a picture of the theme's page with name + description; in dark mode it is the dark page.
  "Cyberpunk" is pre-selected. The search field keeps the themes that have each word in their name,
  description or purpose. The selected theme is always one of the results (search for "kids": Playful /
  Expressive is selected), and **Create** is off when nothing matches.
- **Ported packs** (#1179): a pack's card renders its committed `thumbnail.png` — a real
  screenshot of the pack's homepage — instead of the synthesized two-color mock, and
  switching to that pack's category pre-selects it. All five chooser categories now have a
  flagship pack: **Business** → *AstroWind* (#1649), **Personal website** → *Cactus*
  (#1650), **Blog** → *AstroPaper* (#1651), **Portfolio** → *Starfolio* (#1652),
  **Organization website** → *Astroplate* (#1653). Creating from one must produce a site
  whose homepage matches the thumbnail's layout, not the base chassis.
- **Categories with no pack:** none — every non-Blank category now has a flagship pack, so
  the empty-grid / "No themes in this category yet" state described in earlier revisions of
  this doc no longer applies to any of them; Blank has the styles.
- Single click selects (accent ring); **double-click creates immediately**.
- **Create** is the default button (Return). No name field, no domain question, no separate
  site-type step, no content step, no save panel (#1071) — the category choice *is* the
  site-type input, recorded as `SITE_TYPE` for non-Blank categories (case 5).
- Cancel must dismiss with nothing on disk.

### 3. Sandbox grant + silent save location

Expected:

- First creation on a sandboxed build usually does **not** raise a "Grant Access" open panel — the app's own iCloud container needs no such grant. The panel only appears when iCloud is unavailable and the site root falls back to `~/Sites/`; in that case granting proceeds and it must not re-prompt for subsequent sites in the same root.
- The package lands at `Untitled.anglesite` in the sites root with no panel shown; a second run in the same session lands `Untitled 2.anglesite`.

### 4. Building checklist completes clean

Expected, in order, all check off: created the website file → copied the template → applied your theme → prepared the starter content → installing → registering → done. On a clean build the chooser dismisses itself and the site window opens.

- Warnings (⚠️ rows, e.g. "git init skipped", "Dependency baseline not saved") keep the chooser open with "…something above needs attention" and an **"Open Website Anyway"** button — record any warning verbatim; a clean run should have none.
- Failures at *create folder*, *copy template*, or *register* are fatal and must roll back the half-written package (verify no orphan `Untitled.anglesite` remains after a forced failure, if simulated).

### 5. Package layout + marker on disk

(Substitute your iCloud "Anglesite" folder for `~/Sites/` below if iCloud is available on the test machine.)

Inspect `~/Sites/Untitled.anglesite/`:

- `Info.plist` marker with format version 1, a stable site UUID, display name "Untitled", created date.
- `Source/` — the Astro project: `package.json` (name `anglesite-site`), `astro.config.ts`, `src/`, `public/`, `scripts/`, `worker/`, `.site-config`.
- `.site-config` contains: `SITE_NAME=Untitled`, `DOMAIN_CHOICE=later`, `THEME`, `CF_PROJECT_NAME=untitled`, and the real `ANGLESITE_VERSION` (not the `1.0.0` placeholder); **must not contain** `SITE_TYPE` or `TAGLINE` for this Blank-category run. *(A site created from a category with a ported pack — Business or Blog — must instead contain `SITE_TYPE=<category>`, e.g. `SITE_TYPE=business` (#1452), and its `Source/src/` must carry the pack's overlay: for Blog, `src/styles/global.css` starts with the AstroPaper pack header and `src/components/SiteHeader.astro` exists.)*
- `Config/` exists beside `Source/` with the dependency baseline; `Config/` is **not** inside the git repo.
- Excluded from the copy: `scripts/scaffold.sh`, `scripts/themes.ts`, `scripts/themes.json`, `scripts/check-pack.ts`, `scripts/build-packs.sh`, `packs/`, `scripts/*.test.ts`, `integrations/`, `node_modules/`.
- When the package landed in the iCloud folder, any sync indicator (toolbar/inspector) showing this site as iCloud-sync-eligible is **expected, not a regression**: since #865 new sites are created inside the iCloud container, so `ICloudSyncEligibility` (#881) is now true by default rather than only for deliberately-relocated sites.

### 6. Git repo with initial commit (#697)

In `Source/`:

```sh
git -C ~/Sites/Untitled.anglesite/Source log --oneline
git -C ~/Sites/Untitled.anglesite/Source status --porcelain
```

Expected:

- Exactly one commit, message **"Initial commit"**, containing the scaffold *after* theme + homepage writes (working tree clean, or nearly — record any uncommitted paths).
- No `.env` / `.env.*` files staged in the commit.
- This is the regression guard for #697: a zero-commit repo makes the container's `git checkout HEAD` hydration fail and the site can never preview.

### 7. Site window opens; dev server auto-boots

Expected without any user action after the chooser:

- The "Untitled" window opens (launcher dismisses) and the preview pane enters `.starting`: **"Starting dev server for Untitled…"** with a determinate progress bar walking through its three steps (VoiceOver reads "Starting dev server…" → "Building site…" → "Connecting to preview…"; the one-line terminal under the bar shows a joke for each), plus an ungated **"Show Logs"** disclosure with the log of this start and an **"Open Debugger"** button that opens the Debug window.
- Debug logs show the container path: image import, VM boot, guest `git clone` of `Source/`, `npm install`, `astro dev`, MCP sidecar, vsock proxies. Record cold-start wall-clock time (first boot includes `npm install` — minutes is normal; a silent stall in "Building site…" beyond ~10 min is a fail).
- The preview URL is loopback (`http://127.0.0.1:<os-assigned port>`) — never a guest IP.

### 8. Preview renders the owner's homepage

Expected once ready:

- Homepage shows the sign, the **template placeholder** ("Hello, internet" — the owner edits it in the preview), the "Under construction" picture and a dashed note for the owner; the chosen theme's colors are visibly applied. The sign is spray paint in light mode and neon in dark mode.
- `/about/`, `/blog/` and `/indiemark/` each have a note for the owner. `/blog/` lists the sample post "Make this site yours" with a **Draft** label; `/rss.xml` returns a feed without it.
- Control-click the sign, the picture or a note, then **Delete**: it goes away.
- After a publish, no page has a note for the owner, and `/blog/` says "The first post is on its way."
- The window's subtitle shows the live preview URL.

### 9. Recents, window chrome, Finder behavior

- The site appears in the launcher list (green check), **File ▸ Open Recent**, and the Dock menu.
- Window title is "Untitled". Note whether a title-bar proxy icon appears (not currently wired — evidence for #680).
- In Finder the package is a single opaque document ("Anglesite Site"); double-clicking it opens/focuses the site in Anglesite. `cd`, `git`, and an external editor still descend into `Source/` normally.
- Quit and relaunch the app: the last-opened site auto-opens (MRU), skipping the launcher.

### 10. Window close tears down the runtime

Close the site window; within a few seconds no `com.apple.Virtualization` process remains, both vsock proxies are gone, and per-site ext4 artifacts are removed or accounted for (same bar as the container smoke doc).

### 11. Negative: Untitled numbering / cancelled grant

- Create two sites in a row without renaming → the second lands as **Untitled 2** (`Untitled 2.anglesite`), no clobber, no error. Also verify an *unregistered* `Untitled.anglesite` folder already sitting in the sites root is skipped the same way.
- (Fresh sandbox state) Cancel the Grant Access panel → the chooser aborts without creating anything; record whether the abort is communicated or silent.

### 12. Negative: unprovisioned runtime messaging

On a build without vendored container artifacts (or with them deliberately removed), opening the site must settle to the failed pane — ⚠️ **"Can't preview Untitled"** with the missing artifacts named, **Retry** and **Show Logs**, and **no host-subprocess fallback** (no host Node/npm processes spawned).

## Exit state for Part 3

"Untitled" open with a ready preview; git log shows the single initial commit.
