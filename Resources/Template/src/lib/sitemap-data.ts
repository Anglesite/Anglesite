import { getCollection } from "astro:content";
import { ENTRY_COLLECTIONS } from "./collections.ts";
import { readRobotsConfig } from "./robots-config.ts";
import {
  buildSitemapUrls,
  excludeNoindexed,
  routePathForPage,
  type SitemapEntry,
  type SitemapUrl,
} from "./sitemap.ts";
import { pageTranslations } from "./translations.ts";

/**
 * The static page files, resolved at build time by Vite. `eager: false` keeps this to a list of
 * paths — the modules themselves are never loaded, only their filenames matter. The glob lives
 * here rather than in `sitemap.ts` so the pure helpers stay runnable under `node --test`.
 */
const PAGE_FILES = import.meta.glob("../pages/**/*.{astro,md,mdx}");

/** Routes for the pages that exist in this site, dynamic routes and 404 excluded, and any route
 *  the site has marked noindex (#1518 slice 5: this is what keeps a scaffolded A/B-test variant
 *  page out of the sitemap, without any experiment-specific logic here). */
function staticPaths(): string[] {
  const paths = Object.keys(PAGE_FILES)
    .map(routePathForPage)
    .filter((path): path is string => path !== undefined);
  return excludeNoindexed(paths, readRobotsConfig(process.cwd()).noindex);
}

/**
 * Every routed collection: the typed content types plus `blog`, which has its own route
 * (`src/pages/blog/[...slug].astro`) rather than going through `[collection]/[...slug].astro`.
 *
 * `items` has a route of its own too, and a site only has it with its first item. This file reaches
 * every site, so it asks for that route: a site's own `items` collection has other addresses.
 */
const SITEMAP_COLLECTIONS = [
  "blog", ...ENTRY_COLLECTIONS, ...("../pages/items/[...slug].astro" in PAGE_FILES ? ["items"] : []),
];

/**
 * The sitemap's URLs for this build. Draft filtering matches the page routes exactly —
 * `import.meta.env.PROD ? !draft : true` — rather than the feeds' unconditional exclusion,
 * because a sitemap must list the pages the build actually produced and nothing else: a `<loc>`
 * that 404s is worse than an omitted one.
 */
export async function getSitemapUrls(site: string): Promise<SitemapUrl[]> {
  const entries: SitemapEntry[] = [];
  for (const collection of SITEMAP_COLLECTIONS) {
    // `as any` on the collection name (the loop erases the literal-union type) makes the result
    // `unknown[]`, so the entries are re-typed here the same way `feed-data.ts` does it.
    const visible: any[] = await getCollection(collection as any, (entry: any) =>
      import.meta.env.PROD ? !entry.data.draft : true,
    );
    for (const entry of visible) {
      entries.push({ collection, id: entry.id, data: entry.data });
    }
  }
  return buildSitemapUrls(site, staticPaths(), entries).map((url) => {
    const { alternates } = pageTranslations(new URL(url.loc).pathname);
    if (alternates.length === 0) return url;
    return { ...url, alternates: alternates.map(({ hreflang, path }) => ({ hreflang, href: new URL(path, site).href })) };
  });
}
