/**
 * IndieWeb Post Type Discovery (https://www.w3.org/TR/post-type-discovery/), extended with a
 * `bookmark-of` check and a count-based photo/album split, mapping an incoming Micropub mf2
 * object to the Astro content collection it should land in once synced to git. See
 * docs/superpowers/specs/2026-07-24-micropub-content-sync-design.md §1.
 *
 * `discoverCollection` returns `null` for any type this bridge doesn't support yet (an
 * unrecognized `h-*` type, or `video`) — the caller must fall back to `@dwk/micropub`'s own
 * default flat-URL policy rather than guessing a collection.
 */

import { createMicropubStore, type GeneratePostUrl, type Mf2Object, type MicropubCommands } from "@dwk/micropub";

function hasProperty(mf2: Mf2Object, name: string): boolean {
  const values = mf2.properties[name];
  return Array.isArray(values) && values.length > 0;
}

/**
 * Mirrors `worker.ts`'s AP fan-out `extractMf2ContentString` — same mf2 rich-text shape. The
 * standard Micropub JSON *create* shape for HTML content is `content: [{"html": "..."}]` with NO
 * `value` key at all — `value` only appears in mf2 read back off a rendered page, not in what a
 * client posts — so `html` is checked as a fallback, not just `value`.
 */
function plainTextContent(mf2: Mf2Object): string {
  const raw = mf2.properties.content?.[0];
  if (typeof raw === "string") return raw;
  if (raw && typeof raw === "object") {
    const obj = raw as { value?: unknown; html?: unknown };
    if (typeof obj.value === "string") return obj.value;
    if (typeof obj.html === "string") return obj.html;
  }
  return "";
}

export function discoverCollection(mf2: Mf2Object): string | null {
  const type = mf2.type[0];
  if (type === "h-event") return "events";
  if (type === "h-review") return "reviews";
  if (type !== undefined && type !== "h-entry") return null;

  // Checked before the supported types below (bookmark-of/like-of/in-reply-to) so a combination
  // like RSVP + in-reply-to classifies as an RSVP, not a reply. `video` is still unsupported —
  // skipped rather than miscategorized as a note/article.
  if (hasProperty(mf2, "repost-of")) return "reposts";
  if (hasProperty(mf2, "rsvp")) return "rsvps";
  if (hasProperty(mf2, "checkin")) return "checkins";
  if (hasProperty(mf2, "video")) return null;

  if (hasProperty(mf2, "bookmark-of")) return "bookmarks";
  if (hasProperty(mf2, "like-of")) return "likes";
  if (hasProperty(mf2, "in-reply-to")) return "replies";

  const photoCount = mf2.properties.photo?.length ?? 0;
  if (photoCount === 1) return "photos";
  if (photoCount > 1) return "albums";

  const name = mf2.properties.name?.[0];
  if (typeof name === "string" && name.trim().length > 0) {
    const trimmedName = name.trim();
    const content = plainTextContent(mf2).trim();
    if (content.length > 0 && !content.startsWith(trimmedName)) return "articles";
  }
  return "notes";
}

/** Lowercase, dash-separated slug derived from arbitrary text (max 80 chars). */
function slugify(text: string): string {
  return text
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 80);
}

/** A short, collision-resistant slug: base36 timestamp plus random suffix. */
function randomSlug(): string {
  const time = Date.now().toString(36);
  const rand = Math.floor(Math.random() * 36 ** 4)
    .toString(36)
    .padStart(4, "0");
  return `${time}-${rand}`;
}

/**
 * Same slug policy as `@dwk/micropub`'s own default `generatePostUrl` (`mp-slug` → a slug
 * derived from `name` → a timestamp-based slug) — reimplemented here (not imported) because
 * the package doesn't export its internal `slugify`/`randomSlug` helpers. Kept identical so a
 * post's slug doesn't change depending on whether its type was recognized (see {@link postUrls},
 * which uses the same slug for both the type-aware and flat-URL fallback branches).
 *
 * `commands.slug` (the Micropub `mp-slug` command) is client-supplied and unvalidated by
 * `@dwk/micropub` — it must be run through `slugify()` just like the name-derived fallback, or a
 * value containing `/` produces a multi-segment slug that either smuggles an unrecognized post
 * into a collection (flat-URL fallback happens to look like `collection/slug`) or breaks the
 * Swift-side `collectionAndSlug` two-segment parser for a real, recognized post. Slugifying can
 * itself reduce a command to an empty string (e.g. `"///"`), so all three sources fall through in
 * priority order rather than short-circuiting on a merely-present `commands.slug`.
 */
export function generateSlug(mf2: Mf2Object, commands: MicropubCommands): string {
  const name = mf2.properties.name?.[0];
  const fromCommand = commands.slug ? slugify(commands.slug) : "";
  const fromName = typeof name === "string" && name.trim() ? slugify(name) : "";
  return fromCommand || fromName || randomSlug();
}

/**
 * The address policy for new Micropub posts on `baseUrl`: `/<collection>/<slug>/`, or `/<slug>/`
 * for a type without a collection. It ends in the slash that the page is served with (#2667), so
 * the address in `Location` and in the note that followers get doesn't go through a redirect.
 *
 * `@dwk/micropub` gets past an address that is taken by adding to its end, which after a slash
 * would name a page that never exists (`/notes/hello/-x7k2`). So a taken slug changes here. A post
 * from before #2667 keeps its stored address, which has no slash but is the same page, so that form
 * counts as taken too. Only two posts made with one slug in the same instant still get the
 * package's own suffix.
 */
export function postUrls(database: D1Database, baseUrl: string): GeneratePostUrl {
  const store = createMicropubStore({ MICROPUB_DB: database });
  return async (post, commands) => {
    const slug = generateSlug(post, commands);
    const collection = discoverCollection(post);
    const folder = collection ? `${baseUrl}/${collection}/` : `${baseUrl}/`;
    let free = slug;
    for (let attempt = 0; attempt < 5; attempt++) {
      const posts = await Promise.all([store.getPost(`${folder}${free}/`), store.getPost(`${folder}${free}`)]);
      if (posts.every((taken) => taken === null)) break;
      free = `${slug}-${Math.floor(Math.random() * 36 ** 4).toString(36).padStart(4, "0")}`;
    }
    return `${folder}${free}/`;
  };
}
