import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { publicDirectoryFor, resolveBuildOutput } from "./build-output";

const V1 = ".cloudflare/output/v1/workers/default";

function tempSite(t: test.TestContext): string {
  const dir = mkdtempSync(join(tmpdir(), "build-output-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function write(root: string, path: string, contents = ""): void {
  mkdirSync(dirname(join(root, path)), { recursive: true });
  writeFileSync(join(root, path), contents);
}

function installAdapter(root: string, version: string): void {
  write(root, "node_modules/@astrojs/cloudflare/package.json", JSON.stringify({ name: "@astrojs/cloudflare", version }));
}

test("a plain site's build is static, in dist/", (t) => {
  const site = tempSite(t);
  write(site, "dist/index.html");
  // A site's own /server/ and /client/ pages don't make it server-rendered.
  write(site, "dist/server/index.html");
  write(site, "dist/client/index.html");
  assert.deepEqual(resolveBuildOutput(site), {
    layout: "static", publicDir: join(site, "dist"), serverDir: null, serverEntry: null, buildManifest: null, staleLayout: null,
  });
});

test("adapter 14's layout: dist/client and dist/server", (t) => {
  const site = tempSite(t);
  write(site, "dist/server/wrangler.json", "{}");
  assert.deepEqual(resolveBuildOutput(site), {
    layout: "adapter-dist",
    publicDir: join(site, "dist/client"),
    serverDir: join(site, "dist/server"),
    serverEntry: join(site, "dist/server/entry.mjs"),
    buildManifest: join(site, "dist/anglesite-build.json"),
    staleLayout: null,
  });
});

test("adapter 15's layout: Build Output v1, with the main module its config names", (t) => {
  const site = tempSite(t);
  write(site, `${V1}/worker.config.json`, JSON.stringify({ manifest: { mainModule: "index.js" } }));
  assert.deepEqual(resolveBuildOutput(site), {
    layout: "build-output-v1",
    publicDir: join(site, V1, "assets"),
    serverDir: join(site, V1, "bundle"),
    serverEntry: join(site, V1, "bundle/index.js"),
    buildManifest: join(site, ".cloudflare/anglesite-build.json"),
    staleLayout: null,
  });
  // A main module that leaves the bundle is not trusted.
  write(site, `${V1}/worker.config.json`, JSON.stringify({ manifest: { mainModule: "../../x.mjs" } }));
  assert.equal(resolveBuildOutput(site).serverEntry, join(site, V1, "bundle/entry.mjs"));
  // The build manifest alone marks the layout, so a missing config can't drop the gate checks.
  const manifestOnly = tempSite(t);
  write(manifestOnly, ".cloudflare/anglesite-build.json", "{}");
  assert.equal(resolveBuildOutput(manifestOnly).layout, "build-output-v1");
});

test("the installed adapter decides the layout, whatever is on disk", (t) => {
  const v14 = tempSite(t);
  installAdapter(v14, "14.4.11");
  assert.equal(resolveBuildOutput(v14).layout, "adapter-dist");
  const v15 = tempSite(t);
  installAdapter(v15, "15.0.0");
  assert.equal(resolveBuildOutput(v15).layout, "build-output-v1");
  // Only the other adapter's files on disk: still the installed adapter's layout.
  write(v14, `${V1}/worker.config.json`, "{}");
  assert.equal(resolveBuildOutput(v14).layout, "adapter-dist");
});

test("the other adapter's files on disk are named as stale", (t) => {
  // A site that moved from adapter 14 to 15 keeps its old dist/.
  const moved = tempSite(t);
  installAdapter(moved, "15.0.0");
  write(moved, `${V1}/worker.config.json`, "{}");
  write(moved, "dist/server/entry.mjs");
  assert.deepEqual([resolveBuildOutput(moved).layout, resolveBuildOutput(moved).staleLayout], ["build-output-v1", "adapter-dist"]);
  // And back.
  const back = tempSite(t);
  installAdapter(back, "14.4.11");
  write(back, "dist/server/entry.mjs");
  write(back, ".cloudflare/anglesite-build.json", "{}");
  assert.deepEqual([resolveBuildOutput(back).layout, resolveBuildOutput(back).staleLayout], ["adapter-dist", "build-output-v1"]);
  // With no adapter installed, both layouts can't be told apart, so one is named stale.
  const unknown = tempSite(t);
  write(unknown, "dist/server/entry.mjs");
  write(unknown, `${V1}/worker.config.json`, "{}");
  assert.notEqual(resolveBuildOutput(unknown).staleLayout, null);
});

test("an adapter manifest without a usable version is an error, not a guess", (t) => {
  const site = tempSite(t);
  write(site, "node_modules/@astrojs/cloudflare/package.json", "{}");
  assert.throws(() => resolveBuildOutput(site), /no usable version/);
});

test("publicDirectoryFor: dist/client means the v1 assets on adapter 15", (t) => {
  const site = tempSite(t);
  installAdapter(site, "15.0.0");
  assert.equal(publicDirectoryFor(undefined, site), join(site, V1, "assets"));
  assert.equal(publicDirectoryFor("dist/client", site), join(site, V1, "assets"));
  assert.equal(publicDirectoryFor("public", site), "public");
  const v14 = tempSite(t);
  installAdapter(v14, "14.4.11");
  assert.equal(publicDirectoryFor("dist/client", v14), "dist/client");
});

test("run as a script, it prints the public directory relative to the site", (t) => {
  const site = tempSite(t);
  write(site, `${V1}/worker.config.json`, "{}");
  const tsx = fileURLToPath(new URL("../node_modules/.bin/tsx", import.meta.url));
  const script = fileURLToPath(new URL("./build-output.ts", import.meta.url));
  assert.equal(execFileSync(tsx, [script], { cwd: site, encoding: "utf8" }), `${V1}/assets\n`);
  const plain = tempSite(t);
  assert.equal(execFileSync(tsx, [script], { cwd: plain, encoding: "utf8" }), "dist\n");
});
