/**
 * Which pages are the same page in different languages (#2947): `src/data/translations.json`, which
 * the Anglesite app writes when the owner connects two pages, and which can be edited by hand.
 *
 *     { "groups": [ [
 *       { "path": "/about/", "file": "src/pages/about.astro" },
 *       { "path": "/es/acerca-de/", "file": "src/pages/es/acerca-de.astro", "lang": "es" }
 *     ] ] }
 *
 * One list for a group, and not a list in each page, because search engines ignore the links unless
 * every page of the group has the same ones, itself included:
 * https://developers.google.com/search/docs/specialty/international/localized-versions
 *
 * The page's own language wins over `lang` here, which is for a page that can't state one: the app
 * doesn't rewrite the code of an `.astro` page. Everything is read from the site's files, at build
 * time and in the preview, so a page that was deleted or is a draft is never linked.
 */
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { siteLang } from "../../scripts/config.ts";
import { readRobotsConfig } from "./robots-config.ts";

export const TRANSLATIONS_FILE = "src/data/translations.json";

/** One page of a group, as the file has it. */
export interface TranslationEntry {
  /** The page's address, with a slash at each end. */
  path: string;
  /** The page's file in the site. Without it, the page counts as published. */
  file?: string;
  /** The page's language, for a page that doesn't state its own. */
  lang?: string;
}

/** A link that visitors see. */
export interface LanguageLink {
  path: string;
  lang: string;
  /** The language's name in that language, such as Español. */
  label: string;
  current: boolean;
}

/** A link for search engines. */
export interface AlternateLink {
  hreflang: string;
  path: string;
}

export interface PageTranslations {
  /** This page's language, from its own file or from the group. */
  lang?: string;
  /** Every public page of the group, this one included; empty when there is no other. */
  links: LanguageLink[];
  /** The same pages less those hidden from search results, and `x-default`. */
  alternates: AlternateLink[];
}

export interface TranslationOptions {
  root?: string;
  siteLang?: string;
  /** Also link to drafts, as the preview does. */
  drafts?: boolean;
}

const LANGUAGE_TAG = /^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$/;

/** The groups in the file. A missing or broken file has none, and an entry with no path is left out. */
export function readTranslationGroups(root: string = process.cwd()): TranslationEntry[][] {
  const file = join(root, TRANSLATIONS_FILE);
  if (!existsSync(file)) return [];
  try {
    const groups: unknown = JSON.parse(readFileSync(file, "utf-8"))?.groups;
    if (!Array.isArray(groups)) return [];
    return groups.filter(Array.isArray).map((group) =>
      group.filter((entry): entry is TranslationEntry => typeof entry?.path === "string"),
    );
  } catch {
    return [];
  }
}

/** One form for an address: decoded, with a slash at each end. */
function normalizedPath(path: string): string {
  let decoded = path;
  try {
    decoded = decodeURI(path);
  } catch {
    // Not an encoded address: compare it as written.
  }
  return `/${decoded.replace(/^\/+|\/+$/g, "")}/`.replace("//", "/");
}

/** What a page's own file says: its language, and whether it is a draft. */
export function statedInFile(text: string, file: string): { lang?: string; draft: boolean } {
  if (file.endsWith(".astro")) {
    const layout = /<BaseLayout\b(?:[^>"']|"[^"]*"|'[^']*')*?\slang=(?:"([^"]*)"|'([^']*)'|\{\s*["']([^"']*)["']\s*\})/.exec(text);
    return { lang: (layout?.[1] ?? layout?.[2] ?? layout?.[3])?.trim() || undefined, draft: false };
  }
  const frontmatter = /^(?:\uFEFF?|\s*\n)---[ \t]*\r?\n([\s\S]*?)\r?\n---/.exec(text)?.[1] ?? "";
  const field = (name: string) => {
    const value = new RegExp(`^${name}[ \\t]*:[ \\t]*(.*)$`, "m").exec(frontmatter)?.[1].trim() ?? "";
    return /^(["'])(.*)\1/.exec(value)?.[2] ?? value.replace(/(^|[ \t]+)#.*$/, "");
  };
  return { lang: field("lang").trim() || undefined, draft: /^true$/i.test(field("draft").trim()) };
}

/** The group's pages that this build has, each with its language. Of two pages in one language, only
 * the first counts, so that every page of the group gets the same list. */
function publishedPages(group: TranslationEntry[], root: string, site: string, drafts: boolean) {
  const pages: { path: string; lang: string }[] = [];
  for (const { path, file, lang } of group) {
    let stated: ReturnType<typeof statedInFile> = { draft: false };
    if (file) {
      const url = join(root, file);
      if (!existsSync(url)) continue;
      stated = statedInFile(readFileSync(url, "utf-8"), file);
      if (stated.draft && !drafts) continue;
    }
    const language = stated.lang || lang || site;
    if (!LANGUAGE_TAG.test(language) || pages.some((page) => sameTag(page.lang, language))) continue;
    pages.push({ path: normalizedPath(path), lang: language });
  }
  return pages;
}

const sameTag = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();
const primary = (tag: string) => tag.split("-")[0].toLowerCase();

/** What the page at `pathname` links to. */
export function pageTranslations(pathname: string, options: TranslationOptions = {}): PageTranslations {
  const none: PageTranslations = { links: [], alternates: [] };
  const root = options.root ?? process.cwd();
  const here = normalizedPath(pathname);
  const isHere = (page: { path: string }) => normalizedPath(page.path) === here;
  const group = readTranslationGroups(root).find((pages) => pages.some(isHere));
  if (!group) return none;

  const site = options.siteLang ?? siteLang();
  // `import.meta.env` is Astro's; the unit tests run without it.
  const drafts = options.drafts ?? (import.meta as { env?: { PROD?: boolean } }).env?.PROD === false;
  const pages = publishedPages(group, root, site, drafts);
  // The same language as in the links, also for a page whose own route doesn't pass it to the layout.
  const lang = pages.find(isHere)?.lang ?? (group.find(isHere)?.lang || undefined);
  if (pages.length < 2 || !pages.some(isHere)) return { ...none, lang };

  const links = pages.map((page) => ({
    ...page,
    label: languageName(page.lang, pages.filter((other) => primary(other.lang) === primary(page.lang)).length > 1),
    current: isHere(page),
  }));

  const hidden = new Set(readRobotsConfig(root).noindex.map((entry) => normalizedPath(entry.path)));
  const searchable = pages.filter((page) => !hidden.has(page.path));
  return { lang, links, alternates: searchable.length > 1 && searchable.some(isHere) ? alternateLinks(searchable, site) : [] };
}

/** `pages` as `hreflang` links. The page in the site's own language is also the one for visitors with
 * any other language. */
function alternateLinks(pages: { path: string; lang: string }[], site: string): AlternateLink[] {
  const alternates: AlternateLink[] = [];
  for (const { path, lang } of pages) {
    const hreflang = searchTag(lang);
    if (!alternates.some((other) => sameTag(other.hreflang, hreflang))) alternates.push({ hreflang, path });
  }
  const fallback =
    pages.find((page) => sameTag(page.lang, site)) ?? pages.find((page) => primary(page.lang) === primary(site));
  if (fallback) alternates.push({ hreflang: "x-default", path: fallback.path });
  return alternates;
}

/** `lang` with only the parts that search engines know: the language, a script and a two-letter
 * country. Google doesn't support a region number, such as the one in `es-419`. */
export function searchTag(lang: string): string {
  const [language, ...rest] = lang.split("-");
  return [language, ...rest.filter((part) => /^([A-Za-z]{4}|[A-Za-z]{2})$/.test(part))].join("-");
}

/** The name of `lang` in its own language, which a visitor can read on a page in any language
 * (https://www.w3.org/International/questions/qa-navigation-select). The country is in it only when
 * the group needs it to tell two pages apart. */
export function languageName(lang: string, withRegion: boolean): string {
  try {
    const locale = new Intl.Locale(lang);
    const tag = withRegion ? lang : [locale.language, locale.script].filter(Boolean).join("-");
    const name = new Intl.DisplayNames([lang], { type: "language", languageDisplay: "standard" }).of(tag) ?? lang;
    const [first, ...rest] = [...name];
    return first.toLocaleUpperCase(lang) + rest.join("");
  } catch {
    return lang;
  }
}
