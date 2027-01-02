# Website Import — Capture and Move Design

**Date:** 2026-12-31
**Status:** draft
**Issue:** [#1615](https://github.com/Anglesite/Anglesite/issues/1615) — File ▸ Import from URL
**Extends:** [Website Import — Transform Stage Design](2026-08-21-website-import-transform-design.md),
which covers the capture stage only up to its output contract.

This design covers what comes before and after the transform stage: how the app gets the content
of a website that runs somewhere else, and how its owner moves the address to the new site.

The owner of the project approved the first nine pull requests in the plan at the end of this
document. The others, and the open decisions that they need, are proposals.

## What exists

- The transform stage is on `main`: the source ladder, the classifier, the emitter, redirects,
  the menu and the import report (`Sources/AnglesiteCore/SiteImport/`).
- **File ▸ Import Website…** finds the host from the address. It shows the steps for the export file,
  and asks about pages that are switched off on Squarespace. For a host that allows an automatic copy,
  it copies the pages from the address. Before the site is made, it shows what comes and what stays
  behind (`ImportOutline`), and the owner chooses a theme.
- The page finder (`PageFinder`, `PageList`, `RobotsRules`) goes through a live website, and the page
  copier (`PageCopier`, `OffscreenPageReader`, `JS/import-engine`) saves the content of each page.
  `CopiedSite` makes the items, the name, the menu, the colors and the forms of it. Nothing uses the
  colors yet.
- A copied site has the address of the old website in its settings, and `WebsiteProof` refuses each
  publish before the owner shows that the website is theirs.

## Decisions

1. **The outcome from August stays: content moves, the look changes.** The app does not copy the
   layout or the code of the old site.
2. **Three ways in, one result.** An export file, an automatic copy, or page by page. Each makes
   an `ImportSnapshot`, and the transform stage does not know which one ran.
3. **The host decides the way in, not the owner.** The app detects the host from the home page and
   shows the steps for it. The owner never picks between technical methods.
4. **The app follows the rules of the host.** Where the terms of a host forbid automatic reading,
   the app does not do it, and it does not offer a way around a check for robots.
5. **The capture runs on the owner's Mac.** It uses an offscreen `WKWebView` with a data store that
   isn't persistent: no cookies and no sign-in. A cloud crawler would need an account that a new
   owner does not have yet.
6. **Nothing is lost in silence.** The summary and the import report name each thing that stayed
   behind, was made smaller, or was left out by a limit.
7. **What the host hides stays hidden.** An item with a password, a draft or a page that the owner
   switched off never becomes public through an import.

## Hosts

This is a reading of the public terms and help pages on December 31, 2026. It is not legal advice,
and the pages can change. Check them again before a pull request that depends on a row.

| Host | What the owner can take out | Automatic reading | Way in |
|---|---|---|---|
| WordPress.com | [One WXR file](https://wordpress.com/support/export/): posts, pages, comments, tags. Pictures are links. | [Terms](https://wordpress.com/tos/) limit only heavy load | Automatic or file |
| WordPress elsewhere | The same file, and the [REST API](https://developer.wordpress.org/rest-api/reference/posts/) | Depends on the company that hosts it | Automatic or file |
| Squarespace | [One WXR file](https://support.squarespace.com/hc/en-us/articles/206566687-Exporting-your-site): layout pages and one blog. Not shops, events, portfolios, video or other blogs. | The [use policy](https://www.squarespace.com/acceptable-use-policy/) names scraping and crawling | File, then page by page |
| Wix | No blog export. CSV of [products](https://support.wix.com/en/article/wix-stores-exporting-your-product-list) and [contacts](https://support.wix.com/en/article/exporting-your-contacts). | [Section 2.3](https://www.wix.com/about/terms-of-use) names scraping and crawling | Page by page |
| GoDaddy builder | No export found | [Section 8.1](https://www.godaddy.com/legal/agreements/website-services-agreement) | Page by page |
| Webflow | [Page code](https://help.webflow.com/hc/en-us/articles/33961386739347-How-do-I-export-my-Webflow-site-code) on paid Workspace plans, lists as CSV | The [use policy](https://webflow.com/legal/aup) names page scraping | Page by page |
| Shopify | [Products, customers, orders](https://help.shopify.com/en/manual/shopify-admin/duplicate-store) as CSV | [Section 1](https://www.shopify.com/legal/terms) names robots and scrapers | Page by page |
| Blogger | [One file](https://support.google.com/blogger/answer/41387?hl=en) | Allowed where `robots.txt` allows it ([terms](https://policies.google.com/terms?hl=en-US)) | Automatic or file |
| Ghost, Substack | A zip from [Ghost](https://ghost.org/help/exports/) or [Substack](https://support.substack.com/hc/en-us/articles/360037466012-How-do-I-export-my-posts) | Terms not read yet | Page by page until read |
| Any other server | Different for each | The app obeys `robots.txt` | Automatic |

Squarespace also serves [page data as JSON](https://developers.squarespace.com/view-json-data), but
says not to use it in place of its APIs. This design does not use it.

### What is special in a Squarespace file

- It is WXR, but it isn't a WordPress site: the owner selects one blog page for each export, so an
  owner with two blogs has two files. An import takes more than one file.
- A page that the owner switched off is in the file with the status `publish`. The public site map
  leaves it out. The app compares the two lists and asks the owner about the difference.
- Closed sections (accordions) keep their question in a `<button>`.
- Squarespace lets an owner keep a list of redirects (URL mappings). The app reads that list.

### What is special in a WordPress file

- `<dc:creator>` is a sign-in name and can be an email address. The app never writes it. It uses
  the display name from `<wp:author>`, and only if that isn't the sign-in name or an address.
- The main picture of a post is a reference (`_thumbnail_id`) to an attachment item.

## What comes over

| Part | Rule |
|---|---|
| Pages | Words and pictures, with the text of closed sections |
| Home page | Its words and pictures go into the new home page |
| Blog posts | With tags, writer and main picture |
| Pictures | A picture over the size limit is made smaller, not refused. Descriptions stay. |
| PDF files | Up to 25 MB each, the [limit for one static asset](https://developers.cloudflare.com/workers/platform/limits/) |
| Old links | Keep the old path where possible. If not, one pattern rule for a collection: Cloudflare accepts [2,000 static and 100 dynamic redirects](https://developers.cloudflare.com/workers/static-assets/redirects/). |
| Forms | The app lists the fields and offers its own form |
| Shop, members, comments | Stay behind. The app reminds the owner to save them. |
| Events, video | Text and links |

An export file can hold comments and addresses of visitors. The app reads the file and keeps no
copy.

## Automatic copy

- **Discovery:** site map, then feeds, menu and links on the same domain. Calendars and filter
  links that never end are left out. An address in the site map always counts as a page. The list
  keeps the reason for each address that it leaves out.
- **Manners:** one page at a time, one second between pages, its own user agent name, `robots.txt`
  ([RFC 9309](https://datatracker.ietf.org/doc/html/rfc9309)), and `Retry-After`. The app also obeys
  `Crawl-delay`, up to 30 seconds.
- **Checks for robots:** the app stops and offers the file or page by page.
- **Hosts:** the finder refuses each host that the table above doesn't name as automatic.
- **Limits:** ask after 500 pages, stop at 5,000 pages, 25 MB for a file, 2 GB in total.
- **Safety:** refuse private, loopback and link-local addresses. Check the resolved address, and
  check again after each redirect. The connection looks the name up again, so a name that changes
  between the two is not covered, as in the template's `net-guard.ts`.
- **The text of a page:** the part that the page marks as its main one, and only without such a mark
  the part that Readability finds. Closed sections stay. Hidden text stays too, if the page doesn't
  show the same text. Lists of posts stay behind, because the new site makes its own.
- **The pages on disk:** one file for each page and a list, so that a copy goes on after a pause or a
  restart. Each website has a folder in Application Support (`WebsiteCopyStore`). The app deletes
  it after a week without a new page. It stays after the site is made, so that an owner can try again
  when some pictures didn't come.
- **The window:** WordPress shows the steps for its file first, because the file has more than the
  pages show, and the copy is there for an owner who can't get the file. Blogger and other servers
  start with the copy. The copy needs a tick from the owner, shows how many pages are here, and can
  pause. It asks the owner after 500 pages, and when the website wants a longer pause, checks for a
  person or stops to answer. The owner can also make the site from the pages that are here, and the
  summary names the number of the others.

## Proof before the first publish

A copy is private on the Mac, so a tick ("This is my website, or I have the permission of its owner")
is enough to start, and the owner can look at the copy and change it. The first publish needs a proof:

1. The domain of the old website is active in the owner's Cloudflare account. The app looks there by
   itself first, so most owners who move their domain see no question.
2. A code is in the title of the old home page, or in one of its `meta` elements. The rest of the page
   doesn't count, because a visitor can write there, for example in a comment.

`DeployCommand` and `PublishSequence` refuse a copy without the proof before they build, upload or make
anything in Cloudflare. That covers Publish Site, automatic publishing, Siri and Shortcuts, a shared
draft and an earlier version. Publish Site asks the question on a sheet (`WebsiteProofSheetView`) and
goes on after the proof. A backup to GitHub goes to a private repository, so it needs no proof.

Two things are left out. The host could confirm the owner with a sign-in of its own, which needs an
agreement with each host. And a site that came from an export file needs no proof, because only a
person who can sign in to the old website gets that file. An export file is not a proof for a copy.

`.site-config` also names the old website (`COPIED_FROM`), so a copy that is exported and imported again
still needs the proof. The proof isn't in the export, so the question comes again there. Nothing here
stops a person who edits these files by hand: the app asks for a proof, and it isn't a lock.

A command that starts shared editing doesn't exist yet. It has to ask for the proof too, because such a
site is published from its shared copy and not by `DeployCommand`.

## Move the address (proposal)

1. Add the domain to Cloudflare. Compare the website and email records with the old ones, because
   the scan [can miss records](https://developers.cloudflare.com/fundamentals/manage-domains/add-site/).
2. Change the name servers. The old website and the email continue to work. This is also the proof.
3. Publish at a test address that search engines are told to ignore.
4. Point the domain at the new site. One step takes it back.
5. Test from outside: each old link, and pictures that still load from the old host.
6. Wait. Google says to close the old host only
   [when its traffic is zero](https://developers.google.com/search/docs/crawling-indexing/site-move-no-url-changes).
   The app can't see that, so it waits 14 days.
7. Save what stays behind, then cancel the old plan. A domain that was bought at the old host must
   not be canceled with it.

## Delivery

| PR | Result | Agreed |
|---|---|---|
| 1. Documents | This design, and a correction in the build plan | Yes |
| 2. Complete posts | Tags, writers, main pictures, home page, more than one file | Yes |
| 3. Files and large pictures | PDF files; large pictures are made smaller | Yes |
| 4. Old links | Old paths, pattern rules, the redirect list from Squarespace | Yes |
| 5. Import Website window | Address, host, steps for its file, question about switched-off pages | Yes |
| 6. Page finder | Site map, links, `robots.txt`, limits, pause and continue | Yes |
| 7. Page copier | JavaScript pages, menu, colors, form fields | Yes |
| 8. Summary before the build | What comes, what stays, and a look | Yes |
| 9. Proof, then automatic copy | Any open host | Yes |
| 10. WordPress and Blogger direct | All posts, not only the newest | No |
| 11. Page by page | Hosts that forbid automatic reading | No |
| 12. Leave the old host | The checklist, and the date when it is safe to cancel | No |

## Open decisions

- Page by page, or nothing, for hosts that forbid automatic reading (before PR 11).
