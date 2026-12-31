# Anglesite — Application Architecture

How Anglesite is built today: deterministic Swift and Apple Intelligence on the Mac, and all
JavaScript **inside the per-site container**, never as a host-spawned process. It started as the
end-state of the [Claude Code removal roadmap](superpowers/specs/2026-06-20-claude-code-removal-roadmap-design.md).

The diagram shows the trust and execution boundaries: what runs on the Mac, what runs in the
site container, what runs in the owner's Cloudflare account, and where each site's data lives.
[Who owns each kind of state](#who-owns-each-kind-of-state) says which copy counts.

```mermaid
flowchart TB
    user(["Site owner (non-technical)"])
    phone["iPhone / iPad app<br/>posts · previews and publishes through the Mac"]

    subgraph device["Mac — Anglesite.app (Swift host, sandboxed)"]
        direction TB
        subgraph frontdoors["Front-doors — one capability, many entry points"]
            gui["GUI controls / wizards<br/>(non-technical default)"]
            siri["Siri / Spotlight<br/>(App Intents)"]
            chat["Chat panel (optional)"]
        end
        fmbrain["FoundationModelAssistant<br/>FM brain · tool-calling orchestrator"]
        subgraph swift["Deterministic Swift"]
            b1["Bucket 1 hot-paths<br/>create_page/post · list_content · annotations"]
            b3["Bucket 3 wizards<br/>deploy · check · backup · integrations · themes"]
            gate["pre-deploy-check<br/>native security gate"]
        end
        mcpclient["MCPClient<br/>HTTP/WS transport"]
        webview["WKWebView<br/>live preview"]
        helper["Login-item helper<br/>answers paired devices"]
    end

    subgraph ai["Apple Intelligence — on device"]
        ondevice["On-device Foundation Models<br/>~3B + vision<br/>ApplyEditTool · SearchContentTool · Spotlight"]
    end

    subgraph pcc["Private Cloud Compute — Apple cloud, no external APIs<br/>(not wired: tier is an alias for on-device)"]
        pccgen["Bucket 5 heavy generation<br/>copy-edit · design-interview · social · repurpose<br/>labeled “runs on the on-device model”"]
    end

    subgraph container["Site container — per-site runtime<br/>(Apple Containerization on the Mac)"]
        direction TB
        mcpserver["Node MCP server"]
        subgraph js["All JS runs in-guest"]
            applyedit["apply_edit / undo_edit<br/>HTML/Astro patcher"]
            astro["Astro dev + build"]
            media["Sharp · Satori · Pagefind · Keystatic"]
        end
    end

    repo[("Site Source/<br/>git repo — source of truth")]
    config[("Site Config/<br/>app-owned, not in git")]

    subgraph account["The owner's Cloudflare account"]
        direction TB
        cf["The site's Worker<br/>pages · social endpoints"]
        emdash["EmDash, in that Worker<br/>only on an EmDash site"]
        cfdata[("D1 · KV · R2 · Durable Objects")]
        artifacts[("Artifacts<br/>backup of Source/")]
    end

    user --> gui & siri & chat
    gui --> swift
    siri --> swift
    siri --> fmbrain
    chat --> fmbrain
    fmbrain -->|on-device tier| ondevice
    fmbrain -.->|PCC tier — served on-device today| pccgen
    fmbrain -->|tool calls| swift
    fmbrain -->|tool calls| mcpclient
    b1 --> repo
    b3 --> gate
    mcpclient -->|"MCP HTTP/WS (#64)"| mcpserver
    mcpserver --> js
    applyedit --> repo
    astro --> repo
    repo -. mounted .-> container
    astro -->|dev server URL| webview
    gate -->|deploy| cf
    b3 --> config
    b3 -->|git push| artifacts
    cf --> cfdata
    emdash --> cfdata
    phone -->|WebRTC| helper
    phone -->|Micropub| cf
    helper -->|hands a publish to the app| b3
    helper --> container

    classDef appleTrust fill:#e3f2fd,stroke:#1565c0,color:#0d47a1;
    classDef containerBound fill:#fff3e0,stroke:#e65100,color:#e65100;
    classDef external fill:#fce4ec,stroke:#ad1457,color:#880e4f;
    classDef store fill:#f1f8e9,stroke:#558b2f,color:#33691e;
    class device,ai,pcc appleTrust;
    class container,js containerBound;
    class account,cf,emdash external;
    class repo,config,cfdata,artifacts store;
```

## Boundaries

| Boundary | What's inside | How it's crossed |
|---|---|---|
| **Mac (host)** | The Swift app: front-doors (GUI / Siri / chat), the `FoundationModelAssistant` orchestrator, deterministic Swift (Bucket 1 hot-paths + Bucket 3 wizards), the native `pre-deploy-check` gate, `MCPClient`, and the `WKWebView` preview hosting the block editor (`JS/wysiwyg-engine` — the one injected script and the only editing surface since #1957; its ops and page-bridge reports cross the single `wysiwyg` script-message namespace to `WYSIWYGCanvasController`). | User input; in-process Apple Intelligence API; `MCPClient` to the container. |
| **Apple Intelligence (on-device)** | The ~3B on-device Foundation Models + vision, with the registered FM `Tool`s (`ApplyEditTool`, `SearchContentTool`, Spotlight). | Called in-process by the FM brain; never leaves the device. |
| **Private Cloud Compute** | Heavy generation that exceeds the on-device ceiling (Bucket 5: copy-edit, design-interview, social, repurpose). Apple-operated. **Not wired yet:** the `.privateCloudCompute` tier is an *alias* for on-device until the PCC entitlement lands (see `2026-07-10-pcc-escalation-spike-notes.md`) — `FoundationModelTier.servingTier` resolves it to `.onDevice`, the advertised capabilities say "On-Device"/4K, and every feature designed for the tier shows a "Runs on the on-device model; results may be shorter" badge (#1965). External LLMs are **not** part of this boundary: per the revised LLM policy (2026-07-08) they exist only as an explicit Settings opt-in (`ExternalLLMBackend`, ACP agents) for the chat panel, and that opt-in discloses what leaves the Mac (page text + recent chat per request). | Intended: the FM brain escalates to the PCC tier over Apple's attested, encrypted channel. Today: nothing leaves the device on this path. |
| **Site container (per-site)** | **All JavaScript**: the Node MCP server and everything it drives in-guest — `apply_edit`/`undo_edit` (HTML/Astro patcher), the Astro dev server + build, Sharp, Satori, Pagefind, Keystatic — and Cloudflare's `cf`, which publishes. Apple Containerization is the runtime that owners get. `RemoteSandboxSiteRuntime` drives the same container on another host: one on the local network, a fallback for development that is set in Settings ▸ Advanced, or the owner's own Cloudflare account ([ControlWorker](../Workers/ControlWorker/README.md)), which no app screen offers yet. | The host reaches it only over the in-container **MCP HTTP/WS transport** (#64) and by running a command in the guest — not by host-spawning Node. |
| **Site `Source/` (git repo)** | The filesystem source of truth — the clonable, externally-editable unit. | Mounted into the container; written by the in-guest JS and by Swift Bucket-1 hot-paths; read by `WKWebView` via the dev server. |
| **Site `Config/`** | What the app knows about the site and its infrastructure: settings, resource ids, the generated `cloudflare.config.ts`, publish history. Never in git. | Read and written by Anglesite only. A deploy copies the files that `cf` needs into the guest. |
| **The owner's Cloudflare account** | The published site: one Worker, with its static files, the social endpoints that the owner turned on, and their data. On an EmDash site the same Worker also renders the articles and serves EmDash's admin. | A deploy runs only after the native `pre-deploy-check` gate passes. The app reads the results back over HTTPS. |
| **Backup repository** | A copy of `Source/`'s history: [Cloudflare Artifacts](superpowers/specs/2026-08-15-cloudflare-artifacts-repo-host-design.md) by default, or GitHub (#1266). | Pushed in-process with libgit2, never from the container. |
| **iPhone and iPad** | Posting straight to the site over Micropub, and "Edit Site": the preview and publishing of a site that runs on the paired Mac ([design](superpowers/specs/2026-08-03-anywhere-runtime-webrtc-design.md), #1208, #1432). "Edit Site" is off in a build until its Info.plist turns it on (`DeviceConnections`). | WebRTC to the login-item helper, which refuses a device that the Mac has not paired. The helper doesn't publish: it hands the request to the app (`RemotePublishMailbox`), which runs the same publish with the same checks. |

## Two kinds of site

A site is one kind for its whole life, chosen in New Site and recorded in the package's
`Info.plist` (`AnglesitePackage.SiteKind`):

- **An Anglesite site** keeps its posts and pages in `Source/`. It publishes as static files, with
  a Worker for the endpoints that the owner turned on.
- **An EmDash site** keeps its articles and media in EmDash, in the owner's Cloudflare account. Git
  holds only its pages, layout and theme. One Worker renders it on request.

`SiteEditingSurfaces` turns the kind into what the app offers: ask it, and don't compare kinds. The
reasons are in
[`specs/2026-09-28-external-cms-content-source-decision.md`](specs/2026-09-28-external-cms-content-source-decision.md).

## One publish

Publish Site, background publishing, Siri, Shortcuts, AppleScript and a paired iPhone all publish
through the site's open window: `DeployModel` holds what the owner sees and answers, and
`PublishSequence` holds the steps. A new step goes there once. `DeployCommand` inside it builds the
site, runs the gate and hands the result to one `DeployTarget`: Cloudflare, or GitHub Pages.

## One site window

`SiteWindowModel` holds what one open site shows: the panes, the preview, the editors and the
inspectors. What the owner can do there is in types of their own, which the window makes and gives
closures for the few things that they need from it.

| Type | What it holds |
|---|---|
| `SitePublishing` | Publishing now or in the background, pausing it, and going back to an earlier version. |
| `SiteContentActions` | Creating, duplicating, deleting and publishing pages, posts and components, with ⌘Z. |
| `SiteSocial` | The reader, followers, contacts, communities, comments, and the move from Mastodon. |
| `SiteDomainTools` | The domain, its DNS records, email, and the site's security and search settings. |
| `SiteAssistants` | The sheets that help: Style Guide, Review Copy, Design Interview, Apply a Theme and others. |

A new command goes in the type that owns its subject, not in `SiteWindowModel`. These types know no
window, so their tests don't need one.

## Who owns each kind of state

Each fact has one owner. A copy in another place is a cache or a record of what was sent, and the
owner wins when they differ. A new feature picks its row here before it writes a file.

| State | Owner | Where | How it's written |
|---|---|---|---|
| Posts and pages, media, theme | Git | `Source/` | The editors, the in-guest patcher, or any tool in a clone. |
| Articles and media of an EmDash site | EmDash | D1 and R2 | EmDash's admin. The app never copies them into `Source/`. |
| Build input of the template | Git | `Source/.site-config` | `SiteConfigFile.update`, which holds one lock per file. |
| What the owner declared: domain, DNS records, email, active Workers, experiments, typography, publish destination | Git | `Source/anglesite.json` ([schema](anglesite-json-schema.md)) | `DomainConfigStore.update`, which merges and keeps unknown keys. |
| Webmentions, Fediverse replies and Bluesky replies that the site shows | Cloudflare, or Bluesky for its own replies | The Worker's D1; Bluesky | A sync writes the full current set to `Source/data/interactions/` and commits it, so the replies stay with the site ([decision](specs/2026-06-29-c3-received-interaction-canonicality.md)). The next sync undoes a hand edit there. |
| Members and announced posts of a hosted community | Cloudflare | The Worker | The same: a sync writes the full current set to `Source/data/`. |
| App settings of one site, ids of its Cloudflare resources, deploy markers | The app | `Config/settings.plist` | `SiteConfigStore.update`, never a load and a later save. |
| The owner's forms: the fields of each one | Git | `Source/forms.json` | The app writes it. The page and the site's Worker read it (`src/lib/form-fields.ts`), so the Worker refuses an answer that the form can't have. |
| The Turnstile widget for the forms | Cloudflare | `TURNSTILE_SITE_KEY` in `.site-config` | A publish makes the widget when a form asks for it (`TurnstileWidgets`). Its secret goes only to the Worker. Without the secret, the Worker takes the form without the check. |
| What the owner keeps private: contacts, the chat history, the learned style of the site | The app | `Config/contacts.json`, `chat-history.jsonl`, `conventions.json` | One store for each file. There is no other copy, and it never goes in git. |
| Messages from the site's forms | The app | `Config/messages/`, one file each | The Worker holds them in KV until the app fetches them (`InboxSubmissionSync`, `FormMessageStore`). Never in git, which keeps a message after the owner deletes it. |
| Worker configuration | The app | `Config/cloudflare.config.ts` | Generated again at each publish. Don't edit it. |
| Records of what was published or sent: versions, routes, webmentions, syndicated posts, Fediverse outbox | The app | `Config/*.json` | One store for each file. Losing one can send things twice. |
| The site's followers, its Fediverse inbox, private feeds, experiment counts | Cloudflare | The Worker's D1, KV and Durable Objects | The Worker. The app shows them and doesn't own a copy. |
| Which version is live | Cloudflare | The Worker's deployments | `cf` at publish time. `Config/publish-history.json` is the app's record of it. |
| Sign-ins, tokens and signing keys | The Mac | The Keychain (`SecretStore`) | Never in `Source/`, `Config/` or a log. |
| Git history between two Macs | Git | `Config/sync/source.bundle`, in iCloud Drive | `SyncEngine`. The live repository is `Config/repo.nosync`, which iCloud skips. |

The test for a file that could go either way is in
[`specs/2026-09-08-site-file-ownership-classification-decision.md`](specs/2026-09-08-site-file-ownership-classification-decision.md):
if the owner deleted the Cloudflare account, would the repo still describe the site correctly? If
yes, it belongs in `Source/`. Private data is the exception: it goes in `Config/`, because everyone
with the repository can read `Source/`.

## First-party infrastructure

Decision D7 (`specs/2026-09-08-product-direction-review-decisions.md`): the app is not a pure
desktop client. It depends on a small set of services Anglesite operates — everything under and
including `anglesite.dwk.io`, plus the `@dwk/workers` catalog — and these are accepted, documented
first-party dependencies rather than incidental ones. They do not appear in the diagram above
because none of them sits on the content path: the site's `Source/` repo and the deploy to
Cloudflare work without them, and every one degrades rather than blocks when unreachable.

| Dependency | What the app uses it for | Trust posture |
|---|---|---|
| **`auth.anglesite.dwk.io`** | The Cloudflare OAuth callback (`CloudflareOAuthClient.redirectURI` → `/oauth-callback`) and the AT Protocol OAuth client metadata (`ATProtoOAuthClient.clientID` → `/atproto/client-metadata.json`). It relays authorization codes back to the app; it never holds a long-lived token. | Anglesite-operated. A sign-in that can't reach it fails with a retry, never a silent fallback. |
| **`anglesite.dwk.io`** | Product site and the in-app **Help ▸ Send Feedback** link. | Anglesite-operated; informational only. |
| **Screening model assets** (`models.anglesite.dwk.io/kev-0.5b/<version>/`) | The Kev-0.5B decision model the comment spam screen runs on-device (#2059); ~1 GB, downloaded on demand by `KevModelDownloader` when the owner accepts the offer or asks in Settings ▸ General (#2068). | **Pinned, not floating.** The base URL and the manifest's SHA-256 live in `scripts/kev/kev-assets.lock.json` (surfaced as the generated `KevModelAssetPin`). The manifest is discarded unless its bytes hash to the pin; every file it lists is verified against the manifest's per-file digest and size in a staging directory, and only a fully verified set is moved into the model directory — a tampered or truncated download leaves no partial install. With no digest pinned the download is never offered. The pin moves only through `scripts/kev/bump-kev-assets.sh`; `--check` runs in CI. |
| **Worker catalog** (`davidwkeith/workers` — `catalog.json`, `conformance/status.json`, read via `raw.githubusercontent.com`) | `catalog.json` supplies the worker descriptors and dynamic-route claims that `WorkerComposition` turns into `cloudflare.config.ts` at deploy time; `conformance/status.json` is advisory text in the deploy log. | **Pinned, not floating.** `WorkerCatalogFetcher` and `WorkersConformanceFetcher` fetch at the commit recorded in `scripts/worker-catalog.lock.json` (surfaced to Swift as the generated `WorkerCatalogPin`) and verify the SHA-256 of the body before parsing or caching it. A digest mismatch is logged and the last *verified* cached copy is served; with no cache, the catalog is empty (static-only deploy) — unverified bytes never reach the deploy pipeline. The pin moves only through `scripts/bump-worker-catalog.sh`, which prints the manifest diff for review; `--check` runs in CI so the lock and the generated constants can't drift. |

Nothing here is owner-facing: a catalog that fails verification is a log line in the debug pane,
not a sheet — the owner's surface carries no infrastructure vocabulary (decision D1).

## Notes

- **One capability, one implementation, many front-doors.** A GUI button, "Hey Siri…", and a
  chat request all call the same Swift function or in-container tool — never a second copy.
- **The security gate is unbypassable.** `pre-deploy-check` is native deterministic Swift,
  not an LLM hook, so it cannot be prompt-injected or talked out of running. The *script* it
  executes lives in the site's `Source/`, so the app also pins its hash and restores it on
  mismatch (decision D5, `specs/2026-09-08-product-direction-review-decisions.md`).
- **Amended 2026-09-08:** the PCC tier in the diagram is the intended escalation path, not a live one; see the boundary table. Until it lands, the tier is a labeled alias for on-device (#1965) — flip `FoundationModelTier.servingTier` when the entitlement arrives and the badges disappear on their own.
- **`Source/` holds content; `Config/` holds infrastructure (D6, #1960).** The generated
  `cloudflare.config.ts` and the deploy markers (`workerDeployed` / `workerProvisioned` /
  `sourceBundleBucket` in `settings.plist`) live in the package's `Config/`, never in the git
  repo; the deploy path stages `cloudflare.config.ts` into the guest before every `cf` call that
  reads it. `.site-config`'s template-read keys, `annotations.json` and `docs/design-rationale.md` /
  `docs/brand.md` are content and stay committed — the full classification and the test that
  decides a borderline file are in
  [`specs/2026-09-08-site-file-ownership-classification-decision.md`](specs/2026-09-08-site-file-ownership-classification-decision.md).
- **No Node runs on the host.** The host-spawned Node sidecar and the embedded host Node are
  retired (#66/#69/#70).
