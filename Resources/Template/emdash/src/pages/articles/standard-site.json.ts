// The site's published articles for Publish Site, which writes them to the Atmosphere as
// Standard.site records after it deploys. EmDash keeps the articles and the app keeps the Bluesky
// credential, so the app reads them here, a page at a time (`?cursor=`). It lists only what the
// article pages already show the public; `src/lib/standard-site-articles.ts` says what is left out.
// Never cached, so a publish always reads the articles as they are now.
import type { APIContext } from "astro";
import { getEmDashCollection } from "emdash";
import { renderIssues } from "../../../scripts/emdash-gate/render-backstop.ts";
import type { EmDashArticleData } from "../../lib/emdash-articles.ts";
import { STANDARD_SITE_PAGE_SIZE, standardSiteListing } from "../../lib/standard-site-articles.ts";

export const prerender = false;

export async function GET(context: APIContext) {
  const cursor = context.url.searchParams.get("cursor") ?? undefined;
  const page = await getEmDashCollection("articles", {
    orderBy: { published_at: "desc" },
    limit: STANDARD_SITE_PAGE_SIZE,
    ...(cursor ? { cursor } : {}),
  });
  const listing = standardSiteListing(
    page.entries.map((e) => e.data as unknown as EmDashArticleData),
    (html, path) => renderIssues(html, path).length > 0,
    page.entries.length > 0 ? page.nextCursor : undefined,
  );
  return new Response(JSON.stringify(listing), {
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Robots-Tag": "noindex",
    },
  });
}
