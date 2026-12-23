/**
 * The half of automatic typography (#2557) that doesn't need polytypo: the `anglesite.json`
 * switches, the per-entry language and `typography: false` opt-out, and typesetting with a
 * `transform` function the caller supplies. `typography.ts` supplies polytypo's own, imported
 * statically, and re-exports everything here under the names its callers already use.
 *
 * Kept free of any value import of polytypo (#2605) because every app-owned file syncs into an
 * existing site before that site has installed polytypo. A module the template's `src/lib/`
 * imports must still build there: `src/lib/typeset-text.ts` imports this one, and loads
 * polytypo only while the build runs, falling back to the text as written when it's missing.
 */
import { existsSync } from "node:fs";
import { resolve } from "node:path";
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

/**
 * The part of polytypo's `transform` from `polytypo/text` this module calls. It throws an error
 * whose `code` is `POLYTYPO_UNKNOWN_LOCALE` for a language it has no rules for.
 */
export type TextTransform = (input: string, options: ResolvedTypography) => string;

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

/** One answer cache per `transform`, so the real polytypo and a stand-in never share answers. */
const localeCaches = new WeakMap<TextTransform, Map<string, string | null>>();

/**
 * The language tag to pass `transform` for `lang`, or `null` when it has no rules for it.
 * polytypo resolves an exact match, an alias (`en` → `en-US`) or the tag with one region removed
 * (`fr-CA` → `fr`), so the tag itself is passed on; only the yes/no answer is cached.
 */
export function localeFor(transform: TextTransform, lang: string): string | null {
  const tag = lang.trim();
  if (tag === "") return null;
  let cache = localeCaches.get(transform);
  if (cache === undefined) {
    cache = new Map();
    localeCaches.set(transform, cache);
  }
  const cached = cache.get(tag);
  if (cached !== undefined) return cached;
  let result: string | null;
  try {
    transform("", { locale: tag, rules: {} });
    result = tag;
  } catch (err) {
    if ((err as { code?: string }).code !== "POLYTYPO_UNKNOWN_LOCALE") throw err;
    result = null;
  }
  cache.set(tag, result);
  return result;
}

/**
 * How to typeset one entry, or `null` to leave it alone: typography is off for the site, the
 * entry opts out, or `transform` has no rules for the entry's language.
 */
export function resolveTypographyWith(
  transform: TextTransform,
  config: TypographySetting,
  entry: TypographyEntryFields | undefined,
  defaultLang: string,
): ResolvedTypography | null {
  if (!typographyEnabled(config)) return null;
  if (entry?.typography === false) return null;
  const lang = typeof entry?.lang === "string" && entry.lang.trim() !== "" ? entry.lang : defaultLang;
  const locale = localeFor(transform, lang);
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

/** How to typeset one entry with this site's settings and `transform`, or `null` to leave it alone. */
export function typographyForWith(
  transform: TextTransform,
  entry?: TypographyEntryFields,
): ResolvedTypography | null {
  const settings = currentSiteSettings();
  return resolveTypographyWith(transform, settings.config, entry, settings.lang);
}

/**
 * Typesets a plain string, such as a title or a description, with `transform`, for the page or
 * entry it belongs to. See `typeset` in `typography.ts`, which passes polytypo's own.
 */
export function typesetWith<T extends string | undefined | null>(
  transform: TextTransform,
  text: T,
  entry?: TypographyEntryFields,
): T {
  if (typeof text !== "string" || text === "") return text;
  const resolved = typographyForWith(transform, entry);
  if (resolved === null) return text;
  return transform(text, resolved) as T;
}
