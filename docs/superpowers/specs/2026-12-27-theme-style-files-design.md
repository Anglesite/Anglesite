# Theme style files: visual styles for each site — design

**Date:** 2026-12-27
**Status:** current

## 1. Summary

A theme was a set of colors and fonts. Now it can also have a **style file**: CSS that says how the header, the
cards, the buttons and the first screen look. The page files don't change, so an owner can change the theme at any
time and keeps each word and each page.

The theme chooser offers eight themes for any site: Cyberpunk (the default), 3D Corporate Memphis, Glassmorphism,
Formal / Technical, Structured / Conceptual, Friendly / Approachable, Playful / Expressive and Blank CSS. After them come
the styles of a time or a mood, such as Arts and Crafts or Space Age. Each one works with each starter, in light mode and
in dark mode.

## 2. The parts

| Part | In the template | In a site |
|---|---|---|
| Colors, sizes and font names | `vars` in `scripts/themes.json` | the `:root` blocks of `src/styles/global.css` |
| Style file | `looks/<theme>.css`, named by `look` in `themes.json` | `src/styles/look.css` |
| Pictures of the style file | `public/images/theme/`, named by `images` in `themes.json` | `public/images/theme/` |
| Fonts and their licenses | `public/fonts/`, named by `fonts` in `themes.json` | `public/fonts/`, with `@font-face` rules in `global.css` |

`global.css` imports `look.css` in its first line. A theme without a style file has the template's own `look.css`,
which has no rules.

`ThemeFiles` (AnglesiteCore) copies the parts. `ThemeApplier` calls it for a new site and `DesignApplyService` for a
change of theme, and `ThemeLookTests` checks that both give the same files.

## 3. Decisions

- **One style file, one place.** A change of theme replaces the whole `look.css`. An owner's own rules go in
  `global.css`, and each style file says so in its first lines.
- **Rules start with `:root:root body`.** The import must be the first line, so later rules of the same strength win.
  This start makes each rule stronger than the same one in `global.css` and in a component's scoped styles.
- **A style file has no color and no size that Design Settings can change.** It reads `var(--color-…)`,
  `var(--radius-…)` and the others. So a color from a logo, or one that the owner chooses, works in each theme.
- **The first line starts with the theme's name and a colon.** Design Settings finds the site's theme by it
  (`ThemeFiles.theme(ofSiteAt:css:in:)`), to put the theme's own colors back. A test checks that.
- **Sizes go back.** A theme with a style file sets its own page colors, corners and text sizes. When the site leaves
  it, or takes it, the values that the new theme doesn't set go back to the template's
  (`DesignApplyService.templateLightValues`). Between two themes without a style file, the owner's sizes stay, as
  before.
- **Older sites.** A site made before `look.css` gets the import line with its first theme that has a style file.
- **Theme packs.** A site from one of the five packs has other page files, so it takes the primary, the accent and
  the fonts only (`DesignApplyService.valuesForAnyPage`). The pack's page colors, corners and sizes stay, and the
  next theme replaces all that this one gave.
- **Words on a filled button.** A theme's primary can be light in dark mode. `--color-on-primary` in `global.css` is
  white or black, by the luminance of the primary, so the buttons of the integrations have 4.5:1 or more with any
  primary.
- **Fluid sizes.** `clamp(<min>, <length> + <n>vw, <max>)`, the one shape that a `DESIGN.md` can hold. The length in
  the middle also lets the text grow when a visitor zooms the text.
- **Contrast.** Text and links have 4.5:1 or more on the page and on a card, in both modes. A test reads each theme
  that has a style file.
  The template's tests also mix the color of the first screen (`--look-field`) and measure the text on it.
- **Letters.** Each font has the letters with accents of Western Europe and the curly quotes, which a test reads
  from the file. A font without them (such as Gugi) shows "Café" in two fonts.
- **Headings.** A mark before a heading is an `inline-block` in the text. A heading that is a flex box breaks apart
  when it has a link or emphasis in it.
- **Cards.** Two components make a card, and their parts come in a different order: `Card.astro` has the title and the
  text, `ItemList.astro` has the title (a link), the price and the text. A style file that sets cards in rows gives each
  part its own column.
- **Drawings.** The drawing of the blank site fits in its place by width and by height (`contain`), because a column is
  narrow in a window of 900 pixels.
- **No picture.** An owner can delete the picture of the first screen. So each rule that puts the words on it, beside it or in
  a pane starts with `.hero:has(> .hero-image)`, and the words stand alone without it.
- **Events.** A site made before December 28, 2026 keeps its own event list, whose card has two `.card-body` parts, the date
  and the place. A theme that puts the parts of a card in one row gives the second one the row below. Newer sites have one.
- **Fonts are open.** Each one has the SIL Open Font License or the Apache License, and its text ships beside the file. The
  files hold only the letters of the Latin languages. A font with a reserved name must not be changed under that name, so
  its file is whole.
- **One drawing for each style of a time.** The blank site shows it in place of the sign on the wall. It is an SVG file, or
  WebP where that is smaller, and it is Anglesite's own work.

## 4. Each theme has its own layout

A style file also places the parts of a page: where the menu is, how the first screen is built, and how sections and
cards stand. A starter owns the words, the pictures and the HTML, and a theme owns the layout. So each theme works with
each starter, and a change of theme changes the layout of a site without a change to a page file.

- **CSS only, on a wide window.** The layout is in `@media (min-width: 56.25rem)`. Below that, all is in one column. Mata Nero
  starts at `62.5rem`, because its first screen has three columns.
- **The order stays.** The order in the page file is the order for the keyboard and a screen reader. A style file can
  put a picture before the words, because nobody goes to a picture with the keyboard. It doesn't move a link or a
  button to another place in the order.
- **The owner's own layout wins.** An inline style wins over a style file, and so does a rule in `global.css` that
  starts with `:root:root:root body`.
- **Photos take the colors of the theme** with a filter. The class `true-colors` on a picture, on a section or on
  `<body>` turns that off, for example for products and for people. For the whole site, **Design Settings ▸ Match photos
  to the theme** turns it off (`PhotoColorRules`): it adds a marked block at the end of `global.css`, which a change of
  theme keeps. So a style file changes the colors of a photo only with a `filter` on the `img` and with
  `.hero-image::before` and `::after`. A test checks that.

The layouts are in the preview that the owner of the project chose from on 2026-12-27.

## 5. Names that a style file can use

The parts of each page: `.site-header`, `.site-header-inner`, `.site-header-name`, `main`, `.hero`, `.neon-sign`,
`.under-construction`, `.card-grid`, `.card`, `.card-image`, `.card-title`, `.card-body`, `.blog-posts`, `.e-content`,
`.button` and the buttons of the integrations, `.site-identity`, `.site-rights`.

The parts of the menu, in `.site-header` (`SiteMenu.astro`):

| Name | What it is |
|---|---|
| `nav` | The menu. Its list takes the layout that a style file gives to `nav`: a row, a column or a grid. |
| `.nav-item` | A link, or the title of a folder, which is a button. Write `nav a:not(.nav-folder a), nav .nav-item`: a site from before the menu had folders has links without that name, and it can still get a new theme. |
| `.nav-folder` | The open folder, a card with links. It has a plain layout in every theme, and it uses the colors of the theme's surface and text. |
| `--nav-folder-area` | Where a folder opens, a value of [`position-area`](https://developer.mozilla.org/en-US/docs/Web/CSS/position-area). The first choice is under its title. A theme with the menu at the side sets `inline-end span-block-end`. |
| `--nav-list-area` | Where the phone's list opens. The first choice is under the Menu button. |

The parts that a starter's pages add, each a direct child of `main`, with no wrapper and no inline style:

| Part | HTML |
|---|---|
| First screen | `section.hero` with `div.hero-text` (`h1`, `p`, `p.actions` with the links, the first one a `.button`), then `figure.hero-image` with the `img`. The picture is optional. |
| Section | `section.section`, with `h2` first. `data-section` names what it is (`menu`, `hours`, `area`). A style file doesn't read that name, so a starter can add any. |
| Items, events | `section.section` with `ul.card-grid` and `li.card`: `.card-title`, `.card-body`, `.card-price` |
| Two or more short texts | `div.columns` with `.card` |
| The last step | `section.call-to-action` with `h2`, `p` and `p.actions`, one on a page |

`global.css` has a plain layout for these parts. A new part that more than one theme changes gets a name here.

## 6. The chooser

The New Site window and **Website ▸ Apply a Theme…** show the same view, `ThemePicker`: a picture of each theme under a
few headings, with a search over name, description and purpose. All of it comes from `themes.json`, so a new theme needs
no Swift:

| Field | Use |
|---|---|
| `group` | The heading: `digital`, `clear`, `warm`, `century`, `nineties`, `millennium` or `moods`. A heading with no theme doesn't show. A new heading needs one case in `Theme.Group` and its name in `ThemePicker`. |
| `thumbnail`, `thumbnailDark` | Pictures of the blank site's first page, 480 by 300 pixels, in `looks/thumbnails/`. The card follows the Mac's mode. |
| `retired` | The chooser leaves the theme out. The catalog keeps it, for the sites that have it. |

- The eight older themes, which are colors and fonts only, are retired. A site that has one keeps it.
- The five packs are a choice for a new site only. They have pages of their own, and a site that exists would get only
  their colors.
- Siri and the assistant find a theme by its id, its name or one part of its name
  (`ThemeCatalog.themeForExistingSite(named:)`). They change a site that exists, so they offer no packs.
- After a search, the selected theme is always one of the results (`ThemeCatalog.selection`). With no result, nothing is
  selected, and **Create** and **Continue** are off.
