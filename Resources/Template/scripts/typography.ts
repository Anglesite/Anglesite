/**
 * Automatic typography (#2557): curly quotes, the right dashes, ellipses, apostrophes and
 * no-break spaces, by the rules of each page's language, done by polytypo (https://polytypo.dev/).
 *
 * The fixes happen only in what the build renders. The owner's source files are never changed, so
 * a `.md` file keeps the plain quotes its owner typed and git diffs stay readable.
 *
 * This module decides *whether* and *how* an entry is typeset, and typesets plain strings such as
 * titles and descriptions (`typeset`). `remark-typography.ts` does the Markdown body, and
 * `typeset-portable-text.ts` an EmDash article's Portable Text body.
 *
 * Settings live in `anglesite.json` (docs/anglesite-json-schema.md ▸ Typography):
 *
 * ```json
 * { "typography": { "enabled": true, "rules": { "dashes": false } } }
 * ```
 *
 * On by default. A blog post or a Markdown page opts out with `typography: false` in its
 * frontmatter (the registry-backed collections have no such field yet). A language
 * polytypo has no rules for (it never falls back to English) gets no changes at all: English
 * quotes in a Japanese page would be wrong, not just unstyled.
 */
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import { transform } from "polytypo/text";
import type { RuleId } from "polytypo";
import { readAnglesiteConfig, type AnglesiteTypographyConfig } from "./anglesite-config";
import { siteLang } from "./config";

/** Every rule polytypo 1.33 knows. A name outside this list makes polytypo throw, so it is dropped. */
export const TYPOGRAPHY_RULES: readonly RuleId[] = [
  "spaces",
  "ellipsis",
  "dashes",
  "ranges",
  "hyphen",
  "quotes",
  "quote-punctuation",
  "apostrophe",
  "symbols",
  "nbsp",
];

const KNOWN_RULES = new Set<string>(TYPOGRAPHY_RULES);

/** The per-entry fields that change typesetting: its language and its opt-out. */
export interface TypographyEntryFields {
  lang?: unknown;
  typography?: unknown;
}

/** What polytypo is called with for one entry. */
export interface ResolvedTypography {
  locale: string;
  rules: Partial<Record<RuleId, boolean>>;
}

/** `anglesite.json`'s `typography` value as written: an object, or the shorthand `true`/`false`. */
export type TypographySetting = AnglesiteTypographyConfig | boolean | undefined;

/** The settings object, or `undefined` for the boolean shorthand or a malformed value. */
function settingsObject(config: TypographySetting): AnglesiteTypographyConfig | undefined {
  return typeof config === "object" && config !== null && !Array.isArray(config) ? config : undefined;
}

/** Whether the site has typography on. Missing settings mean on; `false` (or `enabled: false`) means off. */
export function typographyEnabled(config: TypographySetting): boolean {
  if (config === false) return false;
  return settingsObject(config)?.enabled !== false;
}

/**
 * The rule switches from `anglesite.json`, keeping only known rule names with a boolean value.
 * Anything else is ignored (with a warning), because polytypo throws on an unknown rule and a
 * hand-edit typo must never fail a build.
 */
export function typographyRules(
  config: TypographySetting,
  warn: (message: string) => void = console.warn,
): Partial<Record<RuleId, boolean>> {
  const rules: Partial<Record<RuleId, boolean>> = {};
  const raw: unknown = settingsObject(config)?.rules;
  if (raw === undefined) return rules;
  if (typeof raw !== "object" || raw === null || Array.isArray(raw)) {
    warn('[typography] anglesite.json\'s "typography.rules" must be an object; ignoring it.');
    return rules;
  }
  for (const [name, value] of Object.entries(raw)) {
    if (!KNOWN_RULES.has(name)) {
      warn(`[typography] anglesite.json names an unknown typography rule "${name}"; ignoring it.`);
      continue;
    }
    if (typeof value !== "boolean") {
      warn(`[typography] anglesite.json's typography rule "${name}" must be true or false; ignoring it.`);
      continue;
    }
    rules[name as RuleId] = value;
  }
  return rules;
}

const localeCache = new Map<string, string | null>();

/**
 * The language tag to pass polytypo for `lang`, or `null` when polytypo has no rules for it.
 * polytypo resolves an exact match, an alias (`en` → `en-US`) or the tag with one region removed
 * (`fr-CA` → `fr`), so the tag itself is passed on; only the yes/no answer is cached.
 */
export function polytypoLocale(lang: string): string | null {
  const tag = lang.trim();
  if (tag === "") return null;
  const cached = localeCache.get(tag);
  if (cached !== undefined) return cached;
  let result: string | null;
  try {
    transform("", { locale: tag });
    result = tag;
  } catch (err) {
    if ((err as { code?: string }).code !== "POLYTYPO_UNKNOWN_LOCALE") throw err;
    result = null;
  }
  localeCache.set(tag, result);
  return result;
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
  if (!typographyEnabled(config)) return null;
  if (entry?.typography === false) return null;
  const lang = typeof entry?.lang === "string" && entry.lang.trim() !== "" ? entry.lang : defaultLang;
  const locale = polytypoLocale(lang);
  if (locale === null) return null;
  return { locale, rules: cachedRules(config) };
}

const rulesCache = new WeakMap<AnglesiteTypographyConfig, Partial<Record<RuleId, boolean>>>();

/** `typographyRules` once per settings object, so a bad rule name warns once, not once per page. */
function cachedRules(config: TypographySetting): Partial<Record<RuleId, boolean>> {
  const settings = settingsObject(config);
  if (settings === undefined) return {};
  let rules = rulesCache.get(settings);
  if (rules === undefined) {
    rules = typographyRules(settings);
    rulesCache.set(settings, rules);
  }
  return rules;
}

interface SiteSettings {
  cwd: string;
  config: TypographySetting;
  lang: string;
}

let siteSettings: SiteSettings | undefined;

/**
 * `anglesite.json`'s `typography` value as JSON text, as it was when the server bundle was built,
 * for pages that render on request in a Worker, which has no site files to read (an EmDash
 * site's articles). An EmDash site's Astro config defines it, like `__ANGLESITE_SITE_CONFIG__`
 * in `config.ts`; anywhere else it is undefined and `anglesite.json` is read instead.
 */
declare const __ANGLESITE_TYPOGRAPHY__: string | undefined;

/** The bundled `typography` value, or `undefined` when there is none or it isn't JSON. */
export function bundledTypography(text: string | undefined): TypographySetting {
  if (text === undefined) return undefined;
  try {
    return JSON.parse(text) as TypographySetting;
  } catch {
    return undefined;
  }
}

/** The site's `typography` setting: `anglesite.json` when the site has one here, else the bundled copy. */
function readTypographySetting(cwd: string): TypographySetting {
  if (existsSync(resolve(cwd, "anglesite.json"))) return readAnglesiteConfig(cwd).typography;
  return bundledTypography(typeof __ANGLESITE_TYPOGRAPHY__ === "string" ? __ANGLESITE_TYPOGRAPHY__ : undefined);
}

/** This build's typography settings and site language, read once per site root. */
function currentSiteSettings(): SiteSettings {
  const cwd = process.cwd();
  if (siteSettings === undefined || siteSettings.cwd !== cwd) {
    siteSettings = { cwd, config: readTypographySetting(cwd), lang: siteLang() };
  }
  return siteSettings;
}

/**
 * How to typeset one entry with this site's settings, or `null` to leave it alone. `typeset`
 * uses it for plain strings; `typeset-portable-text.ts` uses it for an EmDash article's body.
 */
export function typographyFor(entry?: TypographyEntryFields): ResolvedTypography | null {
  const settings = currentSiteSettings();
  return resolveTypography(settings.config, entry, settings.lang);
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
  if (typeof text !== "string" || text === "") return text;
  const resolved = typographyFor(entry);
  if (resolved === null) return text;
  return transform(text, { locale: resolved.locale, rules: resolved.rules }) as T;
}
