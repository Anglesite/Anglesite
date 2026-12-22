/**
 * Typesets the titles and summaries the template's `src/lib/` hands to feeds, collection index
 * pages, the timeline and tag pages (#2605), by each entry's language and `typography: false`
 * opt-out, with the same settings as the pages themselves (`scripts/typography.ts`, #2557).
 *
 * Every file here is app-owned, so it syncs into an existing site before that site has installed
 * polytypo. A static `import` of polytypo, or of `scripts/typography.ts` (which has one), would
 * then fail the site's build, and an older site's Astro config has no alias to stand in for it.
 * So this module imports only `scripts/typography-settings.ts`, which needs no polytypo, and
 * loads `polytypo/text` while the build runs, under a name the bundler can't follow. When the
 * package isn't installed yet, every text comes back as written, with one warning per build.
 *
 * Feed bodies are not changed here: like an EmDash site's feeds, they stay as their Markdown
 * renders them.
 */
import {
  typesetWith,
  type TextTransform,
  type TypographyEntryFields,
} from "../../scripts/typography-settings.ts";

/** Typesets one plain string for the entry it belongs to; missing and empty values pass through. */
export type Typesetter = <T extends string | undefined | null>(text: T, entry?: TypographyEntryFields) => T;

/** What loading `polytypo/text` gives this module. */
export interface PolytypoTextModule {
  transform: TextTransform;
}

/**
 * `polytypo/text`, imported when the build runs. The name is put together here so neither
 * TypeScript nor the bundler resolves it ahead of time: a site without the package must still
 * build. Node finds the package from the built file, as for any other dependency.
 */
function importPolytypoText(): Promise<PolytypoTextModule> {
  const specifier = ["polytypo", "text"].join("/");
  return import(/* @vite-ignore */ specifier) as Promise<PolytypoTextModule>;
}

/** Leaves every text as written. */
const asWritten: Typesetter = (text) => text;

/**
 * A typesetter for this build: polytypo's rules when the package loads, else the text as
 * written. `load` and `warn` are for tests.
 */
export async function createTypesetter(
  load: () => Promise<PolytypoTextModule> = importPolytypoText,
  warn: (message: string) => void = console.warn,
): Promise<Typesetter> {
  let transform: TextTransform;
  try {
    const loaded = await load();
    if (typeof loaded?.transform !== "function") throw new Error("polytypo/text has no transform function");
    transform = loaded.transform;
  } catch (err) {
    const code = (err as { code?: string }).code;
    warn(
      code === "ERR_MODULE_NOT_FOUND"
        ? "[typography] This site hasn't installed polytypo yet, so feed, list and tag page titles are shown as written."
        : `[typography] Feed, list and tag page titles are shown as written, because polytypo couldn't load: ${err instanceof Error ? err.message : String(err)}`,
    );
    return asWritten;
  }
  return (text, entry) => typesetWith(transform, text, entry);
}

let shared: Promise<Typesetter> | undefined;

/** The build's typesetter, loaded once and shared by every feed and list. */
export function siteTypesetter(): Promise<Typesetter> {
  shared ??= createTypesetter();
  return shared;
}

/** The text fields of a list entry that are typeset: never a body, an address or a tag. */
export interface TypesetFields {
  title?: string;
  summary?: string;
  caption?: string;
}

/**
 * `item` with its `title`, `summary` and `caption` typeset for `entry` (the entry's frontmatter,
 * for its `lang` and `typography` fields). Every other field is passed through unchanged, so the
 * caller hands over only fields the author wrote as plain text.
 */
export function typesetFields<T extends TypesetFields>(item: T, entry: TypographyEntryFields | undefined, typeset: Typesetter): T {
  const result = { ...item };
  if ("title" in item) result.title = typeset(item.title, entry);
  if ("summary" in item) result.summary = typeset(item.summary, entry);
  if ("caption" in item) result.caption = typeset(item.caption, entry);
  return result;
}

/** The frontmatter a feed item is made from: its language, its opt-out, and its own summary. */
export interface FeedEntryFields extends TypographyEntryFields {
  summary?: unknown;
  caption?: unknown;
}

/**
 * A feed item with its title typeset for `entry`, and its summary too when the summary is the
 * entry's own `summary` or `caption`. When the entry has neither, `toFeedItem` (`feeds.ts`) cuts
 * the summary from the body's Markdown source, and that excerpt is left as written: polytypo's
 * text mode would change the addresses and link targets in it, as it would a body.
 */
export function typesetFeedItem<T extends { title?: string; summary: string }>(
  item: T,
  entry: FeedEntryFields | undefined,
  typeset: Typesetter,
): T {
  // The same choice `toFeedItem` makes: `summary ?? caption`, and the body only when both are missing.
  const ownSummary = (entry?.summary ?? entry?.caption) != null;
  const result = { ...item, title: typeset(item.title, entry) };
  if (ownSummary) result.summary = typeset(item.summary, entry);
  return result;
}
