/**
 * What Publish Site needs to write an EmDash site's articles to the Atmosphere as
 * `site.standard.document` records. The articles are in EmDash, not in git, and the Bluesky
 * credential is in the app's Keychain, not in the Worker, so the app reads this listing after it
 * publishes (`EmDashArticleListing` in the app) and writes the records itself.
 *
 * Dependency-free on purpose, like `emdash-articles.ts`: the template's `npm test` runs this with
 * no EmDash install. The secrets check is passed in for the same reason.
 */
import { articlePermalink, articleView, type EmDashArticleData } from "./emdash-articles.ts";
import { portableTextPlainText, portableTextToHtml } from "./portable-text-html.ts";

/** Bumped when the listing's shape changes in a way an older app would misread. */
export const STANDARD_SITE_LISTING_VERSION = 1;

/** How many articles one page of the listing carries. Each one carries its whole text. */
export const STANDARD_SITE_PAGE_SIZE = 50;

/** One article, with the fields a `site.standard.document` record takes from it. */
export interface StandardSiteArticle {
  /** The path the article page gives its record link (`articlePermalink`), so both agree. */
  path: string;
  title?: string;
  description?: string;
  tags: string[];
  publishedAt: string;
  updatedAt?: string;
  textContent: string;
}

/** One page of the listing. `next` is absent on the last page. */
export interface StandardSiteListing {
  version: number;
  articles: StandardSiteArticle[];
  next?: string;
}

/** The article's listing entry, or `null` for one with no public URL or publish date. */
export function standardSiteArticle(data: EmDashArticleData): StandardSiteArticle | null {
  const view = articleView(data);
  if (!view || !view.publishDate) return null;
  const edited = view.updated && view.updated.getTime() > view.publishDate.getTime();
  return {
    path: articlePermalink(view.slug),
    ...(view.title ? { title: view.title } : {}),
    ...(view.summary ? { description: view.summary } : {}),
    tags: view.tags,
    publishedAt: view.publishDate.toISOString(),
    ...(edited && view.updated ? { updatedAt: view.updated.toISOString() } : {}),
    textContent: portableTextPlainText(data.content),
  };
}

/**
 * One page of the listing. An article that `isWithheld` flags is left out, because the render
 * backstop withholds its page and its text must not reach a public record another way. The app
 * then takes back any record it had, and writes it again once the article is fixed.
 */
export function standardSiteListing(
  articles: EmDashArticleData[],
  isWithheld: (html: string, path: string) => boolean,
  next?: string,
): StandardSiteListing {
  const listed = articles.flatMap((data) => {
    const article = standardSiteArticle(data);
    if (!article) return [];
    const checked = [article.title, article.description, ...article.tags, article.textContent, portableTextToHtml(data.content)];
    return isWithheld(checked.filter(Boolean).join("\n"), article.path) ? [] : [article];
  });
  return { version: STANDARD_SITE_LISTING_VERSION, articles: listed, ...(next ? { next } : {}) };
}

/** The parts of EmDash's answer to a collection query that the listing takes. */
export interface ArticlePage {
  entries: { data: unknown }[];
  /** Set when the query failed. EmDash reports this instead of throwing, with no entries. */
  error?: Error;
  nextCursor?: string;
}

/**
 * The answer to one request for the listing. A failed query answers 503, because an empty list
 * means "every article was removed" and the app would take down their records.
 */
export function standardSiteResponse(
  page: ArticlePage,
  isWithheld: (html: string, path: string) => boolean,
): Response {
  const headers = { "Cache-Control": "no-store", "X-Robots-Tag": "noindex" };
  if (page.error) return new Response(null, { status: 503, headers });
  const listing = standardSiteListing(
    page.entries.map((e) => e.data as EmDashArticleData),
    isWithheld,
    page.entries.length > 0 ? page.nextCursor : undefined,
  );
  return new Response(JSON.stringify(listing), {
    headers: { ...headers, "Content-Type": "application/json; charset=utf-8" },
  });
}

/**
 * Whether the article's page may link to its record. Publish Site writes the records right after
 * it deploys the build, so an article published after that build has none until the next publish,
 * and a link would point at nothing. Without a build time (local development) there is no link.
 */
export function hasStandardSiteRecord(publishDate: Date | undefined, builtAt: string | undefined): boolean {
  if (!publishDate || !builtAt) return false;
  const built = Date.parse(builtAt);
  return !Number.isNaN(built) && publishDate.getTime() <= built;
}
