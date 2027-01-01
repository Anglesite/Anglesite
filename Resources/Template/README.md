# Anglesite site

An Astro project managed by [Anglesite](https://github.com/Anglesite/Anglesite). This is
the canonical, externally-editable copy of your site: it is a plain git repository, so you can
clone it, edit it in any editor, and build it without the app.

This file is also the source template the app scaffolds new sites from, so it describes the
project layout rather than any one site's content.

## Content licensing

`src/data/licensing.json` declares the license applied to your content. It holds a site-wide
default plus optional per-collection overrides:

```json
{
  "default": { "url": "https://creativecommons.org/licenses/by/4.0/", "name": "CC BY 4.0" },
  "collections": {
    "photos": { "url": "https://creativecommons.org/licenses/by-nc/4.0/", "name": "CC BY-NC 4.0" },
    "notes": null
  },
  "usage": {
    "search": "yes", "aiInput": "no", "aiTrain": "no",
    "blockAICrawlers": true, "botBlocklistManagedBy": "anglesite"
  },
  "publishRSL": false
}
```

- `"default": null` (the scaffolded value) means **all rights reserved** — nothing is emitted.
- A collection set to `null` asserts nothing, overriding the site default.
- `bookmarks`, `replies`, `likes`, and `reviews` assert nothing **by default**, because those
  entries are about someone else's work. Set an explicit override if you want a license on them.

The `usage` block states, site-wide, what AI systems may do with your content. Each of `search`,
`aiInput`, and `aiTrain` is `"yes"` or `"no"`; omit a key to state no preference. `robots.txt`
derives both of its crawler signals from this block:

- The `Content-Signal` directive gets one `key=value` pair per stated purpose — emitted
  unconditionally, regardless of `botBlocklistManagedBy` below.
- `"blockAICrawlers": true` adds `Disallow: /` records for 17 named AI agents. It only takes effect
  when `aiInput` and `aiTrain` are **both** `"no"` — blocking a crawler while permitting the use it
  performs would be self-contradictory, so the build ignores it and says so — **and** when
  `botBlocklistManagedBy` is `"anglesite"` (see below).
- `"botBlocklistManagedBy"` is `"anglesite"` (the default; an absent key behaves the same) or
  `"cloudflare"`. `"cloudflare"` suppresses the 17-bot `Disallow` block entirely, regardless of
  `blockAICrawlers`, on the assumption that Cloudflare's own dashboard-driven Bot Preference Sync
  handles named-bot blocking for the zone instead. Anglesite does not check that the setting is
  turned on in Cloudflare's dashboard — this field only tells the build who's responsible. When it
  is on, [Cloudflare prepends its own rules](https://developers.cloudflare.com/bots/additional-configurations/managed-robots-txt/)
  to this file, and they can include a `Content-Signal` line of their own. Its actions go further
  than this file: Block, and Disallow for Training, also refuse matching crawlers at Cloudflare's
  edge.

The resolved license is emitted three ways: `license` in the page's schema.org JSON-LD,
`u-license` in the entry's Microformats2 markup, and `<link rel="license">` in `<head>`.
Set `COPYRIGHT_HOLDER` in `.site-config` to name the rights holder in the footer; it falls back
to your profile name.

`"publishRSL": true` adds [RSL](https://rslstandard.org/rsl) as a fourth projection of this same
policy — declaratory, not enforcement: as of this writing no AI crawler is confirmed to honor RSL,
so it records your terms in machine-readable form rather than protecting anything. It only takes
effect with a usable `https://` `SITE_URL` set in `.site-config` (RSL's own discovery surfaces need
an absolute URL to point at). When active, the build writes `public/rsl.xml` — one `<content>`
block per the site default plus any collection that diverges from it, each declaring the same
`usage` permits/prohibits and (for a Creative Commons license Anglesite recognizes) a `free` or
`attribution` `<payment>` — and adds a matching `License:` line to `robots.txt`, a `Link:
rel="license"` header via `public/_headers`, a `<link rel="license" type="application/rsl+xml">` in
every page's `<head>`, and an `xmlns:rsl` `<rsl:content>` element per item in the RSS/Atom feeds.
Anglesite never emits an RSL `<legal type="warranty">`/`<legal type="attestation">`, a `<payment>`
type other than `free`/`attribution`, or a `<reporting>` element — see
`docs/superpowers/specs/2026-07-26-really-simple-licensing-spike.md` §Q3 for why.

## Pictures

When the site builds, each JPEG or PNG that a page shows from this site gets a WebP copy beside it in
`dist/` (`photo.jpg` → `photo.jpg.webp`), and the page offers the copy to browsers that can show it.
The original stays as the `<img>`'s own `src`, for browsers that can't. A picture stays as it is when
a copy wouldn't be clearly smaller, when it already has a `srcset` or a `<picture>`, or when a
stylesheet selects it by its position (`figure > img`), because the copy needs a `<picture>` element
around the image. `scripts/webp-copies.ts` has the full list.

- `WEBP_COPIES=off` in `.site-config` turns the copies off for the whole site.
- `data-no-webp` on an `<img>` turns them off for that one. Use it when a script changes the image's
  `src`: with a copy on offer, the browser would keep showing the first picture.

## Navigation menu

A new site's menu has links to its first pages. To make your own menu, put a list in
`src/data/menu.json`, in the order of the menu. An entry is a link, or a folder with links in it:

```json
[
  { "label": "News", "path": "/news/" },
  {
    "label": "Visit",
    "links": [
      { "label": "Hours", "path": "/hours/" },
      { "label": "Directions", "path": "https://maps.apple.com/?q=Santa+Clara" }
    ]
  }
]
```

- The number of links has no limit. A folder holds links only, and not another folder.
- A press on the title of a folder opens it. The folder has no page of its own, so make that page its
  first link.
- A `path` is a page of this site (`/hours/`), a place on a page (`/visit/#parking`), or a full
  address. An entry with no label or no path doesn't show, and neither does an empty folder.
- On a phone, a menu with a folder or with more than four links becomes one Menu button.
- With this file, the site doesn't use the `MENU_ITEM_` settings in `.site-config` any more. A site
  without the file still does.

`src/lib/site-menu.ts` reads the file, and `src/components/SiteMenu.astro` shows it. The folders are
[popovers](https://developer.mozilla.org/en-US/docs/Web/API/Popover_API), so they open without a script.

## Feeds you follow

To share the list of feeds that you follow, put it at `public/.well-known/following.opml`. It is an
[OPML 2.0 subscription list](https://opml.org/spec2.opml#subscriptionLists), the format that feed
readers export, and folders are fine. Your site serves the file as it is at
`/.well-known/following.opml`, where [FollowSpec](https://followspec.org) says to look for it, and any
other site can read it. Without the file, that address answers 404.

**The list is public.** Before you publish it, take out:

- the address of each paid or private feed, because it can contain a key that is yours alone;
- your email address, which some feed readers put in `<ownerEmail>`.

The check that runs before each publish stops a list with a key that it knows by its shape, such as
`api_key=…`. It can't know every private address, and it doesn't look for your email address here, so
look yourself too. A list of more than 64 KB is published, with a warning.

`scripts/csp.ts` writes the headers for this address into `public/_headers` at each build. Don't add
them there by hand, because the build replaces that file.

## Links to other sites

With **Keep links to other sites working** on (Website Settings, Website tab), Anglesite asks the
[Internet Archive](https://web.archive.org) to save the pages this site links to, and checks the links
each week. A link that is gone gets an entry in `saved-links.json`. The build then changes that link in
`dist/`: it opens the saved copy, and a label says so ("saved copy, March 2024"). Your own text never
changes. When the page comes back, the entry goes and the link is itself again.

- The label has the class `saved-copy`, for your stylesheet.
- A link that says what a post answers, likes or reposts (`u-in-reply-to` and the others) keeps its
  address, because webmentions need it. The saved copy is a second link after it.
- `rel="ugc"` on a link leaves it out. So does `noindex` on its page.

`scripts/outbound-links.ts` finds the links, and has the full list of what it leaves out.
`scripts/saved-links.ts` puts in the copies.
