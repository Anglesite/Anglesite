import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { buildFeedPaths, buildMcpConfigArtifact } from "./mcp-artifact.ts";

test("buildFeedPaths: includes root-level and per-collection feed formats", () => {
  const paths = buildFeedPaths();
  assert.ok(paths.includes("/rss.xml"));
  assert.ok(paths.includes("/atom.xml"));
  assert.ok(paths.includes("/feed.json"));
  assert.ok(paths.includes("/blog/rss.xml"));
  assert.ok(paths.includes("/blog/atom.xml"));
  assert.ok(paths.includes("/blog/feed.json"));
  assert.ok(paths.includes("/likes/feed.json"));
});

test("buildFeedPaths: exactly 3 root paths plus 3 per FEED_COLLECTIONS entry", () => {
  const paths = buildFeedPaths();
  // FEED_COLLECTIONS has 11 entries (blog, notes, articles, photos, albums, bookmarks, replies, likes, rsvps, checkins, reposts).
  assert.equal(paths.length, 3 + 11 * 3);
});

test("buildFeedPaths: leaves out the feeds that the site doesn't have", () => {
  const root = mkdtempSync(join(tmpdir(), "anglesite-mcp-artifact-"));
  try {
    // `photos` is the owner's own page: it has the address of the list, and no feeds.
    for (const page of ["rss.xml.ts", "atom.xml.ts", "feed.json.ts", "blog/rss.xml.ts", "blog/atom.xml.ts", "blog/feed.json.ts", "photos.md"]) {
      mkdirSync(dirname(join(root, "src/pages", page)), { recursive: true });
      writeFileSync(join(root, "src/pages", page), "");
    }
    const expected = ["/rss.xml", "/atom.xml", "/feed.json", "/blog/rss.xml", "/blog/atom.xml", "/blog/feed.json"];
    assert.deepEqual(buildFeedPaths(root), expected);
    assert.deepEqual(buildMcpConfigArtifact({ version: 1 }, root).feedPaths, expected);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("buildMcpConfigArtifact: enabled is true only when experimental.mcp === true", () => {
  assert.equal(buildMcpConfigArtifact({ version: 1 }).enabled, false);
  assert.equal(buildMcpConfigArtifact({ version: 1, experimental: { mcp: false } }).enabled, false);
  assert.equal(buildMcpConfigArtifact({ version: 1, experimental: { mcp: true } }).enabled, true);
});

test("buildMcpConfigArtifact: feedPaths matches buildFeedPaths()", () => {
  assert.deepEqual(buildMcpConfigArtifact({ version: 1 }).feedPaths, buildFeedPaths());
});
