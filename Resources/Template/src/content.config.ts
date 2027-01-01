import { defineCollection } from "astro:content";
import { z } from "astro/zod";
import { readConfig } from "../scripts/config.ts";
import { glob } from "./lib/content-glob.ts";
import { createContentAPILoader } from "./lib/content-loader";
import { socialFields, notesSchema, articlesSchema } from "./lib/content-schemas.ts";

/**
 * Picks the CMS content-API loader when `.site-config`'s `CMS_CONTENT_API_URL` is set (CMS mode,
 * slice 4), otherwise the existing `glob()` loader (today's behavior, unchanged for every
 * un-provisioned site). Same zod schema validates entries from either loader (#799 §C.4).
 */
function collectionLoader(name: string) {
  const apiURL = readConfig("CMS_CONTENT_API_URL");
  return apiURL ? createContentAPILoader(name, { apiURL }) : glob({ pattern: "**/*.md", base: `./src/content/${name}` });
}

// Blog posts live as Markdown in src/content/blog/. The glob loader derives each
// entry's `id` from its filename (e.g. hello-post.md -> "hello-post"),
// which becomes the /blog/<id>/ URL.
const blog = defineCollection({
  loader: collectionLoader("blog"),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    // #2557: `typography: false` shows this post exactly as written (scripts/typography.ts). The
    // registry-backed collections below carry the same field from ContentTypeRegistry (#2566).
    typography: z.boolean().optional(),
    title: z.string(),
    pubDate: z.coerce.date(),
    // #1995: when the owner last changed the post for readers. Same name as in `articles`.
    updated: z.coerce.date().optional(),
    description: z.string().optional(),
    // The writer, when it isn't the site's owner: an imported blog can have more than one (#1615).
    author: z.string().optional(),
    tags: z.array(z.string()).optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const notes = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/notes" }),
  schema: notesSchema,
});

const articles = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/articles" }),
  schema: articlesSchema,
});

const photos = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/photos" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    image: z.string(),
    imageAlt: z.string().optional(),
    caption: z.string().optional(),
    publishDate: z.coerce.date(),
    tags: z.array(z.string()).optional(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const albums = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/albums" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    title: z.string(),
    images: z.array(z.string()),
    imageAlts: z.array(z.string()).optional(),
    publishDate: z.coerce.date(),
    tags: z.array(z.string()).optional(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const bookmarks = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/bookmarks" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    bookmarkOf: z.string().url(),
    title: z.string().optional(),
    // Root-relative path to the bookmarked page's Open Graph card image, downloaded into
    // `public/images/` by quick capture (#1451) — same convention as `photos`' own `image`, and
    // rendered by `Hentry.astro`/`IndexEntry.astro`'s existing `u-photo` handling. Optional: a
    // page with no `og:image`, or one that couldn't be fetched, still makes a valid link post.
    image: z.string().optional(),
    publishDate: z.coerce.date(),
    tags: z.array(z.string()).optional(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const replies = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/replies" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    inReplyTo: z.string().url(),
    publishDate: z.coerce.date(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const likes = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/likes" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    likeOf: z.string().url(),
    publishDate: z.coerce.date(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const rsvps = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/rsvps" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    inReplyTo: z.string().url(),
    rsvp: z.enum(["yes", "no", "maybe", "interested"]),
    publishDate: z.coerce.date(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const checkins = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/checkins" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    location: z.string(),
    venueUrl: z.string().url().optional(),
    publishDate: z.coerce.date(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const reposts = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/reposts" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    repostOf: z.string().url(),
    publishDate: z.coerce.date(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const announcements = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/announcements" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    title: z.string(),
    publishDate: z.coerce.date(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const events = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/events" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    name: z.string(),
    start: z.coerce.date(),
    end: z.coerce.date().optional(),
    location: z.string().optional(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const reviews = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/reviews" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    itemReviewed: z.string(),
    rating: z.number(),
    publishDate: z.coerce.date(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const items = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/items" }),
  schema: z.object({
    ...socialFields,
    lang: z.string().optional(),
    name: z.string(),
    price: z.string().optional(),
    section: z.string().optional(),
    order: z.number().optional(),
    image: z.string().optional(),
    imageAlt: z.string().optional(),
    typography: z.boolean().optional(),
    draft: z.boolean().default(false),
  }).strict(),
});

const members = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/members" }),
  schema: z.object({
    ...socialFields,
    name: z.string(),
    role: z.string().optional(),
    joinedDate: z.coerce.date(),
    photo: z.string().optional(),
    links: z.array(z.string()).optional(),
  }).strict(),
});

const blogroll = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/blogroll" }),
  schema: z.object({
    ...socialFields,
    name: z.string(),
    url: z.string().url(),
    feedURL: z.string().url().optional(),
    addedDate: z.coerce.date(),
  }).strict(),
});

export const collections = { blog, notes, articles, photos, albums, bookmarks, replies, likes, rsvps, checkins, reposts, announcements, events, reviews, items, members, blogroll };
