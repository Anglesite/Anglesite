# A new site starts with four pages

**Date:** 2026-12-28
**Status:** current

## Decision

A new blank site has these pages and no others:

1. Home
2. About
3. Blog, with one post
4. IndieWeb (`src/pages/indiemark.astro`: what the site does with no social network. The owner also
   sees which features are on.)

Before, a new site had a page for each post type, one sample entry in each collection, and pages for
tags, the timeline, the blogroll, the resume, the community and search. Most owners need few of them,
and an owner had to delete the samples one at a time.

The site also keeps files that are not pages to its owner: the not-found page (`404.astro`, which the
sidebar does not show), the feeds, the sitemap and the pages that show one entry
(`src/pages/[collection]/`, and `src/pages/items/[...slug].astro` for an item). A new entry is a draft,
and these pages let its owner see it in the preview. Each collection keeps its folder in `src/content/`, which is empty.

## How the other pages come back

The template keeps all its pages. Two lists name the ones that a new site starts without, and
`SitePageSetsTests` fails when they differ:

- `Resources/Template/scripts/scaffold.sh` leaves them out of a new site.
- `SitePageSets` in AnglesiteCore copies a set of them into a site when the site first needs it.

| Set | Added when the site has |
|---|---|
| `notes`, `photos` and each other post type with a list | an entry of that type |
| `timeline` | an entry of one of those types, because the timeline puts them together with the blog |
| `tags` | an entry with a tag |
| `events` | an event |
| `items` | an item: a product, a dish, a service or a plan |
| `blogroll` | a blogroll entry |
| `resume` | a resume (`src/data/resume.json`) |
| `community` | members or shared posts, or the site was made as a community |
| `search` | ten entries of any type |

A draft does not count: visitors do not see it, so its list would be empty for them. The pages come
when the owner publishes the entry.

The app looks after it writes an entry, after a site opens, after an import, after posts arrive from
other apps through Micropub, and as each publish of the site starts. So it does not matter which way
an entry came, and a tag that the owner adds in the editor has its page when it goes online.

With the first event, the app also writes `TIME_ZONE` in `.site-config` on a site that has none: an
event's times are in UTC in its file, and visitors read them in the owner's time zone.

The home page links to the timeline, and the timeline links to every entry. So visitors can find each
list's entries without a menu. A site that starts from a starter has other links on its home page, so
its header has them: the timeline when the site has that page, and the blog when it has a post.

The search page does not come to an EmDash site. Its articles are in EmDash and are rendered on
request, and Pagefind indexes only pages that the build makes.

`PAGE_SETS` in `.site-config` has the names of the sets that a site got. This has three results:

- Each set is added one time. A page that the owner deletes stays deleted.
- A page that the site already has at the same address is kept, for example one from an import.
- A site without the key is from before this change, and the app adds nothing to it and removes
  nothing from it.

A layout or a theme asks `hasPage` (`src/lib/site-pages.ts`) before it links to one of these pages.

## Alternatives

- **Routes that the build makes** (Astro's `injectRoute`). The pages would not be files, so an owner
  could not open or change them in Anglesite.
- **Pages in the site that the sidebar hides.** Visitors and search engines would still find a list
  with nothing in it.
- **A question to the owner** for each page. The site's content already gives the answer.

## Consequences

- A collection can be empty, and a site can have no event and no review. The build check for
  microformats failed on such a site, and Astro logged a warning for each empty collection. Both are
  corrected (`scripts/microformats.ts`, `src/lib/content-glob.ts`).
- A new page in the template goes to new sites only if someone adds it to the first pages on purpose:
  `SitePageSetsTests` fails until the page is in one of the two groups.
