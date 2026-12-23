/**
 * Automatic typography (#2557): curly quotes, the right dashes, ellipses, apostrophes and
 * no-break spaces, by the rules of each page's language, done by polytypo (https://polytypo.dev/).
 *
 * The fixes happen only in what the build renders. The owner's source files are never changed, so
 * a `.md` file keeps the plain quotes its owner typed and git diffs stay readable.
 *
 * This module decides *whether* and *how* an entry is typeset, and typesets plain strings such as
 * titles and descriptions (`typeset`). `remark-typography.ts` does the Markdown body, and
 * `typeset-portable-text.ts` an EmDash article's Portable Text body. The decisions themselves live
 * in `typography-settings.ts`, which doesn't import polytypo, so the template's `src/lib/` can use
 * them on a site that hasn't installed it yet (`src/lib/typeset-text.ts`, #2605); this module
 * binds them to polytypo's `transform`.
 *
 * Settings live in `anglesite.json` (docs/anglesite-json-schema.md ▸ Typography):
 *
 * ```json
 * { "typography": { "enabled": true, "rules": { "dashes": false } } }
 * ```
 *
 * On by default. Any content entry or Markdown page opts out with `typography: false` in its
 * frontmatter. A language
 * polytypo has no rules for (it never falls back to English) gets no changes at all: English
 * quotes in a Japanese page would be wrong, not just unstyled.
 */
import { transform } from "polytypo/text";
import {
  localeFor,
  resolveTypographyWith,
  typesetWith,
  typographyForWith,
  type ResolvedTypography,
  type TypographyEntryFields,
  type TypographySetting,
} from "./typography-settings";

export { TYPOGRAPHY_RULES, bundledTypography, typographyEnabled, typographyRules } from "./typography-settings";
export type { ResolvedTypography, TypographyEntryFields, TypographySetting } from "./typography-settings";

/**
 * The language tag to pass polytypo for `lang`, or `null` when polytypo has no rules for it.
 * polytypo resolves an exact match, an alias (`en` → `en-US`) or the tag with one region removed
 * (`fr-CA` → `fr`), so the tag itself is passed on; only the yes/no answer is cached.
 */
export function polytypoLocale(lang: string): string | null {
  return localeFor(transform, lang);
}

/**
 * How to typeset one entry, or `null` to leave it alone: typography is off for the site, the
 * entry opts out, or polytypo has no rules for the entry's language.
 */
export function resolveTypography(
  config: TypographySetting,
  entry: TypographyEntryFields | undefined,
  defaultLang: string,
): ResolvedTypography | null {
  return resolveTypographyWith(transform, config, entry, defaultLang);
}

/**
 * How to typeset one entry with this site's settings, or `null` to leave it alone. `typeset`
 * uses it for plain strings; `typeset-portable-text.ts` uses it for an EmDash article's body.
 */
export function typographyFor(entry?: TypographyEntryFields): ResolvedTypography | null {
  return typographyForWith(transform, entry);
}

/**
 * Typesets a plain string, such as a title or a description, for the page or entry it belongs
 * to. Pass the entry's data (or any object with its `lang` and `typography` fields) so a French
 * post on an English site gets French quotes and an opted-out entry is left alone.
 *
 * Plain text only: the result is text for Astro to escape, never HTML. Running it twice gives the
 * same result, so a string typeset upstream can safely pass through again.
 */
export function typeset<T extends string | undefined | null>(text: T, entry?: TypographyEntryFields): T {
  return typesetWith(transform, text, entry);
}
