# Keep links to other sites working, with the Internet Archive — design

**Date:** 2026-12-25
**Status:** current
**Issue:** [#2807](https://github.com/Anglesite/Anglesite/issues/2807)

## 1. Summary

Pages on other sites go away. With this option on, Anglesite asks the Internet Archive to save each page
that the site links to. When such a page is gone, visitors get the saved copy, with a label that says so.

The option is one switch in Website Settings, on the Website tab: **Keep links to other sites working**.
It is off until the owner turns it on, because it sends the links' addresses to another organization,
which makes public copies.

It works for sites that Anglesite builds. An EmDash site renders its pages on request, so it needs its
own version later; the switch isn't shown there.

## 2. Decisions

The owner of the project decided these on December 25, 2026.

1. **Off at the start.** Each site has its own switch.
2. **A dead link opens the saved copy**, with a small label: "saved copy, March 2024".
3. **The Mac app checks the links**, once a week, while the site is open. The change goes in when the
   site is built.
4. **The copy is the one nearest to the date of the post**, so that it shows what the author saw.

### Why not a Cloudflare service

Cloudflare comes first for every service. Its [Always Online](https://developers.cloudflare.com/cache/how-to/always-online/)
also uses the Internet Archive, but only for the owner's own pages when their server is down. Cloudflare
has no service that keeps other people's pages. Checks from a Worker with a schedule are possible, but
they would need a second copy of the site's links, and a build that starts without the Mac.

## 3. How it works

| Step | Where | What |
| --- | --- | --- |
| List | `Resources/Template/scripts/outbound-links.ts` | After a publish, lists the built pages' links to other sites, each with the day of its earliest post. |
| Save | `LinkArchiveKeeper`, `WaybackMachine` | Asks the archive to save each new link, one each 25 seconds. A page with a copy from the last 30 days isn't saved again. |
| Check | `LinkArchiveKeeper`, `HTTPLinkCheck` | Visits each link once a week. |
| Look up | `LinkArchiveKeeper`, `WaybackMachine` | After three checks in a row that find a page gone, finds the nearest copy and writes `Source/saved-links.json`. The change publishes itself. |
| Swap | `Resources/Template/scripts/saved-links.ts` | At the end of the build, changes the links in `dist/`. |

What the app knows about each link is in `Config/link-archive.json`. Only the dead links with a copy are
in `Source/`, because a build anywhere else needs them. When the first file is lost, or the site comes from
another Mac, Anglesite takes the copies from the second.

### When a page counts as gone

- Its server says 404 or 410 to a normal request, or its name doesn't exist any more. A name that the Mac
  can't find is also looked up with Cloudflare's public resolver, because a filter on the owner's network
  can hide a site that works for everybody else.
- Three weekly checks in a row say so. A blocked visit, a slow server or a server error says nothing
  either way.
- Nothing is checked while the archive can't be reached: the Mac may be offline, and then every site
  seems to be gone.

One good check takes the copy away again.

### What the archive is asked, and how often

The archive's requests need no account: `GET https://web.archive.org/save/<address>` to save, and the
[availability API](https://archive.org/help/wayback_api.php) to find a copy. The archive publishes no
limits for this. [savepagenow](https://palewi.re/docs/savepagenow/), a tool that does the same, gives
three saves a minute. When the archive turns a request down, Anglesite waits an hour, and tries a
page that gave trouble again the next day, after the others.

If the archive starts to want an account for this, the next step is a field for the owner's own key.

### What is never sent

`outbound-links.ts` leaves out links on `noindex` pages, addresses with a password or a key in them, links
to shared files, local and private addresses, and links that visitors wrote (`rel="ugc"`). The owner can
name more sites to leave out.

### What stays the same

- The owner's text. Only `dist/` changes.
- Webmentions, feeds and microformats. A link with a class such as `u-in-reply-to` keeps its address, and
  the saved copy is a second link after it.
- Security: `saved-links.ts` accepts only addresses at `https://web.archive.org/web/`, so a wrong entry
  can't send visitors somewhere else.

The audit tells the owner about each link that uses a saved copy, so that they can put in a better one.

## 4. Later

- EmDash sites.
- The archive's own list of the owner's pages: asking it to save the site itself after a publish.
