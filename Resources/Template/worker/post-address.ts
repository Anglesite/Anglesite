/**
 * Finds the stored post whose page is at a path of this site.
 *
 * A post keeps the address it was made at. So one from before the site got its own domain has
 * another host (#2688), and one from before #2667 has no final slash. All of them are this site's,
 * and only the path says which page is theirs.
 */
import { createMicropubStore } from "@dwk/micropub";

/**
 * The stored address of the newest post at `pathname`, on any host and with or without the final
 * slash, or `null`. Deleted posts count unless `liveOnly` is set.
 */
export async function storedAddressAtPath(
  database: D1Database,
  pathname: string,
  { liveOnly = false }: { liveOnly?: boolean } = {},
): Promise<string | null> {
  // Creates the table on a site that has no posts yet.
  await createMicropubStore({ MICROPUB_DB: database }).init();
  const bare = pathname.replace(/\/$/, "");
  // The path starts at the first "/" after the eight characters of "https://".
  const post = await database.prepare(
    `SELECT url FROM posts WHERE substr(url, instr(substr(url, 9), '/') + 8) IN (?, ?)${liveOnly ? " AND deleted = 0" : ""}
     ORDER BY created_at DESC LIMIT 1`,
  ).bind(bare, `${bare}/`).first<{ url: string }>();
  return post?.url ?? null;
}
