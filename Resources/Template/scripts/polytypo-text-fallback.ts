/**
 * Stands in for `polytypo/text` on an EmDash site that has the typography scripts (#2557) but not
 * the polytypo package yet: the app syncs its scripts and article pages straight away, while the
 * package arrives with the next dependency update. Without it, the site's article pages, which
 * import the scripts, would fail to build.
 *
 * The site's Astro config (`emdash/astro.config.ts`) points `polytypo/text` here only when it
 * can't find the package. Every call reports that polytypo has no rules for the language, which
 * `typography.ts` already treats as "leave the text as it is", so pages render exactly as they did
 * before typography existed. The real package takes over at the next build after it's installed.
 */
import type { Change, TextOptions } from "polytypo/text";

class NoLocaleRules extends Error {
  readonly code = "POLYTYPO_UNKNOWN_LOCALE";
  constructor(locale: string) {
    super(`polytypo is not installed, so there are no typography rules for "${locale}" yet`);
  }
}

export function transform(_input: string, options: TextOptions): string {
  throw new NoLocaleRules(options.locale);
}

export function analyze(_input: string, options: TextOptions): Change[] {
  throw new NoLocaleRules(options.locale);
}
