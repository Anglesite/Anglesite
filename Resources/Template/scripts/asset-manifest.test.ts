import test from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import http from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  buildAssetManifest,
  InvalidAssetsError,
  isIgnored,
  parseIgnorePatterns,
  resolveAssetsDirectory,
  UnsupportedAssetsError,
  type AssetManifest,
} from "./asset-manifest";

const templateRoot = join(dirname(fileURLToPath(import.meta.url)), "..");

function tempDir(t: test.TestContext): string {
  const dir = mkdtempSync(join(tmpdir(), "asset-manifest-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function write(root: string, path: string, contents: string | Buffer): void {
  mkdirSync(dirname(join(root, path)), { recursive: true });
  writeFileSync(join(root, path), contents);
}

/**
 * Runs the template's pinned wrangler (`deploy`, assets only) against a fake Cloudflare API and
 * returns the manifest it sends when it opens its assets upload session (`undefined` if it never
 * gets that far), with its output. The fake refuses that session, so wrangler stops there and
 * uploads nothing.
 */
async function runWrangler(
  t: test.TestContext,
  assetsDirectory: string,
): Promise<{ manifest: AssetManifest | undefined; output: string; requests: string[] }> {
  const project = tempDir(t);
  writeFileSync(
    join(project, "wrangler.json"),
    JSON.stringify({ name: "fixture", compatibility_date: "2026-11-01", assets: { directory: assetsDirectory } }),
  );
  const ok = (result: unknown) => JSON.stringify({ success: true, errors: [], messages: [], result });
  const failure = (code: number, message: string) => JSON.stringify({ success: false, errors: [{ code, message }], messages: [], result: null });
  let manifest: AssetManifest | undefined;
  const requests: string[] = [];
  const server = http.createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => (body += chunk));
    request.on("end", () => {
      const url = request.url ?? "";
      requests.push(`${request.method} ${url}`);
      response.setHeader("content-type", "application/json");
      if (url.endsWith("/assets-upload-session")) {
        manifest = JSON.parse(body).manifest;
        response.statusCode = 400;
        response.end(failure(1, "fixture: stop before uploading"));
      } else if (url.includes("/workers/services/")) {
        response.statusCode = 404;
        response.end(failure(10090, "fixture: no such Worker"));
      } else if (url.endsWith("/deployments")) {
        response.end(ok({ deployments: [] }));
      } else if (url.endsWith("/subdomain")) {
        response.end(ok({ subdomain: "fixture" }));
      } else {
        response.end(ok({}));
      }
    });
  });
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  t.after(() => server.close());
  const { port } = server.address() as AddressInfo;
  const home = tempDir(t);
  const result = await new Promise<{ code: number | null; output: string }>((done) => {
    execFile(
      process.execPath,
      [join(templateRoot, "node_modules/wrangler/bin/wrangler.js"), "deploy"],
      {
        cwd: project,
        timeout: 120_000,
        env: {
          PATH: process.env.PATH,
          HOME: home,
          XDG_CONFIG_HOME: join(home, ".config"),
          CLOUDFLARE_API_BASE_URL: `http://127.0.0.1:${port}/client/v4`,
          CLOUDFLARE_API_TOKEN: "fixture-token",
          CLOUDFLARE_ACCOUNT_ID: "fixture-account",
          WRANGLER_SEND_METRICS: "false",
          CI: "true",
        },
      },
      (error, stdout, stderr) => done({ code: error ? ((error as { code?: number }).code ?? 1) : 0, output: stdout + stderr }),
    );
  });
  return { manifest, output: `exit ${result.code}\n${result.output}`, requests };
}

/** The manifest wrangler sends; fails the test if it never sends one. */
async function wranglerManifest(t: test.TestContext, assetsDirectory: string): Promise<AssetManifest> {
  const { manifest, output, requests } = await runWrangler(t, assetsDirectory);
  assert.ok(manifest, `wrangler never opened an assets upload session.\nRequests: ${requests.join(", ")}\n${output}`);
  return manifest;
}

/** Runs the script as the app does, returning its exit status and stderr. */
async function runScript(cwd: string, args: string[] = []): Promise<{ code: number; stdout: string; stderr: string }> {
  return new Promise((done) => {
    execFile(
      process.execPath,
      [join(templateRoot, "node_modules/tsx/dist/cli.mjs"), join(templateRoot, "scripts/asset-manifest.ts"), ...args],
      { cwd, timeout: 60_000 },
      (error, stdout, stderr) => done({ code: error ? ((error as { code?: number }).code ?? -1) : 0, stdout, stderr }),
    );
  });
}

/** A `dist/` with the cases the manifest has to agree with wrangler on. */
function sampleAssets(root: string): void {
  write(root, "index.html", "<!doctype html><title>Home</title>\n");
  write(root, "about/index.html", "<!doctype html><title>About</title>\n");
  write(root, "_astro/site.Bx3kd.css", "body{margin:0}");
  write(root, "images/photo.JPG", Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 1, 2, 3, 254, 255]));
  write(root, "empty.txt", "");
  write(root, "robots", "no extension\n");
  write(root, "archive.tar.gz", "two extensions");
  write(root, ".well-known/webfinger", "{}");
  write(root, "café/menu.html", "<p>Menu</p>");
  write(root, "with space/a b.html", "spaces");
  write(root, "_headers", "/*\n  X-Frame-Options: DENY\n");
  write(root, "_redirects", "/old /new 301\n");
  write(root, "nested/_headers", "only the top-level one is left out");
  symlinkSync(join(root, "index.html"), join(root, "linked.html"));
  symlinkSync(join(root, "about"), join(root, "linked-dir"));
}

test("matches the manifest the pinned wrangler sends", async (t) => {
  const project = tempDir(t);
  sampleAssets(join(project, "public"));
  const ours = await buildAssetManifest(join(project, "public"));
  assert.deepEqual(ours, await wranglerManifest(t, join(project, "public")));
  assert.ok(ours["/linked.html"], "a link to a file is uploaded as the file");
  assert.equal(ours["/_headers"], undefined);
  assert.ok(ours["/nested/_headers"]);
});

test("matches wrangler when .assetsignore names paths", async (t) => {
  const project = tempDir(t);
  const assets = join(project, "public");
  sampleAssets(assets);
  write(assets, "wrangler.json", "{}");
  write(assets, ".dev.vars", "SECRET=x");
  write(assets, "deep/wrangler.json", "{}");
  write(assets, "Drafts/post.html", "draft");
  write(assets, "notes/todo.txt", "todo");
  write(assets, "keep/notes", "a file named like a directory pattern");
  write(assets, "_worker.js/index.js", "a Pages worker, ignored below");
  // What the EmDash build writes, plus the other plain forms: a name in a different case, an
  // anchored path, a directory-only pattern, a comment, a blank line and trailing spaces.
  write(assets, ".assetsignore", "# build output\nwrangler.json\n.dev.vars\n\ndrafts\n/about/index.html  \nnotes/\n_worker.js\n");
  const ours = await buildAssetManifest(assets);
  assert.deepEqual(ours, await wranglerManifest(t, assets));
  for (const gone of ["/wrangler.json", "/deep/wrangler.json", "/.dev.vars", "/Drafts/post.html", "/about/index.html", "/notes/todo.txt", "/.assetsignore"]) {
    assert.equal(ours[gone], undefined, gone);
  }
  assert.ok(ours["/keep/notes"], "a directory-only pattern doesn't match a file");
  assert.ok(ours["/index.html"]);
});

test("matches wrangler on CRLF lines, trailing tabs and a real U+FFFD", async (t) => {
  const project = tempDir(t);
  const assets = join(project, "public");
  sampleAssets(assets);
  write(assets, "wrangler.json", "{}");
  write(assets, "drafts/post.html", "draft");
  write(assets, "\uFFFD.html", "a name with the replacement character");
  // As saved by an editor on Windows, with a trailing tab on one line.
  write(assets, ".assetsignore", "wrangler.json\r\ndrafts\t\r\n\uFFFD.html\r\n");
  const ours = await buildAssetManifest(assets);
  assert.deepEqual(ours, await wranglerManifest(t, assets));
  for (const gone of ["/wrangler.json", "/drafts/post.html", "/\uFFFD.html"]) assert.equal(ours[gone], undefined, gone);
});

test("an .assetsignore that isn't UTF-8 is refused by both", async (t) => {
  const project = tempDir(t);
  const assets = join(project, "public");
  sampleAssets(assets);
  write(assets, ".assetsignore", Buffer.from([0x77, 0xff, 0x0a]));
  const wrangler = await runWrangler(t, assets);
  assert.equal(wrangler.manifest, undefined, "wrangler stops before uploading");
  assert.match(wrangler.output, /must be UTF-8 encoded/);
  await assert.rejects(buildAssetManifest(assets), InvalidAssetsError);
  write(assets, ".assetsignore", "wrangler.json\0\n");
  await assert.rejects(buildAssetManifest(assets), InvalidAssetsError);
});

test("patterns it can't reproduce are refused, not guessed", () => {
  for (const pattern of ["*.map", "drafts/**", "file?.txt", "[ab].html", "!keep.html", "\\#name", " leading"]) {
    assert.throws(() => parseIgnorePatterns([pattern]), UnsupportedAssetsError, pattern);
  }
  assert.throws(() => parseIgnorePatterns(["a/../b"]), UnsupportedAssetsError);
});

test("exit status: 0 with a manifest, 1 only when wrangler will refuse, 2 otherwise", async (t) => {
  const site = tempDir(t);
  write(site, "dist/index.html", "<p>Home</p>");
  const ok = await runScript(site);
  assert.equal(ok.code, 0, ok.stderr);
  assert.deepEqual(Object.keys(JSON.parse(ok.stdout).manifest), ["/index.html"]);
  assert.equal(JSON.parse(ok.stdout).directory, "dist");

  write(site, "dist/_worker.js", "export default {}");
  const refused = await runScript(site);
  assert.equal(refused.code, 1, refused.stderr);
  assert.match(refused.stderr, /wrangler will refuse/);

  const missing = await runScript(site, ["no-such-dir"]);
  assert.equal(missing.code, 2, "no assets directory isn't wrangler refusing anything");
  assert.match(missing.stderr, /not recorded/);

  write(site, "dist/server/wrangler.json", "{ not json");
  assert.equal((await runScript(site)).code, 2, "a malformed server config");

  rmSync(join(site, "dist/server"), { recursive: true });
  write(site, "dist/.assetsignore", "*.map\n");
  assert.equal((await runScript(site)).code, 2, "a pattern it can't reproduce");

  // A site whose dependencies predate the script: the same script, with no `hash-wasm` to find.
  rmSync(join(site, "dist/.assetsignore"));
  rmSync(join(site, "dist/_worker.js"));
  copyFileSync(join(templateRoot, "scripts/asset-manifest.ts"), join(site, "asset-manifest.ts"));
  // Synced with it, as every file under scripts/ is.
  copyFileSync(join(templateRoot, "scripts/build-output.ts"), join(site, "build-output.ts"));
  const noModule = await new Promise<{ code: number; stderr: string }>((done) => {
    execFile(
      process.execPath,
      [join(templateRoot, "node_modules/tsx/dist/cli.mjs"), join(site, "asset-manifest.ts")],
      { cwd: site, timeout: 60_000 },
      (error, _stdout, stderr) => done({ code: error ? ((error as { code?: number }).code ?? -1) : 0, stderr }),
    );
  });
  assert.equal(noModule.code, 2, noModule.stderr);
  assert.match(noModule.stderr, /not recorded: .*hash-wasm/);
});

test("plain patterns match the way gitignore does, ignoring case", () => {
  const patterns = parseIgnorePatterns(["wrangler.json", "/top.html", "dir/", "a/b"]);
  assert.equal(isIgnored("wrangler.json", patterns), true);
  assert.equal(isIgnored("x/y/Wrangler.JSON", patterns), true);
  assert.equal(isIgnored("top.html", patterns), true);
  assert.equal(isIgnored("x/top.html", patterns), false);
  assert.equal(isIgnored("dir/file", patterns), true);
  assert.equal(isIgnored("x/dir/file", patterns), true);
  assert.equal(isIgnored("x/dir", patterns), false);
  assert.equal(isIgnored("a/b/c", patterns), true);
  assert.equal(isIgnored("x/a/b", patterns), false);
});

test("assets wrangler would refuse are an error, not a manifest", async (t) => {
  const assets = tempDir(t);
  write(assets, "_worker.js", "export default {}");
  await assert.rejects(buildAssetManifest(assets), InvalidAssetsError);
  write(assets, ".assetsignore", "");
  assert.ok((await buildAssetManifest(assets))["/_worker.js"], "an .assetsignore, even empty, allows it");
});

test("the assets directory follows the server build's wrangler.json when there is one", (t) => {
  const site = tempDir(t);
  assert.equal(resolveAssetsDirectory(site), join(site, "dist"));
  write(site, "dist/server/wrangler.json", JSON.stringify({ assets: { directory: "../client" } }));
  assert.equal(resolveAssetsDirectory(site), join(site, "dist/client"));
  write(site, "dist/server/wrangler.json", JSON.stringify({ main: "entry.mjs" }));
  assert.throws(() => resolveAssetsDirectory(site), UnsupportedAssetsError);
});

test("resolveAssetsDirectory: adapter 15's Build Output v1 deploys its default Worker's assets", (t) => {
  const site = tempDir(t);
  write(site, ".cloudflare/output/v1/workers/default/worker.config.json", "{}");
  assert.equal(resolveAssetsDirectory(site), join(site, ".cloudflare/output/v1/workers/default/assets"));
});
