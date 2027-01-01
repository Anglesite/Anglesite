import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { addressesOf, buildCloudflareRedirectsFile, readRedirects, toAstroRedirectsConfig } from "./redirects";
import type { RedirectEntry } from "./redirects";

/// Temporarily replaces `console.warn` for the duration of `fn`, recording calls, then restores it.
function withWarnSpy<T>(fn: (calls: unknown[][]) => T): T {
  const calls: unknown[][] = [];
  const original = console.warn;
  console.warn = (...args: unknown[]) => {
    calls.push(args);
  };
  try {
    return fn(calls);
  } finally {
    console.warn = original;
  }
}

function makeTempSiteRoot(): string {
  return mkdtempSync(join(tmpdir(), "anglesite-redirects-test-"));
}

test("buildCloudflareRedirectsFile: formats one line per entry as 'source destination code'", () => {
  const entries: RedirectEntry[] = [
    { source: "/old", destination: "/new", code: 301 },
    { source: "/temp", destination: "/dest", code: 302 },
  ];
  const out = buildCloudflareRedirectsFile(entries);
  assert.equal(out, "/old /new 301\n/temp /dest 302\n");
});

test("buildCloudflareRedirectsFile: empty entries produce an empty string", () => {
  assert.equal(buildCloudflareRedirectsFile([]), "");
});

test("buildCloudflareRedirectsFile: patterns go last, with and without the last slash", () => {
  const out = buildCloudflareRedirectsFile([
    { source: "/2024/:n1/:slug/", destination: "/blog/:slug/", code: 301 },
    { source: "/files/*", destination: "/s/:splat", code: 302 },
    { source: "/old/", destination: "/new/", code: 301 },
  ]);
  assert.equal(
    out,
    "/old/ /new/ 301\n/2024/:n1/:slug/ /blog/:slug/ 301\n/2024/:n1/:slug /blog/:slug/ 301\n/files/* /s/:splat 302\n",
  );
});

test("buildCloudflareRedirectsFile: an address that a pattern fits too has a line for each form, and goes first", () => {
  const entries: RedirectEntry[] = [
    { source: "/old/", destination: "/new/", code: 301 },
    { source: "/blog/2012/1/1/post-7/", destination: "/blog/post-7-2/", code: 301 },
    { source: "/blog/2012/3/4/Glaze_Notes", destination: "/blog/glaze-notes/", code: 301 },
    { source: "/blog/2012/:n2/:n3/:slug/", destination: "/blog/:slug/", code: 301 },
  ];
  assert.deepEqual(buildCloudflareRedirectsFile(entries).trim().split("\n"), [
    "/blog/2012/1/1/post-7/ /blog/post-7-2/ 301",
    "/blog/2012/1/1/post-7 /blog/post-7-2/ 301",
    "/blog/2012/3/4/Glaze_Notes/ /blog/glaze-notes/ 301",
    "/blog/2012/3/4/Glaze_Notes /blog/glaze-notes/ 301",
    "/old/ /new/ 301",
    "/blog/2012/:n2/:n3/:slug/ /blog/:slug/ 301",
    "/blog/2012/:n2/:n3/:slug /blog/:slug/ 301",
  ]);
  const many = Array.from({ length: 2000 }, (_, i): RedirectEntry => ({ source: `/p${i}/`, destination: "/", code: 301 }));
  const lines = buildCloudflareRedirectsFile([...many, ...entries]).split("\n");
  assert.equal(lines[1], "/blog/2012/1/1/post-7 /blog/post-7-2/ 301");
  const two = entries.slice(3).concat([
    { source: "/blog/2012/1/1/a", destination: "/a/", code: 301 },
    { source: "/blog/2012/1/1/a/", destination: "/b/", code: 301 },
  ]);
  assert.equal(buildCloudflareRedirectsFile(two).split("\n").filter((l) => l.startsWith("/blog/2012/1/1/a")).length, 2);
});

test("addressesOf: a star is any text, and a name is one part", () => {
  assert.equal(addressesOf("/files/*").test("/files/a/b.pdf"), true);
  assert.equal(addressesOf("/files/*").test("/file"), false);
  assert.equal(addressesOf("/a.b/:x/").test("/a.b/c"), true);
  assert.equal(addressesOf("/a.b/:x/").test("/a.b/c/d"), false);
  assert.equal(addressesOf("/a.b/:x/").test("/aXb/c"), false);
});

test("buildCloudflareRedirectsFile: stays below the limits of Cloudflare, and Astro has the other ones", () => {
  const entries: RedirectEntry[] = Array.from({ length: 2500 }, (_, i) => ({ source: `/p${i}/`, destination: `/blog/p${i}/`, code: 301 }));
  assert.equal(buildCloudflareRedirectsFile(entries).trim().split("\n").length, 2000);
  assert.equal(Object.keys(toAstroRedirectsConfig(entries)).length, 2500);
  withWarnSpy((calls) => {
    const patterns: RedirectEntry[] = Array.from({ length: 60 }, (_, i) => ({ source: `/c${i}/:slug/`, destination: "/blog/:slug/", code: 301 }));
    assert.equal(buildCloudflareRedirectsFile(patterns).trim().split("\n").length, 100);
    assert.equal(calls.length, 1);
  });
});

test("toAstroRedirectsConfig: leaves out patterns, which Astro can't write a page for", () => {
  assert.deepEqual(toAstroRedirectsConfig([{ source: "/2024/:slug/", destination: "/blog/:slug/", code: 301 }]), {});
});

test("toAstroRedirectsConfig: maps entries to Astro's { source: { destination, status } } shape", () => {
  const entries: RedirectEntry[] = [{ source: "/old", destination: "/new", code: 301 }];
  assert.deepEqual(toAstroRedirectsConfig(entries), {
    "/old": { status: 301, destination: "/new" },
  });
});

test("readRedirects: missing file returns [] quietly, without warning", () => {
  const siteRoot = makeTempSiteRoot();
  try {
    const calls = withWarnSpy((calls) => {
      const result = readRedirects(siteRoot);
      assert.deepEqual(result, []);
      return calls;
    });
    assert.equal(calls.length, 0, "console.warn should not be called when redirects.json is simply absent");
  } finally {
    rmSync(siteRoot, { recursive: true, force: true });
  }
});

test("readRedirects: present-but-invalid JSON returns [] and warns", () => {
  const siteRoot = makeTempSiteRoot();
  writeFileSync(join(siteRoot, "redirects.json"), "not json {");
  try {
    const calls = withWarnSpy((calls) => {
      const result = readRedirects(siteRoot);
      assert.deepEqual(result, []);
      return calls;
    });
    assert.ok(calls.length >= 1, "console.warn should be called when redirects.json exists but fails to parse");
  } finally {
    rmSync(siteRoot, { recursive: true, force: true });
  }
});

test("readRedirects: drops individually malformed entries but keeps valid ones, and warns", () => {
  const siteRoot = makeTempSiteRoot();
  const raw = JSON.stringify([
    { source: "/old", destination: "/new", code: 301 },
    { source: "/missing-code", destination: "/dest" },
    { source: "/bad-code", destination: "/dest", code: 307 },
    { source: "/temp", destination: "/dest2", code: 302 },
  ]);
  writeFileSync(join(siteRoot, "redirects.json"), raw);
  try {
    const calls = withWarnSpy((calls) => {
      const result = readRedirects(siteRoot);
      assert.deepEqual(result, [
        { source: "/old", destination: "/new", code: 301 },
        { source: "/temp", destination: "/dest2", code: 302 },
      ]);
      return calls;
    });
    assert.ok(calls.length >= 1, "console.warn should be called when individual entries are dropped");
  } finally {
    rmSync(siteRoot, { recursive: true, force: true });
  }
});
