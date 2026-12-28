#!/usr/bin/env npx tsx
/**
 * Build-time generator for `worker/mcp-config.json` (#1576): the MCP feature's runtime-relevant
 * config, derived from `anglesite.json`'s `experimental.mcp` flag. Gitignored, derived, never
 * hand-edited — regenerated at `prebuild` (and before `npm run test:worker`, via the
 * `pretest:worker` script) the same way `scripts/experiments-artifact.ts` regenerates
 * `worker/experiments.json`. `worker/mcp-server.ts` statically imports the written file, so it
 * must exist before that file is bundled by Astro, `cf` or Vitest.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { readAnglesiteConfig, type AnglesiteConfig } from "./anglesite-config.ts";
import { FEED_COLLECTIONS } from "../src/lib/feeds.ts";
import { hasPage } from "../src/lib/site-pages.ts";
import type { McpConfigArtifact } from "../worker/mcp-config.ts";

/** The feed URLs of the site at `siteRoot`: three root-level formats (the site's primary feed,
 *  unprefixed) plus three formats per `FEED_COLLECTIONS` entry, without the ones that have no file
 *  in `src/pages/`. A site gets a collection's feeds with its first entry (`site-pages.ts`). */
export function buildFeedPaths(siteRoot: string = process.cwd()): string[] {
  const root = ["/rss.xml", "/atom.xml", "/feed.json"];
  const perCollection = Object.keys(FEED_COLLECTIONS).flatMap((collection) => [
    `/${collection}/rss.xml`,
    `/${collection}/atom.xml`,
    `/${collection}/feed.json`,
  ]);
  return [...root, ...perCollection].filter((path) => hasPage(path, siteRoot));
}

export function buildMcpConfigArtifact(config: AnglesiteConfig, siteRoot: string = process.cwd()): McpConfigArtifact {
  return {
    enabled: config.experimental?.mcp === true,
    feedPaths: buildFeedPaths(siteRoot),
  };
}

function writeMcpConfigArtifact(siteRoot: string): void {
  const artifact = buildMcpConfigArtifact(readAnglesiteConfig(siteRoot), siteRoot);
  const outDir = resolve(siteRoot, "worker");
  mkdirSync(outDir, { recursive: true });
  writeFileSync(resolve(outDir, "mcp-config.json"), JSON.stringify(artifact, null, 2) + "\n", "utf-8");
}

function main(): void {
  writeMcpConfigArtifact(process.cwd());
  console.log("Wrote worker/mcp-config.json");
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main();
}
