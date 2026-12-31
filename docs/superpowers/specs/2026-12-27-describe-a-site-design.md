# Describe a site: a starter and a theme from the owner's own words

**Status:** current
**Date:** 2026-12-27

## What the owner gets

An owner says what the site is for ("piano tuner"), how it must look ("a concert hall at night"),
or adds a logo. Anglesite answers with one pick and two others. The owner always decides, and the
full lists stay one press away.

The owner decided on 2026-12-27: build it with stored data only. A live web search can come later.
This design keeps a place for it, and no code.

## How it picks

1. **The word search.** It finds the closest kinds from their names and from a hand-made word list.
   It works on each Mac, with no network, no account and no Apple Intelligence.
2. **Apple's on-device model.** It reads the owner's words, or the logo, on the Mac. It answers only
   with ids from the app's own lists, because the list is the output schema
   (`FoundationModelAssistant.choose`). It writes no code, no facts and no text for the site.
3. **The checks.** For a theme, the app changes the theme's existing color, font and shape values
   only. It corrects colors until all text has the contrast that the app requires, in light and dark.

With the assistant off, or with no Apple Intelligence, step 1 answers alone. Nothing leaves the Mac.

## The kind of site

- `Resources/Template/integrations/site-kinds/kinds.json` holds the kinds and their starters. The
  starters work owns it. A site does not get a copy.
- `words.json`, next to it, holds trades that no kind has as a name, with one to three kinds each,
  best first.
- `SiteKindCatalog` reads both and does the word search. `SiteKindFinder` adds the model: it first
  picks up to three starters, then up to three kinds from those starters and the word matches. Two
  short lists fit the model's window. One list of all the kinds and their other names would not
  leave much room.
- When the owner writes a kind's own name ("my bakery"), the model is not asked.
- The field under "What is your website for?" in New Site uses both. The word search answers while the
  owner types. When they stop, the model reads the words, and its kinds come before the others. Only
  kinds that have pages are offered to it. A card that the owner presses stays.

`SiteKindDescriptions` in the tests is a fixed list of 24 descriptions with the kinds that count as
right. The word search must keep at least 16. `SiteKindModelTests` runs the same list through Apple's
model on request, on a Mac with Apple Intelligence.

## The theme

- `Resources/Template/integrations/theme-words.json` holds words for the look of each offered theme,
  named colors, and grounds for a page. A site does not get a copy.
- The search field of the theme chooser also takes a description, in New Site and in Apply a Theme.
  `ThemeSearch` answers a name at once. A text that fits no name, or that names a color, goes to
  `ThemeFinder` when the owner stops typing. The suggested themes come above the others, each with
  its new colors, and the pick is selected. An empty field shows all themes as they are.
- When the words name only colors ("make it navy and gold"), the theme that the owner had stays, and
  the model is not asked. With no theme chosen, the first three themes come in these colors.
- A theme that the owner presses stays. An answer that comes later is dropped.
- `Theme.recolored(_:)` changes colors only, and makes each one darker or lighter until it is easy
  to read on every ground that a style file makes. `ThemeRecoloringTests` checks this for each
  offered theme in light and in dark.

`ThemeDescriptions` in the tests is a fixed list of 16 descriptions. The word search must find at
least 12.

## The logo

- "Match a Logo…" in the theme chooser takes a picture file. The owner can also drop it there. The
  app keeps a copy in the temporary folder only, and the logo does not go into the site.
- `LogoLook` measures the logo on the Mac with no model: its colors, round or straight forms, thin or
  heavy lines. `theme-words.json` says which forms go with each theme.
- The measured forms suggest only the themes for any site. A style of one decade or mood comes from
  the owner's words or from the model.
- The suggested themes come first, and all the other themes come in the logo's colors too. A
  description next to a logo chooses the theme, and the logo gives the colors. Words that name only
  colors change the colors.
- Where Apple Intelligence is on, the model looks at the logo. It first says whether the logo belongs
  to a well-known brand. Then the app suggests nothing from it. The model can be wrong.

## The steps

1. The word list, the picker and the test list. No new window.
2. "What is your site for?" in New Site.
3. "Describe a theme" in New Site and in Apply a Theme.
4. A theme from a logo and its colors, in the same chooser.
5. Siri and the chat use the same code. "Make it look like an old library in green" in the chat shows
   the theme on a card first, and Siri asks before it changes the site. Words that name only colors
   change only the site's colors, and its fonts, corners and style file stay. The "Start a New Site" action in Shortcuts opens New Site with the owner's
   words in the search field, and only Create makes the site.

## Not now

A live web search. If it comes, Cloudflare's Web Search API is first, as
[Cloudflare first](../../specs/2026-12-22-cloudflare-first-providers-decision.md) asks. The owner
sees the search words and the price before anything goes out. The results may only choose pages from
a fixed list, because a web page is not a source of instructions or facts for the owner's site.
