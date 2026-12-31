import type { GetStaticPaths } from "astro";
import { getCollection } from "astro:content";
import { readAnglesiteConfig } from "../../scripts/anglesite-config.ts";
import {
  SEARCH_INDEX_COLLECTIONS,
  buildSearchIndex,
  type SearchableEntry,
} from "../lib/mcp-search-entries.ts";

/**
 * Build-time JSON search index for the MCP `search_posts` tool (#1576) — same shape/precedent as
 * `sitemap.xml.ts`, fetched at request time by `worker/mcp-server.ts` via the `ASSETS` binding
 * and filtered server-side. When `experimental.mcp` is off, there is no such file, matching every
 * other inert-when-disabled artifact this feature adds.
 *
 * That is why the name is a parameter: a route with a fixed name always has a page, and Astro logs
 * a warning on each build when the page has nothing in it.
 */
export const getStaticPaths = (() =>
  readAnglesiteConfig(process.cwd()).experimental?.mcp === true ? [{ params: { index: "mcp-search-index" } }] : []
) satisfies GetStaticPaths;

export async function GET() {
  const entries: SearchableEntry[] = [];
  for (const collection of SEARCH_INDEX_COLLECTIONS) {
    const posts = await getCollection(collection, ({ data }) =>
      import.meta.env.PROD ? !(data as { draft?: boolean }).draft : true,
    );
    for (const post of posts) {
      entries.push({ collection, id: post.id, data: post.data as Record<string, unknown>, body: post.body });
    }
  }

  return new Response(JSON.stringify(buildSearchIndex(entries)), {
    headers: { "Content-Type": "application/json" },
  });
}
