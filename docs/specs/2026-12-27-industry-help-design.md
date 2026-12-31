# Help for each industry

**Date:** 2026-12-27
**Status:** current
**Issue:** — (owner decision)

The owner asked: "wherever possible the help files should be industry specific". A bakery, a plumber
and a school have different first tasks, and different examples help them. This record says how the
Help Book does that for the 183 kinds of the site starters, and why nobody writes 183 books.

## Decision

- **One help book.** It stays the classic Apple Help Book of the
  [first design](2026-05-28-apple-help-design.md), with one more page for each industry. The app opens
  the page of a site's kind with
  [`openHelpAnchor(_:inBook:)`](https://developer.apple.com/documentation/appkit/nshelpmanager/openhelpanchor(_:inbook:)).
- **Rejected: a help window in the app.** Each example on each page could follow the industry, but the
  app would need its own window, history and
  [search](https://developer.apple.com/documentation/appkit/nsuserinterfaceitemsearching). The data
  is the same, so this can come later.
- **General pages stay general.** An example for one industry is only on that industry's page.

## Data

The industries are the kinds of site in `Resources/Template/integrations/site-kinds/kinds.json`, and that list
has their ids, names and starters. The help text for them is in the book:
`Resources/Anglesite.help/Contents/Resources/en.lproj/data/` has three files. They ship in the book, so
the chat and Siri can read the same text later. A translation is a second `.lproj` with its own data.

| File | What it holds |
|---|---|
| `help-tasks.json` | The steps of each task, written once. `**bold**` is the name of a control in the app. |
| `help-groups.json` | The help of each of the 17 starters: its words, its tasks in order, an example for each task, and an official source for a rule. |
| `help-industries.json` | For each kind: its plural, and what it changes in its starter's help. |

`scripts/build-industry-help.py` makes the pages at build time. They are gitignored, like the search index.

## Add an industry

Add the kind to `kinds.json`, and its `plural` to `help-industries.json`. Its page then has the help of its starter.
Then read the page. Where the text of the starter does not fit, change it with these keys:

| Key | What it does |
|---|---|
| `customers`, `goods`, `lead`, `tasks`, `ask` | Its own value in place of the starter's. |
| `replace` | Its own version of one task, by the task's id. `null` takes the task away. |
| `check` | Its own link to a rule. `null` takes the starter's link away, for example from home inspectors, who have no rule of the Department of Real Estate. |
| `like` | The id of another kind. This kind starts with the help of that kind and not with the help of the starter. |

The check stops at an unknown key, at a `replace` for a task that is not there one time, and at a key that has no
effect on the page. No check can say if the text fits, so a person must read the page.

## Search

Industry pages have the ROBOTS value `ANCHORS`. Apple's guide says that such a page is
[indexed for its anchors only](https://developer.apple.com/library/archive/documentation/Carbon/Conceptual/ProvidingUserAssitAppleHelp/authoring_help/authoring_help_book.html),
so a search for "prices" finds the general task page one time and not 183 times. A search for "plumber" finds
the page Help by industry.

## Open the page from the app

**Help ▸ Help for This Website** opens the page for the site in the front window, at the anchor `industry-<id>`.
The id comes from `SITE_KIND` in the site's `.site-config`, which a starter writes.

A blank site and an older site have no kind. The command then asks "What is your website for?", saves the answer
as `SITE_KIND`, opens the page, and does not ask again. Nothing asks before the owner chooses the command.
**Show General Help** opens the book and saves nothing. **Help ▸ Kind of Website…** changes the answer later.
The logic is in `SiteKindPickerModel` (AnglesiteCore). An id that this version of the app does not know counts as
no kind.

## The same text in the chat and Siri

The build script writes one more file for each kind, `topics/<id>.json`: its tasks as plain text, and then the
general tasks that are not on its page. `topics/general.json` is for a site with no kind. The files are gitignored,
like the pages. `SiteHelpTopics` (AnglesiteCore) reads them and finds the task that fits a question by its words. This
needs no network and no Apple Intelligence.

The search compares words, so it can be wrong, and an owner follows wrong steps. It gives no answer when it isn't
sure: common words don't count, "page" counts only in a phrase such as "add page", and "delete" or "font" says that
the help has no steps. `SiteHelpTopicsBookTests` asks 37 questions of the files of all kinds.

- **Chat:** the tool `appHelp` answers "How do I show my prices?" with the steps and the example. The chat's
  instructions also say what kind of site it is.
- **Siri and Shortcuts:** the action **Get Help with a Site**, on the Mac only, because the app for iPhone
  and iPad has no help book. It has no phrase of its own, because Apple allows ten
  and all are in use.
- **Writing help:** `SiteBusinessType` uses the kind's name when a site has no `BUSINESS_TYPE`. No code writes that key
  today, so the prompts named no business before.

An assistant from another company (Settings) does not get the tool. It gets no tools of the app today.

## What keeps the help true

`scripts/test-build-industry-help.py` runs in CI's Help Book lane. It fails when:

- a kind has no plural or no page, or its words, tasks or examples are not complete,
- a kind has a key that does not change its page,
- a step, or a menu path on a general page, names a command that the Mac app's code does not have,
- a link to a rule goes to a host that is not on the list of official sources,
- a sentence has more than 25 words, or a dash.

It can't see that a command moved to a different menu. The text describes only features that are on main: hours and
address, and a phone number on a page, come when the starters ship them. A page never states a rule of law, tax,
health or licensing. It names the subject, links to the official source, and says that the owner must check.
Example prices read "your price".

## Next

Samples in New Page and New Collection.
