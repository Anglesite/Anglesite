/**
 * Reads the size of each article's main picture from EmDash's media library, for the pages that
 * offer smaller copies of it (#2754). `withImageSize` (`main-image.ts`) says why the size saved in
 * the article isn't used. One query for all of a page's articles.
 */
import { getDb } from "emdash/runtime";
import type { EmDashArticleData } from "./emdash-articles.ts";
import { convertibleKey, withImageSize, type MediaSize } from "./main-image.ts";

/**
 * `articles` with their main pictures' current sizes. When the library can't be read, the sizes are
 * left out, so the pages show the originals. At most `ARTICLES_PER_PAGE` articles: D1 takes 100
 * values in one query.
 */
export async function withCurrentImageSizes(articles: EmDashArticleData[]): Promise<EmDashArticleData[]> {
  const keys = [...new Set(articles.map((article) => convertibleKey(article.image)).filter((key) => key !== undefined))];
  const sizes = new Map<string, MediaSize>();
  if (keys.length > 0) {
    try {
      const db = await getDb();
      const rows = await db.selectFrom("media").select(["storage_key", "width", "height"]).where("storage_key", "in", keys).execute();
      for (const { storage_key, width, height } of rows) sizes.set(storage_key, { width, height });
    } catch (error) {
      console.warn("[anglesite] couldn't read the main pictures' sizes, so the pages show the originals:", error);
    }
  }
  return articles.map((article) => withImageSize(article, sizes));
}
