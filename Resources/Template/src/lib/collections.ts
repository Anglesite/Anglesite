/**
 * Routed content collections, declared once so the dynamic route and the per-vocabulary
 * layouts can't drift from each other (or from content.config.ts).
 */

import type { CollectionKey } from "astro:content";

/**
 * `Name`, less what this site's own `content.config.ts` doesn't declare. This file is kept current
 * in every site and the config is not, so a site from before a post type was added has the name
 * here and no such collection. Reading that collection gives no entries, but its name is a type
 * error in the site's pages, which stops the site's build (#2642).
 */
type InSite<Name extends string> = Extract<Name, CollectionKey>;

const hentryNames = [
  "notes", "articles", "photos", "albums",
  "bookmarks", "replies", "likes", "rsvps", "checkins", "reposts", "announcements",
] as const;
const entryNames = [...hentryNames, "events", "reviews"] as const;

/** The eleven h-entry collections that share Hentry.astro. */
export type HentryCollection = InSite<(typeof hentryNames)[number]>;
export const HENTRY_COLLECTIONS = hentryNames as readonly string[] as readonly HentryCollection[];

/** Every routed collection: h-entry plus the vocabularies with their own layout. */
export type EntryCollection = InSite<(typeof entryNames)[number]>;
export const ENTRY_COLLECTIONS = entryNames as readonly string[] as readonly EntryCollection[];
/** Every name in {@link ENTRY_COLLECTIONS}, also one that this site doesn't declare: for the
 * app-owned tables that have a row for each. */
export type EntryCollectionName = (typeof entryNames)[number];

/**
 * The collections whose schema declares a `tags` field (see `content.config.ts` /
 * `content-schemas.ts`) — the set `/tags/[tag]/` and `/tags/` aggregate over. `replies`,
 * `likes`, `rsvps`, `checkins`, and `reposts` are h-entry collections but have no `tags` field,
 * so they're deliberately excluded here even though they're in `HENTRY_COLLECTIONS` above.
 *
 * `blog` has the field since #1615. This file is kept current in every site and the config isn't, so
 * in an older site no post of the blog has tags, and the blog adds nothing here.
 */
export const TAGGED_COLLECTIONS = ["blog", "notes", "articles", "photos", "albums", "bookmarks"] as const;
export type TaggedCollection = (typeof TAGGED_COLLECTIONS)[number];
