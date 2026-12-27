#!/usr/bin/env node
/**
 * Proves that `anglesite-gate` cancels a publish on a built EmDash site (#2089).
 *
 * `scripts/check-emdash-overlay.sh` builds an EmDash site the way the app scaffolds one and
 * checks that the gate's id and policy are in the server bundle. This script boots that build
 * the way #2087's smoke test did — `astro preview` on workerd, with a local D1 as EmDash's `DB`
 * and a local R2 bucket as `MEDIA` — and drives EmDash's content API against it:
 *
 * 1. A draft whose body holds a secret is refused by `content:beforePublish`
 *    (`422 PUBLISH_REJECTED`), with exactly the reason the site's own pinned
 *    `scripts/emdash-gate/policy.ts` computes for that draft; it stays a draft and its page is
 *    not served.
 * 2. A clean draft (one the same policy allows) publishes and its page renders.
 * 3. An article whose body carries a pasted `<script>`, inline event handlers and `javascript:`
 *    links renders with none of them left (#2233): EmDash's renderer strips them, so the publish
 *    gate and render backstop don't run the deploy scan's inline checks (#2228, #2232). The
 *    page is run through those same pinned checks, so an EmDash upgrade that loosens its
 *    sanitizer, or a template block that renders raw markup, fails here.
 * 4. When the build was given Anglesite's composed Worker config (check-emdash-overlay.sh stages
 *    one), the site's social endpoints run in the same Worker (#2162): a social route answers
 *    from the template Worker's handler, and the pages advertise it.
 * 5. An article's main picture (#2754) is offered as WebP in smaller sizes, with the original still
 *    in `src`, and a picture that can't be converted comes back from those same addresses as the
 *    original. Locally the `IMAGES` binding is Cloudflare's simulator, so this shows what the site
 *    does when the binding fails, not that a real account's monthly limit makes it fail.
 *
 * Headless EmDash: the site's `package.json` names `seed/seed.json`, which EmDash applies on the
 * first request (the `articles` collection), and its migrations run then too. EmDash's setup
 * wizard needs a passkey, so the admin user and an API token are written straight into the local
 * D1 with `cf d1 raw --local` (an `ec_pat_` token is stored as the base64url SHA-256 of itself),
 * the same store workerd reads.
 *
 * The site is built with `@astrojs/cloudflare` 15 into Cloudflare's Build Output v1
 * (scripts/build-output.ts), from the `cloudflare.config.ts` check-emdash-overlay.sh stages: its
 * bindings (EmDash's D1 as `DB`, R2 as `MEDIA`) are the ones the preview gives the Worker.
 *
 * The site directory is left as the build made it: the built Worker's `worker.config.json`
 * (staged with the ActivityPub secrets for the run) is restored, and `.cloudflare/state/` (the
 * local D1, R2 and KV, which hold the test drafts and their secret) and the run's `.dev.vars`
 * are removed on every exit path.
 *
 * Usage: node scripts/check-emdash-gate-runtime.mjs <site-dir>
 *   <site-dir> is a built EmDash site (`.cloudflare/output/v1/` present, dependencies installed),
 *   e.g. the `Source/` under scripts/check-emdash-overlay.sh's work dir.
 *
 * The server's log is printed when a check fails.
 */

import { spawn, spawnSync } from "node:child_process";
import { createHash, generateKeyPairSync, randomBytes } from "node:crypto";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { createServer } from "node:net";
import { constants as osConstants } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const BOOT_TIMEOUT_MS = 180_000;
const REQUEST_TIMEOUT_MS = 60_000;
const STOP_GRACE_MS = 10_000;
const KILL_GRACE_MS = 1_000;

/** The binding the overlay's astro.config.ts reads for EmDash's database (`EMDASH_BINDINGS`). */
const DB_BINDING = "DB";

// Everything the exit paths read is declared before the first `fail()` can run.
/** Everything the preview server printed, shown when a check fails. */
let serverLog = "";
/** @type {import("node:child_process").ChildProcess | undefined} */
let server;
let stopped = false;
/** The built Worker's config as the build wrote it; `undefined` until the site has been checked. */
let originalWorkerConfig;

const site = resolve(process.argv[2] ?? "");
/** The default Worker of the build's Build Output v1 (scripts/build-output.ts). */
const workerDir = join(site, ".cloudflare", "output", "v1", "workers", "default");
const workerConfigPath = join(workerDir, "worker.config.json");
const siteCloudflareConfigPath = join(site, "cloudflare.config.ts");
/** Where `astro preview` and `cf d1 raw --local` keep local D1, R2 and KV for this site. */
const localStateDir = join(site, ".cloudflare", "state");
/**
 * Local secrets for the run: the ActivityPub keys and publish token Publish Site pushes (#2168),
 * beside the site's `cloudflare.config.ts`, where the preview reads them.
 */
const devVarsPath = join(site, ".dev.vars");
const astroBin = join(site, "node_modules", "astro", "bin", "astro.mjs");
const cfBin = join(site, "node_modules", "cf", "bin", "cf");
const tsxBin = join(site, "node_modules", "tsx", "dist", "cli.mjs");
const policyModule = join(site, "scripts", "emdash-gate", "policy.ts");
const preDeployModule = join(site, "scripts", "pre-deploy-check.ts");
const clientHeadersPath = join(workerDir, "assets", "_headers");
// The value check-emdash-overlay.sh writes into the site's .site-config before building (#2133).
const siteConfigPath = join(site, ".site-config");
const SITE_CONFIG_THEME_COLOR = existsSync(siteConfigPath)
  ? readFileSync(siteConfigPath, "utf-8").match(/^PWA_THEME_COLOR=(.+)$/m)?.[1]?.trim()
  : undefined;

function fail(message) {
  console.error(`✗ ${message}`);
  if (serverLog) {
    console.error("--- astro preview log ---");
    console.error(serverLog.trimEnd());
    console.error("--- end of astro preview log ---");
  }
  killServer();
  process.exit(1);
}

function check(condition, message) {
  if (!condition) fail(message);
  console.log(`✓ ${message}`);
}

function serverRunning() {
  return server !== undefined && server.pid !== undefined && server.exitCode === null && server.signalCode === null;
}

/** Signals the server's whole process group (`detached`), so workerd goes with it. */
function signalServer(signal) {
  try {
    process.kill(-server.pid, signal);
  } catch {
    // Already gone.
  }
}

/**
 * Puts the site directory back as the build left it. Nothing is touched until the site has been
 * validated and its config read: before that, `site` may be the working directory of a bad call.
 */
function restoreSite() {
  if (originalWorkerConfig === undefined) return;
  writeFileSync(workerConfigPath, originalWorkerConfig);
  rmSync(localStateDir, { recursive: true, force: true });
  rmSync(devVarsPath, { force: true });
}

/** The orderly stop: SIGTERM, a grace period for workerd to shut down, then SIGKILL. */
async function stopServer() {
  if (stopped) return;
  stopped = true;
  if (serverRunning()) {
    const exited = new Promise((resolveExit) => server.once("exit", () => resolveExit(false)));
    signalServer("SIGTERM");
    if (await Promise.race([exited, sleep(STOP_GRACE_MS).then(() => true)])) signalServer("SIGKILL");
  }
  restoreSite();
}

/** A synchronous pause for the exit paths, where there is no event loop left to wait on. */
function pauseSync(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

/** The stop for a failure or a signal, where the process is about to exit. */
function killServer() {
  if (stopped) return;
  stopped = true;
  if (serverRunning()) {
    signalServer("SIGTERM");
    pauseSync(KILL_GRACE_MS);
    signalServer("SIGKILL");
  }
  restoreSite();
}

for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
  process.on(signal, () => {
    killServer();
    process.exit(128 + osConstants.signals[signal]);
  });
}
process.on("exit", killServer);

if (!process.argv[2]) fail("usage: check-emdash-gate-runtime.mjs <site-dir>");
for (const required of [workerConfigPath, siteCloudflareConfigPath, policyModule, preDeployModule, clientHeadersPath, astroBin, cfBin, tsxBin]) {
  if (!existsSync(required)) fail(`not a built EmDash site: missing ${required}`);
}
// The run writes .dev.vars and removes it after; it must not take the owner's with it.
if (existsSync(devVarsPath)) fail(`the site already has ${devVarsPath}; this check writes its own`);
/** The deployed Worker's config, as the build wrote it from the site's cloudflare.config.ts. */
const workerConfigText = readFileSync(workerConfigPath, "utf8");
const workerConfig = JSON.parse(workerConfigText);
const serverEntry = join(workerDir, "bundle", workerConfig.manifest?.mainModule ?? "entry.mjs");
if (!existsSync(serverEntry)) fail(`not a built EmDash site: missing ${serverEntry}`);
/** EmDash's D1 database, which the run seeds with an admin user. */
const emdashDatabase = workerConfig.env?.[DB_BINDING];
if (emdashDatabase?.type !== "d1" || typeof emdashDatabase.id !== "string") {
  fail(`the site's cloudflare.config.ts has no D1 database bound as ${DB_BINDING} (check-emdash-overlay.sh stages one)`);
}
if (!(workerConfig.compatibilityFlags ?? []).includes("nodejs_compat")) fail("the Worker config doesn't turn on nodejs_compat");
/** Whether the build carries the social endpoints' bindings (a staged composed config, #2162). */
const composesSocial = workerConfig.env?.WEBMENTION_QUEUE?.type === "queue";
originalWorkerConfig = workerConfigText;

async function freePort() {
  return new Promise((resolvePort, reject) => {
    const probe = createServer();
    probe.once("error", reject);
    probe.listen(0, "127.0.0.1", () => {
      const { port } = probe.address();
      probe.close(() => resolvePort(port));
    });
  });
}

/** The secrets Publish Site pushes to a Worker that composes ActivityPub (#2168). */
const ACTIVITYPUB_SECRETS = ["AP_PRIVATE_KEY", "AP_PUBLIC_KEY", "AP_PUBLISH_TOKEN"];

/**
 * The ActivityPub secrets, as local `.dev.vars` beside the site's config, so the actor runs.
 * The Cloudflare Vite plugin gives a Worker run locally only the `.dev.vars` values its config
 * declares as secret bindings, and Anglesite's cloudflare.config.ts doesn't declare these (a
 * deploy keeps a Worker's secrets), so the built Worker's config declares them for the run.
 */
function stageActivityPubSecrets() {
  const staged = JSON.parse(originalWorkerConfig);
  for (const name of ACTIVITYPUB_SECRETS) staged.env = { ...staged.env, [name]: { type: "secret" } };
  writeFileSync(workerConfigPath, JSON.stringify(staged));
  const { privateKey, publicKey } = generateKeyPairSync("rsa", {
    modulusLength: 2048,
    publicKeyEncoding: { type: "spki", format: "pem" },
    privateKeyEncoding: { type: "pkcs8", format: "pem" },
  });
  const quoted = (pem) => JSON.stringify(pem.trim());
  writeFileSync(devVarsPath, [
    `AP_PRIVATE_KEY=${quoted(privateKey)}`,
    `AP_PUBLIC_KEY=${quoted(publicKey)}`,
    `AP_PUBLISH_TOKEN=${randomBytes(32).toString("hex")}`,
    "",
  ].join("\n"));
}

/**
 * The ActivityPub outcome on the first server-log line `pattern` (one capture) matches after
 * offset `since` (`serverLog.length` before the action), waiting for it: syndication runs after
 * EmDash has answered.
 */
async function loggedActivityPub(pattern, since) {
  for (let waited = 0; waited < 20_000; waited += 250) {
    const found = serverLog.slice(since).match(pattern);
    if (found) return found[1];
    await sleep(250);
  }
  return undefined;
}

/** The outcome a syndication log line reports for the entry `id`. */
const syndicatedEntry = (id) => new RegExp(`syndicated \\S+ \\(entry ${id}\\): ActivityPub (\\w+)`);

async function request(base, path, { method = "GET", token, body } = {}) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) {
    headers["Content-Type"] = "application/json";
    // EmDash's CSRF check for unsafe methods; a bearer token is exempt, but the header is cheap.
    headers["X-EmDash-Request"] = "1";
  }
  const response = await fetch(new URL(path, base), {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
    redirect: "manual",
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  const text = await response.text();
  let json;
  try {
    json = JSON.parse(text);
  } catch {
    json = undefined;
  }
  return {
    status: response.status,
    text,
    json,
    contentType: response.headers.get("content-type"),
    csp: response.headers.get("content-security-policy"),
  };
}

/** A Portable Text body the way EmDash stores one. */
function portableText(text) {
  return [{ _type: "block", _key: "b1", style: "normal", markDefs: [], children: [{ _type: "span", _key: "s1", text, marks: [] }] }];
}

/**
 * What the site's own pinned policy decides for a draft — the same `scripts/emdash-gate/policy.ts`
 * the server bundle was built from — so the reason EmDash returns is compared with the source of
 * that copy rather than with a transcription of it here. Evaluated with the site's `tsx`, since
 * the policy is TypeScript with extension-less imports.
 */
function pinnedPolicyDecision(slug, data) {
  const script = [
    `import { decidePublish, publishIssues } from ${JSON.stringify(pathToFileURL(policyModule).href)};`,
    "const event = { collection: 'articles', content: JSON.parse(process.env.ANGLESITE_GATE_CONTENT) };",
    "console.log(JSON.stringify({ decision: decidePublish(event) ?? null, categories: publishIssues(event).map((issue) => issue.category) }));",
  ].join("\n");
  const result = spawnSync(process.execPath, [tsxBin, "--eval", script], {
    cwd: site,
    encoding: "utf8",
    timeout: 60_000,
    env: { ...process.env, ANGLESITE_GATE_CONTENT: JSON.stringify({ slug, data }), FORCE_COLOR: "0", NO_COLOR: "1" },
  });
  if (result.status !== 0) {
    serverLog += `\n--- tsx policy evaluation ---\n${result.stdout}\n${result.stderr}\n`;
    fail(`could not evaluate the site's pinned policy (status ${result.status})`);
  }
  return JSON.parse(result.stdout.trim().split("\n").at(-1));
}

/**
 * The site's own pinned inline checks (`checkInlineScripts`, `checkInlineHandlers` from
 * `scripts/pre-deploy-check.ts`, #2228/#2232) run on a rendered page: the policy it was served
 * with (`csp`, the response's header), else the one the public `_headers` file serves, as the deploy
 * scan reads it. Returns that policy and the issues' messages. The page goes over stdin, since it
 * can outgrow an environment variable.
 */
function pinnedInlineIssues(html, csp) {
  const script = [
    `import { readFileSync } from "node:fs";`,
    `import * as gate from ${JSON.stringify(pathToFileURL(preDeployModule).href)};`,
    "const html = readFileSync(0, 'utf8');",
    `const csp = process.env.ANGLESITE_GATE_CSP || gate.cspFromHeaders(readFileSync(${JSON.stringify(clientHeadersPath)}, "utf8"));`,
    "const issues = [",
    "  ...gate.checkInlineScripts(html, 'page', gate.inlineScriptPolicy(csp), gate.cspScriptHash),",
    "  ...gate.checkInlineHandlers(html, 'page', gate.inlineAttributePolicy(csp), gate.cspScriptHash),",
    "];",
    "console.log(JSON.stringify({ csp, issues: issues.map((issue) => issue.message) }));",
  ].join("\n");
  const result = spawnSync(process.execPath, [tsxBin, "--eval", script], {
    cwd: site,
    input: html,
    encoding: "utf8",
    timeout: 60_000,
    env: { ...process.env, ANGLESITE_GATE_CSP: csp ?? "", FORCE_COLOR: "0", NO_COLOR: "1" },
  });
  if (result.status !== 0) {
    serverLog += `\n--- tsx inline-check evaluation ---\n${result.stdout}\n${result.stderr}\n`;
    fail(`could not run the site's pinned inline checks (status ${result.status})`);
  }
  return JSON.parse(result.stdout.trim().split("\n").at(-1));
}

async function bootPreview(port) {
  // `--ignore-lock` keeps `astro preview` in the foreground (it otherwise daemonises itself when
  // it detects an agent session), so this process owns the server and can stop it.
  server = spawn(
    process.execPath,
    [astroBin, "preview", "--host", "127.0.0.1", "--port", String(port), "--ignore-lock"],
    { cwd: site, detached: true, stdio: ["ignore", "pipe", "pipe"], env: { ...process.env, ASTRO_TELEMETRY_DISABLED: "1", FORCE_COLOR: "0", NO_COLOR: "1" } },
  );
  server.stdout.on("data", (chunk) => (serverLog += chunk));
  server.stderr.on("data", (chunk) => (serverLog += chunk));
  server.on("exit", (code, signal) => {
    serverLog += `\n[astro preview exited: code=${code} signal=${signal}]\n`;
  });

  const deadline = Date.now() + BOOT_TIMEOUT_MS;
  while (Date.now() < deadline) {
    if (server.exitCode !== null) fail(`astro preview exited before it was ready (code ${server.exitCode})`);
    // Vite's preview has no strict-port mode and falls back to another port when the requested
    // one is taken, so its "Local" line is the source of truth for where the server listens.
    const listening = serverLog.match(/\bLocal\s+http:\/\/127\.0\.0\.1:(\d+)\//);
    if (listening) {
      const base = `http://127.0.0.1:${listening[1]}`;
      try {
        // The first request runs EmDash's migrations and applies the site's seed.
        const health = await request(base, "/_emdash/api/health");
        if (health.status === 200 && health.json?.success === true) return base;
      } catch {
        // Not up yet.
      }
    }
    await sleep(1000);
  }
  fail(`astro preview did not answer /_emdash/api/health within ${BOOT_TIMEOUT_MS / 1000}s`);
}

/** Writes the admin user and an API token into the local D1 the running server reads. */
function createAdminToken() {
  const token = `ec_pat_${randomBytes(32).toString("base64url")}`;
  const hash = createHash("sha256").update(token).digest("base64url");
  const now = new Date().toISOString();
  const userID = "01ANGLESITEGATE0000000000";
  // Every interpolated value is generated here (ULID-shaped ids, a base64url token and hash, an
  // ISO timestamp); nothing comes from user input or the site.
  const sql = [
    `INSERT INTO users (id, email, name, role, email_verified, disabled, created_at, updated_at) VALUES ('${userID}', 'gate@anglesite.invalid', 'Anglesite gate check', 50, 1, 0, '${now}', '${now}')`,
    `INSERT INTO _emdash_api_tokens (id, name, token_hash, prefix, user_id, scopes, created_at) VALUES ('01ANGLESITEGATETOKEN00000', 'anglesite-gate check', '${hash}', '${token.slice(0, 11)}', '${userID}', '["admin"]', '${now}')`,
  ].join("; ");
  const result = spawnSync(
    process.execPath,
    [cfBin, "d1", "raw", emdashDatabase.id, "--local", "--sql", sql],
    { cwd: site, encoding: "utf8", timeout: 120_000, env: { ...process.env, CI: "1", FORCE_COLOR: "0", NO_COLOR: "1" } },
  );
  if (result.status !== 0) {
    serverLog += `\n--- cf d1 raw ---\n${result.stdout}\n${result.stderr}\n`;
    fail(`cf d1 raw --local failed (status ${result.status})`);
  }
  return token;
}

/** The start tag of the only main picture (`u-photo`) on a page, or fails. */
function mainPictureTag(html, page) {
  const tags = html.match(/<img\b[^>]*\bclass="u-photo"[^>]*>/g) ?? [];
  check(tags.length === 1, `${page} shows one main picture`);
  return tags[0].replace(/&(?:amp|#38);/g, "&");
}

/** The addresses in a tag's `srcset`, by width. */
function srcsetAddresses(tag) {
  const srcset = tag.match(/\bsrcset="([^"]*)"/)?.[1] ?? "";
  return new Map(srcset.split(/,\s+/).filter(Boolean).map((candidate) => {
    const [address, width] = candidate.split(/\s+/);
    return [Number.parseInt(width, 10), address];
  }));
}

/** Fetches a file from the preview, following no redirect: a page's own addresses need none. */
async function download(base, address) {
  const response = await fetch(new URL(address, base), { redirect: "manual", signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS) });
  return { status: response.status, contentType: response.headers.get("content-type"), bytes: Buffer.from(await response.arrayBuffer()) };
}

/**
 * Publishes an article whose main picture is `file`, through EmDash's API as its editor does, and
 * returns the picture's address and its id in the media library. `size` is what the editor's
 * browser measured.
 */
async function publishWithPicture(base, token, { slug, title, file, name, size }) {
  const form = new FormData();
  form.append("file", new Blob([file], { type: "image/jpeg" }), name);
  form.append("width", String(size.width));
  form.append("height", String(size.height));
  const uploaded = await fetch(new URL("/_emdash/api/media", base), {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "X-EmDash-Request": "1" },
    body: form,
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  const answer = await uploaded.text();
  check(uploaded.status === 201, `EmDash stores ${name} (HTTP ${uploaded.status}: ${answer.slice(0, 200)})`);
  const { id, storageKey } = JSON.parse(answer).data.item;
  const draft = await request(base, "/_emdash/api/content/articles", {
    method: "POST",
    token,
    body: { slug, status: "draft", data: { title, summary: "With a picture", image: { provider: "local", id, alt: title }, content: portableText("See the picture.") } },
  });
  check(draft.status === 201, `an article with ${name} as its main picture is saved (HTTP ${draft.status}: ${draft.text.slice(0, 200)})`);
  const published = await request(base, `/_emdash/api/content/articles/${draft.json.data.item.id}/publish`, { method: "POST", token, body: {} });
  check(published.status === 200, `publishing it succeeds (HTTP ${published.status}: ${published.text.slice(0, 200)})`);
  return { id, address: `/_emdash/api/media/file/${storageKey}` };
}

/** The main picture of an article (#2754): smaller WebP copies, and the original when one can't be made. */
async function checkMainPicture(base, token) {
  // The `sharp` that Astro installs, found as scripts/webp-copies.ts finds it.
  const sharp = createRequire(createRequire(join(site, "package.json")).resolve("astro/package.json"))("sharp");
  const photoOf = (dimensions) =>
    sharp({ create: { ...dimensions, channels: 3, background: "#808080", noise: { type: "gaussian", mean: 128, sigma: 20 } } })
      .jpeg({ quality: 90 })
      .toBuffer();
  const size = { width: 1600, height: 900 };
  const photo = await photoOf(size);
  const { id, address } = await publishWithPicture(base, token, { slug: "harbor-photo", title: "Harbor photo", file: photo, name: "harbor.jpg", size });

  const page = await request(base, "/articles/harbor-photo/");
  const tag = mainPictureTag(page.text, "the article page");
  check(tag.includes(` src="${address}"`), "its main picture's src is the original");
  check(tag.includes(` width="${size.width}"`) && tag.includes(` height="${size.height}"`), "the page gives the original's width and height");
  const copies = srcsetAddresses(tag);
  check([...copies.keys()].join() === "640,1280,1600", `the page offers three sizes, none wider than the original (${[...copies.keys()].join(", ")})`);
  const shared = page.text.match(/<meta property="og:image" content="([^"]*)"/)?.[1];
  check(shared?.endsWith(address) === true, `the share image is the original (${shared})`);
  for (const [width, copyAddress] of copies) {
    const copy = await download(base, copyAddress);
    const metadata = copy.status === 200 ? await sharp(copy.bytes).metadata() : {};
    check(
      copy.contentType === "image/webp" && metadata.format === "webp" && metadata.width === width && copy.bytes.length < photo.length,
      `the ${width}-pixel address sends a WebP of that width (HTTP ${copy.status}, ${copy.contentType}, ${metadata.width} px, ${copy.bytes.length} of ${photo.length} bytes)`,
    );
  }
  const list = await request(base, "/articles/");
  const listed = srcsetAddresses(mainPictureTag(list.text, "the article list"));
  check([...listed.values()].join() === [...copies.values()].join(), "the article list offers the same copies, so they are converted once");

  // EmDash's "Replace" gives the picture a new file at the same address, here a portrait one, and
  // leaves the article as it was saved. The page must follow the new file's size.
  const portrait = { width: 900, height: 1600 };
  const form = new FormData();
  form.append("file", new Blob([await photoOf(portrait)], { type: "image/jpeg" }), "harbor.jpg");
  form.append("width", String(portrait.width));
  form.append("height", String(portrait.height));
  const replaced = await fetch(new URL(`/_emdash/api/media/${id}/replace`, base), {
    method: "PUT",
    headers: { Authorization: `Bearer ${token}`, "X-EmDash-Request": "1" },
    body: form,
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  });
  check(replaced.status === 200, `EmDash replaces the picture's file (HTTP ${replaced.status}: ${(await replaced.text()).slice(0, 200)})`);
  const replacedTag = mainPictureTag((await request(base, "/articles/harbor-photo/")).text, "the article page");
  check(
    replacedTag.includes(' width="900"') && replacedTag.includes(' height="1600"') && [...srcsetAddresses(replacedTag).keys()].join() === "640,900",
    "after that, the page gives the new file's size and offers copies of it",
  );

  // Bytes no decoder can read make the binding fail, as it also does when the month's free
  // conversions are used up. The visitor must still get the file that the owner uploaded.
  const damaged = Buffer.from("not a picture");
  const { address: damagedAddress } = await publishWithPicture(base, token, { slug: "damaged-photo", title: "Damaged photo", file: damaged, name: "damaged.jpg", size });
  const damagedPage = await request(base, "/articles/damaged-photo/");
  const damagedTag = mainPictureTag(damagedPage.text, "the page of the article with the damaged picture");
  check(damagedTag.includes(` src="${damagedAddress}"`), "its src is the original");
  const failing = srcsetAddresses(damagedTag);
  check(failing.size > 0, "it offers copies too, so the next check asks for one that can't be made");
  for (const [width, copyAddress] of failing) {
    const sent = await download(base, copyAddress);
    check(
      sent.status === 200 && sent.contentType === "image/jpeg" && sent.bytes.equals(damaged),
      `when the conversion fails, the ${width}-pixel address sends the original (HTTP ${sent.status}, ${sent.contentType})`,
    );
  }
}

async function main() {
  if (composesSocial) stageActivityPubSecrets();
  // A clean local store every run: D1 (migrations + seed run again on first request), R2, KV.
  rmSync(localStateDir, { recursive: true, force: true });

  if (!SITE_CONFIG_THEME_COLOR) fail("the site's .site-config has no PWA_THEME_COLOR to look for (check-emdash-overlay.sh sets one)");
  const base = await bootPreview(await freePort());
  console.log(`✓ astro preview is serving the EmDash site at ${base}`);

  const setup = await request(base, "/_emdash/api/setup/status");
  check(setup.json?.data?.seedInfo?.collections === 1, "EmDash applied the site's seed on first request");

  const token = createAdminToken();
  const me = await request(base, "/_emdash/api/auth/me", { token });
  check(me.status === 200 && me.json?.data?.role === 50, "the API token authenticates as an admin");

  // 1. A secret in the body trips the gate. Built at runtime and vendor-neutral, so it matches the
  //    gate's generic pattern without looking like a real provider's key (as in policy.test.ts).
  const secret = `api_key: ${"x".repeat(24)}`;
  const leakedData = { title: "Leaked key", summary: "A note", content: portableText(`Config notes: ${secret}`) };
  const expectedRefusal = pinnedPolicyDecision("leaked-key", leakedData);
  check(
    expectedRefusal.decision?.cancel === true && expectedRefusal.categories.includes("exposed-token") && expectedRefusal.decision.reason.length > 0,
    `the site's pinned policy refuses that draft for an exposed token: ${JSON.stringify(expectedRefusal.decision?.reason)}`,
  );

  const leaked = await request(base, "/_emdash/api/content/articles", {
    method: "POST",
    token,
    body: { slug: "leaked-key", status: "draft", data: leakedData },
  });
  check(leaked.status === 201 && typeof leaked.json?.data?.item?.id === "string", "a draft with a secret in its body is saved as a draft");
  const leakedID = leaked.json.data.item.id;

  const refused = await request(base, `/_emdash/api/content/articles/${leakedID}/publish`, { method: "POST", token, body: {} });
  check(refused.status === 422 && refused.json?.success === false, `publishing it is refused (HTTP ${refused.status}: ${refused.text.slice(0, 200)})`);
  check(refused.json?.error?.code === "PUBLISH_REJECTED", "EmDash reports the publish as cancelled by a content policy (PUBLISH_REJECTED)");
  check(refused.json?.error?.message === expectedRefusal.decision.reason, "the cancellation carries exactly the reason the site's pinned policy gives");

  const stillDraft = await request(base, `/_emdash/api/content/articles/${leakedID}`, { token });
  check(stillDraft.json?.data?.item?.status === "draft", "the refused entry is still a draft");
  const leakedPage = await request(base, "/articles/leaked-key/");
  check(leakedPage.status === 404, "the refused entry's page is not served");

  // 2. A clean draft publishes.
  const cleanData = { title: "Council approves budget", summary: "The vote", content: portableText("The council voted 5–2 on Tuesday.") };
  check(pinnedPolicyDecision("council-vote", cleanData).decision === null, "the site's pinned policy allows the clean draft");
  const clean = await request(base, "/_emdash/api/content/articles", {
    method: "POST",
    token,
    body: { slug: "council-vote", status: "draft", data: cleanData },
  });
  check(clean.status === 201 && typeof clean.json?.data?.item?.id === "string", "a clean draft is saved as a draft");
  const cleanID = clean.json.data.item.id;

  const beforePublish = serverLog.length;
  const published = await request(base, `/_emdash/api/content/articles/${cleanID}/publish`, { method: "POST", token, body: {} });
  check(published.status === 200 && published.json?.data?.item?.status === "published", `publishing it succeeds (HTTP ${published.status})`);
  const cleanPage = await request(base, "/articles/council-vote/");
  check(cleanPage.status === 200 && cleanPage.text.includes("Council approves budget") && cleanPage.text.includes("h-entry"), "the published article renders as an h-entry");
  // The page spreads this prop (#2768), so `astro check` doesn't notice when the layout renames it.
  check(cleanPage.text.includes('property="article:modified_time"'), "the article page says when it was last changed");
  // The Worker has no site files, so a `.site-config` value reaches the page only through the copy
  // captured into the server bundle (#2133). check-emdash-overlay.sh sets this one before the build.
  check(cleanPage.text.includes(`<meta name="theme-color" content="${SITE_CONFIG_THEME_COLOR}">`), "a .site-config value reaches a page rendered in the Worker");
  // Publish Site writes an article's Standard.site record right after it deploys a build, so an
  // article published after this build has none yet and its page must not link to one.
  check(cleanPage.text.includes('rel="site.standard.publication"'), "the article page links to the site's Standard.site publication");
  check(!cleanPage.text.includes('rel="site.standard.document"'), "an article published after the build doesn't link to a record it doesn't have yet");

  // The social endpoints, when the build was given them (#2162). `/webmention` takes only POST, so
  // the template Worker's router answers a GET with 405 and an Allow header; Astro would 404.
  if (composesSocial) {
    const webmention = await fetch(new URL("/webmention", base), { signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS) });
    await webmention.text();
    check(webmention.status === 405 && (webmention.headers.get("allow") ?? "").includes("POST"), `a social route reaches the social endpoints in the same Worker (HTTP ${webmention.status})`);
    check(cleanPage.text.includes('<link rel="webmention" href="/webmention"'), "pages rendered in the Worker advertise its Webmention endpoint");

    // Publishing it ran `anglesite-syndication`'s `content:afterPublish` hook after the response
    // (#2168): the article went to the actor's outbox in-process. The actor is keyed on the
    // canonical origin (the config's SITE_URL), not this preview's, so its own log line is read.
    const federation = await loggedActivityPub(syndicatedEntry(cleanID), beforePublish);
    check(federation === "published", `publishing it sends the article to ActivityPub followers from the Worker (${federation ?? "no syndication logged"})`);
  }

  // 3. The routes that list articles render the published one from EmDash on request (#2133),
  //    and never the refused draft.
  // Feed and sitemap links use the site's configured URL, not the preview's address.
  const articlePath = "/articles/council-vote/";
  for (const [path, mediaType] of [
    ["/rss.xml", "application/xml"],
    ["/atom.xml", "application/atom+xml"],
    ["/feed.json", "application/feed+json"],
    ["/articles/rss.xml", "application/xml"],
    ["/articles/atom.xml", "application/atom+xml"],
    ["/articles/feed.json", "application/feed+json"],
  ]) {
    const feed = await request(base, path);
    const listed = feed.status === 200 && (feed.contentType ?? "").startsWith(mediaType) && feed.text.includes("Council approves budget") && new RegExp(`${articlePath}[<"]`).test(feed.text) && feed.text.includes("voted 5–2");
    if (!listed) console.error(`${path} returned:\n${feed.text.slice(0, 2000)}`);
    check(
      listed,
      `${path} lists the published article, with its body (HTTP ${feed.status}, ${feed.contentType})`,
    );
    check(!feed.text.includes("Leaked key"), `${path} doesn't list the refused draft`);
  }
  const index = await request(base, "/sitemap.xml");
  check(index.status === 200 && index.text.includes("<sitemapindex") && index.text.includes("/sitemap-pages.xml") && index.text.includes("/sitemap-articles.xml"), "/sitemap.xml indexes the page and article sitemaps");
  const articleSitemap = await request(base, "/sitemap-articles.xml");
  check(articleSitemap.status === 200 && articleSitemap.text.includes(`${articlePath}</loc>`) && !articleSitemap.text.includes("leaked-key"), "/sitemap-articles.xml lists the published article only");
  const pageSitemap = await request(base, "/sitemap-pages.xml");
  check(pageSitemap.status === 200 && pageSitemap.text.includes("<urlset"), "/sitemap-pages.xml lists the site's pages");
  // Tag the published article through EmDash's API, the way its editor does.
  const term = await request(base, "/_emdash/api/taxonomies/tag/terms", { method: "POST", token, body: { label: "Local Politics" } });
  const termID = term.json?.data?.term?.id ?? term.json?.data?.id;
  check(term.status === 201 && typeof termID === "string", `EmDash creates a "Local Politics" tag (HTTP ${term.status}: ${term.text.slice(0, 200)})`);
  const tagged = await request(base, `/_emdash/api/content/articles/${cleanID}/terms/tag`, { method: "POST", token, body: { termIds: [termID] } });
  check(tagged.status === 200, `the published article is tagged with it (HTTP ${tagged.status}: ${tagged.text.slice(0, 200)})`);
  const tags = await request(base, "/tags/");
  check(tags.status === 200 && tags.text.includes('href="/tags/local-politics/"') && tags.text.includes("Local Politics</a> (1)"), "/tags/ lists the tag, linked at the slug the article page uses, with its count");
  const tagPage = await request(base, "/tags/local-politics/");
  check(tagPage.status === 200 && tagPage.text.includes(`href="${articlePath}"`) && tagPage.text.includes("Council approves budget"), "/tags/local-politics/ lists the tagged article");
  // What Publish Site reads to write the articles' Standard.site records.
  const listing = await request(base, "/articles/standard-site.json");
  const listed = listing.json?.articles?.find((article) => article.path === articlePath);
  check(
    listing.status === 200 && listing.json?.version === 1 && listing.json.next === undefined && listed !== undefined,
    `/articles/standard-site.json lists the published article (HTTP ${listing.status}: ${listing.text.slice(0, 300)})`,
  );
  check(
    listed.title === "Council approves budget" && listed.description === "The vote" && listed.textContent === "The council voted 5–2 on Tuesday." &&
      !Number.isNaN(Date.parse(listed.publishedAt)) && JSON.stringify(listed.tags) === '["Local Politics"]',
    `the listing carries what a record needs (${JSON.stringify(listed)})`,
  );
  check(!listing.text.includes("Leaked key"), "the listing doesn't carry the refused draft");
  const unknownTag = await request(base, "/tags/no-such-tag/");
  check(unknownTag.status === 404, "a tag no published article carries is a 404");

  // 3b. Pasted markup that the site's CSP would block never reaches the page (#2233). A link mark
  //     with a `javascript:` target, and a raw-HTML block — what EmDash's editor makes of pasted
  //     markup — holding an inline script, event handlers (one inside an `<iframe srcdoc>`, one on
  //     inline SVG) and `javascript:` links (one entity-encoded).
  const pastedHtml = '<p>html-block-marker</p><script>alert(2)</script><button onclick="alert(3)">Tap</button>'
    + '<a href="javascript:alert(4)">js-link</a><img src="/favicon.svg" alt="" onerror="alert(5)">'
    + '<iframe srcdoc="&lt;button onclick=&quot;alert(6)&quot;&gt;x&lt;/button&gt;"></iframe>'
    + '<svg onload="alert(7)"></svg><a href="javascript&#58;alert(8)">encoded-link</a>';
  const pastedData = {
    title: "Pasted widget",
    summary: "Markup pasted from another site",
    content: [
      {
        _type: "block",
        _key: "p1",
        style: "normal",
        markDefs: [{ _type: "link", _key: "js", href: "javascript:alert(1)" }],
        children: [{ _type: "span", _key: "p1s", text: "inline-link-marker", marks: ["js"] }],
      },
      {
        _type: "htmlBlock",
        _key: "h1",
        html: pastedHtml,
      },
    ],
  };
  check(pinnedPolicyDecision("pasted-widget", pastedData).decision === null, "the site's pinned policy allows the draft with pasted markup");
  const pasted = await request(base, "/_emdash/api/content/articles", {
    method: "POST",
    token,
    body: { slug: "pasted-widget", status: "draft", data: pastedData },
  });
  check(pasted.status === 201 && typeof pasted.json?.data?.item?.id === "string", `the draft with pasted markup is saved (HTTP ${pasted.status})`);
  const pastedPublish = await request(base, `/_emdash/api/content/articles/${pasted.json.data.item.id}/publish`, { method: "POST", token, body: {} });
  check(pastedPublish.status === 200, `publishing it succeeds (HTTP ${pastedPublish.status})`);
  const pastedPage = await request(base, "/articles/pasted-widget/");
  // The markers prove both blocks rendered, so an empty result below isn't just a missing body.
  check(
    pastedPage.status === 200 && pastedPage.text.includes("inline-link-marker") && pastedPage.text.includes("html-block-marker"),
    `the article with pasted markup renders both its blocks (HTTP ${pastedPage.status})`,
  );
  // Control: the same pinned checks, under the same policy, must flag the markup as pasted
  // (the raw block plus the `javascript:` link), or an empty result on the page proves nothing.
  // This fails if the policy allows inline script (`'unsafe-inline'`), if there is no policy,
  // or if the checks stop scanning.
  const control = pinnedInlineIssues(`${pastedHtml}<a href="javascript:alert(1)">inline-link-marker</a>`, pastedPage.csp);
  check(
    control.issues.length === 2,
    `under the page's Content-Security-Policy (${control.csp}), the site's pinned inline checks flag the unsanitized markup (${control.issues.length} issue(s))`,
  );
  const { issues: inlineIssues } = pinnedInlineIssues(pastedPage.text, pastedPage.csp);
  check(
    inlineIssues.length === 0,
    `EmDash renders the pasted markup with nothing the site's CSP would block${inlineIssues.length ? `: ${inlineIssues.join(" | ")}` : ""}`,
  );

  // 3c. The main picture's smaller copies (#2754).
  await checkMainPicture(base, token);

  // 4. Followers keep up with the article (#2174): an edit published again reaches them as an
  //    `Update` of the post they have, and unpublishing it as a `Delete`. Last, since the checks
  //    above need it live.
  if (composesSocial) {
    const edited = await request(base, `/_emdash/api/content/articles/${cleanID}`, {
      method: "PUT",
      token,
      body: { data: { ...cleanData, summary: "The vote, with the amendment" } },
    });
    check(edited.status === 200, `editing the published article is saved (HTTP ${edited.status})`);
    const beforeRepublish = serverLog.length;
    const republished = await request(base, `/_emdash/api/content/articles/${cleanID}/publish`, { method: "POST", token, body: {} });
    check(republished.status === 200, `publishing the edit succeeds (HTTP ${republished.status})`);
    const update = await loggedActivityPub(syndicatedEntry(cleanID), beforeRepublish);
    check(update === "updated", `the edit reaches followers as an Update, not a second post (${update ?? "no syndication logged"})`);

    const beforeUnpublish = serverLog.length;
    const unpublished = await request(base, `/_emdash/api/content/articles/${cleanID}/unpublish`, { method: "POST", token, body: {} });
    check(unpublished.status === 200, `unpublishing the article succeeds (HTTP ${unpublished.status})`);
    const retraction = await loggedActivityPub(new RegExp(`unpublished entry ${cleanID}: ActivityPub (\\w+)`), beforeUnpublish);
    check(retraction === "retracted", `unpublishing it takes the post back from followers with a Delete (${retraction ?? "no retraction logged"})`);

    // Its URL answers 410 through an EmDash redirect rule, and the sites it linked to are re-sent
    // its Webmentions so they drop theirs (#2221). Publishing it again lifts the rule.
    const removal = await loggedActivityPub(new RegExp(`unpublished entry ${cleanID}: (\\S+) answers 410`), beforeUnpublish);
    check(removal === articlePath, `unpublishing it makes its URL answer 410 for the Webmention re-send (${removal ?? "no removal logged"})`);
    const gone = await request(base, articlePath);
    check(gone.status === 410, `the unpublished article's URL answers 410 Gone (HTTP ${gone.status})`);
    const without = await request(base, "/articles/standard-site.json");
    check(without.status === 200 && !without.text.includes(articlePath), "an unpublished article leaves the listing, so its record is taken back");
    const beforeReturn = serverLog.length;
    const back = await request(base, `/_emdash/api/content/articles/${cleanID}/publish`, { method: "POST", token, body: {} });
    check(back.status === 200, `publishing it again succeeds (HTTP ${back.status})`);
    const lifted = await loggedActivityPub(/(\S+) is published again: its 410 is lifted/, beforeReturn);
    check(lifted?.endsWith(articlePath) === true, `publishing it again lifts the 410 (${lifted ?? "nothing lifted"})`);
    const returned = await request(base, articlePath);
    check(returned.status === 200 && returned.text.includes("h-entry"), `the article answers again once it is published again (HTTP ${returned.status})`);
    const held = await loggedActivityPub(/is published again: its 410 is lifted, and it goes out at (\S+)/, beforeReturn);
    check(held !== undefined, `a republished article goes out once EmDash's redirect cache has cleared (${held ?? "sent straight away"})`);

    // Moving it to the trash takes it back too (afterDelete fires with `permanent: false`), and
    // restoring brings it back as a draft, so it is never live behind its 410; publishing lifts it.
    const beforeTrash = serverLog.length;
    const trashed = await request(base, `/_emdash/api/content/articles/${cleanID}`, { method: "DELETE", token });
    check(trashed.status === 200, `moving the article to the trash succeeds (HTTP ${trashed.status})`);
    const trashRemoval = await loggedActivityPub(new RegExp(`(?:unpublished|deleted) entry ${cleanID}: (\\S+) answers 410`), beforeTrash);
    check(trashRemoval === articlePath, `the trash makes its URL answer 410 (${trashRemoval ?? "no removal logged"})`);
    const trashedPage = await request(base, articlePath);
    check(trashedPage.status === 410, `the trashed article's URL answers 410 Gone (HTTP ${trashedPage.status})`);
    const restored = await request(base, `/_emdash/api/content/articles/${cleanID}/restore`, { method: "POST", token, body: {} });
    check(restored.status === 200, `restoring it from the trash succeeds (HTTP ${restored.status})`);
    const afterRestore = await request(base, `/_emdash/api/content/articles/${cleanID}`, { token });
    check(afterRestore.json?.data?.item?.status === "draft", `a restored article comes back as a draft, not live behind its 410 (${afterRestore.json?.data?.item?.status})`);
    const stillGone = await request(base, articlePath);
    check(stillGone.status === 410, `until it is published again, its URL still answers 410 (HTTP ${stillGone.status})`);
    const beforeRepublishRestored = serverLog.length;
    const republishedRestored = await request(base, `/_emdash/api/content/articles/${cleanID}/publish`, { method: "POST", token, body: {} });
    check(republishedRestored.status === 200, `publishing the restored article succeeds (HTTP ${republishedRestored.status})`);
    const liftedRestored = await loggedActivityPub(/(\S+) is published again: its 410 is lifted/, beforeRepublishRestored);
    check(liftedRestored?.endsWith(articlePath) === true, `publishing the restored article lifts the 410 (${liftedRestored ?? "nothing lifted"})`);
    const backAgain = await request(base, articlePath);
    check(backAgain.status === 200, `the restored article answers again once published (HTTP ${backAgain.status})`);
  }

  await stopServer();
  console.log("✓ anglesite-gate cancels a failing publish and passes a clean one on the built EmDash site, and its feeds, sitemap and tag pages list what it published");
}

main().catch((error) => fail(error instanceof Error ? (error.stack ?? error.message) : String(error)));
