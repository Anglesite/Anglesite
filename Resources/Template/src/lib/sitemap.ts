/**
 * sitemap.xml generation (#982). Pure helpers here; `sitemap-data.ts` does the `astro:content`
 * fetching and `src/pages/sitemap.xml.ts` is the thin route, mirroring how the feeds are split.
 *
 * A sitemap is what lets a crawler discover pages it can't reach by following links, and
 * `<lastmod>` is what tells it which of those pages changed since its last visit.
 */
import { escapeXml } from "./feeds.ts";
import type { RobotsConfigEntry } from "./robots-config.ts";

export interface SitemapUrl {
  /** Absolute URL of the page. */
  loc: string;
  /** When the page last changed; omitted from the output when absent. */
  lastmod?: Date;
  /** The page in each of its languages, itself included, with absolute URLs (#2947). */
  alternates?: { hreflang: string; href: string }[];
}

/** One routed content entry, in the shape `sitemap-data.ts` reads out of `astro:content`. */
export interface SitemapEntry {
  collection: string;
  id: string;
  data: Record<string, unknown>;
}

/**
 * The route Astro builds one page file at, or undefined when the file isn't a page worth
 * listing. Deriving these from the files that actually exist — rather than a hardcoded list —
 * is what keeps the sitemap from advertising a page the owner deleted, and picks up a page they
 * added for free. Dynamic routes are skipped because their pages come from the collections,
 * which are enumerated separately; `404` is skipped because a sitemap lists pages worth
 * indexing.
 */
export function routePathForPage(file: string): string | undefined {
  const relative = file.slice(file.lastIndexOf("pages/") + "pages/".length);
  if (relative.includes("[")) return undefined;
  const withoutExtension = relative.replace(/\.(astro|md|mdx)$/, "");
  if (withoutExtension === "404") return undefined;
  const path = withoutExtension.replace(/(^|\/)index$/, "").replace(/\/$/, "");
  return path === "" ? "/" : `/${path}/`;
}

/** Adds a trailing slash when `path` lacks one, so a route and a robots-config entry compare
 *  equal regardless of which convention each happened to be written in. */
function withTrailingSlash(path: string): string {
  return path.endsWith("/") ? path : `${path}/`;
}

/**
 * `paths` with every route excluded that has a matching `noindex` entry in
 * `src/data/robots-config.json` — the general mechanism behind #1518 slice 5's gate requirement
 * that a scaffolded A/B-test variant page never appear in the sitemap. Nothing here is
 * experiment-specific: a noindexed page belongs in neither search results nor the sitemap that
 * feeds them, whatever put it there.
 */
export function excludeNoindexed(paths: string[], noindex: RobotsConfigEntry[]): string[] {
  const noindexed = new Set(noindex.map((entry) => withTrailingSlash(entry.path)));
  return paths.filter((path) => !noindexed.has(withTrailingSlash(path)));
}

/**
 * Every URL in the sitemap: the static routes, then one per content entry. Entry URLs use the
 * same `/collection/id/` shape as the feed links (`toFeedItem`), because they are the same pages.
 * The home page sorts first; the rest keep a stable alphabetical order so a rebuild that changed
 * no content produces a byte-identical sitemap.
 */
export function buildSitemapUrls(
  site: string,
  staticPaths: string[],
  entries: SitemapEntry[],
): SitemapUrl[] {
  const sortedPaths = [...staticPaths].sort((a, b) =>
    a === "/" ? -1 : b === "/" ? 1 : a.localeCompare(b),
  );
  return [
    ...sortedPaths.map((path) => ({ loc: new URL(path, site).href })),
    ...entries.map((entry) => ({
      loc: new URL(`/${entry.collection}/${entry.id}/`, site).href,
      lastmod: lastmodFor(entry.data),
    })),
  ];
}

/**
 * Date keys the content collections use, most-recently-meaningful first. A single precedence
 * list rather than a per-collection table: every routed collection in `content.config.ts` dates
 * its entries with one of these, and a collection added later inherits the behavior for free.
 * `updated` (blog posts and articles) comes first: "this is the date crawlers should re-check" is
 * exactly what `<lastmod>` is for. `updatedDate`, Astro's own name for it, isn't in any schema.
 */
const LASTMOD_KEYS = ["updated", "updatedDate", "pubDate", "publishDate", "start"] as const;

/**
 * The `<lastmod>` for one entry, or undefined when it has no usable date — the element is
 * optional, and omitting it is better than emitting a wrong or invalid one.
 */
export function lastmodFor(data: Record<string, unknown>): Date | undefined {
  for (const key of LASTMOD_KEYS) {
    const raw = data[key];
    if (raw === undefined || raw === null) continue;
    const date = raw instanceof Date ? raw : new Date(String(raw));
    if (!Number.isNaN(date.getTime())) return date;
  }
  return undefined;
}

export function renderSitemap(urls: SitemapUrl[]): Response {
  const entries = urls
    .map((url) => {
      const lastmod = url.lastmod ? `\n    <lastmod>${url.lastmod.toISOString()}</lastmod>` : "";
      const alternates = (url.alternates ?? [])
        .map(({ hreflang, href }) =>
          `\n    <xhtml:link rel="alternate" hreflang="${escapeXml(hreflang)}" href="${escapeXml(href)}"/>`)
        .join("");
      return `  <url>\n    <loc>${escapeXml(url.loc)}</loc>${lastmod}${alternates}\n  </url>`;
    })
    .join("\n");
  // The second namespace only where it is used, so that a site with no translations keeps its file.
  const xhtml = urls.some((url) => url.alternates?.length) ? ' xmlns:xhtml="http://www.w3.org/1999/xhtml"' : "";
  const xml = `<?xml version="1.0" encoding="utf-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"${xhtml}>
${entries}
</urlset>
`;
  return new Response(xml, {
    headers: { "Content-Type": "application/xml; charset=utf-8" },
  });
}

/**
 * A sitemap index (#2133): the sitemaps that together list one site. An EmDash site's pages are
 * prerendered while its articles come from EmDash on request, so `/sitemap.xml` names one sitemap
 * for each, and `robots.txt` keeps pointing at `/sitemap.xml` either way.
 */
export function renderSitemapIndex(sitemaps: SitemapUrl[]): Response {
  const entries = sitemaps
    .map((sitemap) => {
      const lastmod = sitemap.lastmod ? `\n    <lastmod>${sitemap.lastmod.toISOString()}</lastmod>` : "";
      return `  <sitemap>\n    <loc>${escapeXml(sitemap.loc)}</loc>${lastmod}\n  </sitemap>`;
    })
    .join("\n");
  const xml = `<?xml version="1.0" encoding="utf-8"?>
<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${entries}
</sitemapindex>
`;
  return new Response(xml, {
    headers: { "Content-Type": "application/xml; charset=utf-8" },
  });
}
