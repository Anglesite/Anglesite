/**
 * Texts with readings in the site's search. Pagefind reads `<ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby>` as
 * 東とう京きょう, so a visitor who looks for 東京 doesn't find the page, and とうきょう finds it only now and
 * then. This tells Pagefind to leave the readings out of the text, and gives it all of them as metadata of
 * the page (https://pagefind.app/docs/metadata/): 東京 and とうきょう both find it. Pagefind looks in metadata
 * but doesn't show it, so the text in the results stays the text of the page.
 *
 * It runs on the built pages (`anglesite-harness.ts`), so that it covers posts, pages and themes.
 */
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { decodeEntities } from "../src/lib/html-to-plain-text.ts";
import { rubiesIn, rubyParts } from "../src/lib/ruby.ts";
import { walkFiles } from "./broken-links.ts";

const ATTRIBUTE = "data-readings";

/** Code and comments in a page can have a `<ruby>` in them that isn't one. */
const NOT_TEXT = /<!--[\s\S]*?-->|<(script|style|template|textarea|title)\b[\s\S]*?<\/\1\s*>/gi;

/** The languages that Pagefind splits in words, in what a visitor looks for. */
const HAS_NO_SPACES = /^(?:ja|zh|th)\b/i;

/**
 * A reading as the words that the browser makes of it when a visitor looks for it: とうきょう is とう and
 * きょう. Pagefind's index would split it at other places, and then not find it.
 */
function asWords(reading: string, language: string): string {
  const [primary] = HAS_NO_SPACES.exec(language) ?? [];
  if (!primary) return reading;
  const words = new Intl.Segmenter(primary, { granularity: "word" }).segment(reading);
  return Array.from(words).filter(({ isWordLike }) => isWordLike).map(({ segment }) => segment).join(" ");
}

/** Without markup, whose names and values would be words too. */
function plain(html: string): string {
  let text = html;
  // Again until nothing changes: `<<b>script>` has another tag in it without `<b>`.
  for (let before = ""; before !== text; ) {
    before = text;
    text = text.replace(/<[^>]*>/g, "");
  }
  return decodeEntities(text);
}

const inAttribute = (text: string): string =>
  text.replaceAll("&", "&amp;").replaceAll('"', "&quot;").replaceAll("<", "&lt;");

export function prepareRubyForSearch(html: string): string {
  if (!/<rt\b/i.test(html) || html.includes(` ${ATTRIBUTE}="`)) return html;
  const skipped = Array.from(html.matchAll(NOT_TEXT), (match) => [match.index, match.index + match[0].length] as const);
  const readings: string[] = [];
  let word = "";
  let result = "";
  let end = 0;
  for (const ruby of rubiesIn(html)) {
    if (skipped.some(([from, to]) => ruby.start >= from && ruby.start < to)) continue;
    // Two `<ruby>` with nothing between them are one word.
    if (ruby.start !== end && word !== "") readings.push(word), (word = "");
    const { text, reading } = rubyParts(ruby.html);
    if (plain(reading) !== plain(text)) word += plain(reading);
    result += html.slice(end, ruby.start) + ruby.html.replace(/<(rt|rp)\b(?![^>]*\bdata-pagefind-ignore)/gi, "<$1 data-pagefind-ignore");
    end = ruby.end;
  }
  if (word !== "") readings.push(word);
  if (readings.length === 0) return html;
  result += html.slice(end);
  const language = /<html\b[^>]*\slang\s*=\s*["']?([\w-]+)/i.exec(html)?.[1] ?? "";
  const all = [...new Set(readings.map((reading) => asWords(reading.replace(/\s+/g, " "), language)))].join(", ");
  const index = `<span hidden data-pagefind-meta="readings[${ATTRIBUTE}]" ${ATTRIBUTE}="${inAttribute(all)}"></span>`;
  const at = Math.max(result.lastIndexOf("</main>"), 0) || result.lastIndexOf("</body>");
  return at <= 0 ? result + index : result.slice(0, at) + index + result.slice(at);
}

/** Changes the built pages in `distDir`. A page that can't be read or written stays as it is. */
export function prepareSearchOfRuby(distDir: string, log: { warn(message: string): void } = console): void {
  for (const page of walkFiles(distDir).filter((file) => file.endsWith(".html"))) {
    const file = join(distDir, page);
    try {
      const html = readFileSync(file, "utf8");
      const prepared = prepareRubyForSearch(html);
      if (prepared !== html) writeFileSync(file, prepared);
    } catch (error) {
      log.warn(`The readings in ${page} aren't in the site's search: ${error}`);
    }
  }
}
