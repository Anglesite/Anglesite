import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { hasPage, sitePageNames } from "./site-pages.ts";

function site(files: string[]): string {
  const root = mkdtempSync(join(tmpdir(), "anglesite-site-pages-"));
  for (const file of files) {
    mkdirSync(dirname(join(root, file)), { recursive: true });
    writeFileSync(join(root, file), "");
  }
  return root;
}

test("hasPage finds a page as a file, as a folder's index and as an endpoint", () => {
  const root = site([
    "src/pages/index.astro", "src/pages/search.astro", "src/pages/tags/index.astro", "src/pages/blogroll.opml.ts",
    "src/pages/community/about.md", "src/pages/_draft.astro", "src/pages/[collection]/[...slug].astro",
  ]);
  try {
    for (const route of ["/search/", "/tags/", "/blogroll.opml", "/community/about/"]) {
      assert.equal(hasPage(route, root), true, route);
    }
    // A folder with no index has no page of its own.
    for (const route of ["/timeline/", "/community/", "/notes/", "/sear/"]) {
      assert.equal(hasPage(route, root), false, route);
    }
    assert.deepEqual(sitePageNames(root), ["blogroll.opml", "index", "search", "tags"]);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("without the site's files, hasPage answers from the pages that the build recorded", () => {
  const root = join(tmpdir(), "anglesite-no-such-site");
  const globals = globalThis as { __ANGLESITE_PAGES__?: string };
  assert.equal(hasPage("/tags/", root), false);
  globals.__ANGLESITE_PAGES__ = "blog\nblogroll.opml\ntags";
  try {
    assert.equal(hasPage("/tags/", root), true);
    assert.equal(hasPage("/blogroll.opml", root), true);
    assert.equal(hasPage("/search/", root), false);
  } finally {
    delete globals.__ANGLESITE_PAGES__;
  }
  assert.deepEqual(sitePageNames(root), []);
});
