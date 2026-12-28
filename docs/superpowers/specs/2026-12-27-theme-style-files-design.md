# Theme style files: eight visual styles for each site — design

**Date:** 2026-12-27
**Status:** current

## 1. Summary

A theme was a set of colors and fonts. Now it can also have a **style file**: CSS that says how the header, the
cards, the buttons and the first screen look. The page files don't change, so an owner can change the theme at any
time and keeps each word and each page.

The theme chooser will offer eight themes: Cyberpunk (the default), 3D Corporate Memphis, Glassmorphism,
Formal / Technical, Structured / Conceptual, Friendly / Approachable, Playful / Expressive and Blank CSS. Each one
works with each starter, in light mode and in dark mode.

## 2. The parts

| Part | In the template | In a site |
|---|---|---|
| Colors, sizes and font names | `vars` in `scripts/themes.json` | the `:root` blocks of `src/styles/global.css` |
| Style file | `looks/<theme>.css`, named by `look` in `themes.json` | `src/styles/look.css` |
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
- **Fonts are open.** Each one has the SIL Open Font License, and its text ships beside the file.

## 4. Names that a style file can use

`.site-header`, `.site-header-inner`, `.site-header-name`, `main`, `.hero`, `.neon-sign`, `.under-construction`,
`.card-grid`, `.card`, `.card-image`, `.card-title`, `.card-body`, `.blog-posts`, `.e-content`, `.button` and the
buttons of the integrations, `.site-identity`, `.site-rights`. A new page part that more than one theme changes gets
a name here.
