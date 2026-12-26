/**
 * Saved copies for links that died (Anglesite #2807).
 *
 * When the owner turns on "Keep links to other sites working", the app checks the site's links to
 * other sites each week. For a page that is gone it looks up a saved copy at the Internet Archive
 * and writes both addresses to `saved-links.json` at the site root. After the build, this changes
 * those links in the finished pages:
 *
 *     <a href="https://web.archive.org/web/20240312.../https://gone.example/"
 *        data-originalurl="https://gone.example/" data-versiondate="2024-03-12">An article
 *        <small class="saved-copy" data-pagefind-ignore>(saved copy, March 2024)</small></a>
 *
 * Only `dist/` changes, never the owner's text. A site without the file is published as built. When
 * the page comes back, the app takes the entry out, and the next build shows the original link.
 *
 * The attributes are Robust Links' (https://robustlinks.mementoweb.org/spec), so the original
 * address stays on the link for a person or a program that wants it.
 *
 * Left as they are, with a link to the saved copy after them:
 * - links that say what a post answers, likes, reposts or bookmarks (`u-in-reply-to` and so on).
 *   Webmention receivers and feed readers look for the original address in them.
 *
 * Left as they are, with nothing added: links in an SVG, and links to anything not in the file.
 *
 * No failure here fails the build: the pages are then published with their original links.
 */
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { classify, walkFiles } from "./broken-links.ts";
import { closestTag, pageElements, type PageElement } from "./html-tree.ts";

export const SAVED_LINKS_FILE = "saved-links.json";

/** One dead link and the copy that stands in for it. */
export interface SavedLink {
  /** The link's own address, without a fragment, as `classify` writes it. */
  url: string;
  /** The copy at the Internet Archive. */
  savedURL: string;
  /** The day the copy was made, `YYYY-MM-DD`. */
  savedOn: string;
}

/**
 * A copy's address. The file is in the site's repository and may be edited by hand, so nothing but
 * the Wayback Machine is accepted: a wrong entry can't send visitors somewhere else.
 */
const SAVED_URL_PATTERN = /^https:\/\/web\.archive\.org\/web\/\d{4,14}\/\S+$/;
const DAY_PATTERN = /^\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])$/;

/** Classes of the links that must keep the original address. */
const KEEPS_ADDRESS = new Set([
  "u-in-reply-to", "u-like-of", "u-repost-of", "u-bookmark-of", "u-listen-of", "u-syndication", "u-url", "u-uid",
]);

const MONTHS = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
];

function isSavedLink(value: unknown): value is SavedLink {
  if (typeof value !== "object" || value === null) return false;
  const link = value as Record<string, unknown>;
  return (
    typeof link.url === "string" && /^https?:\/\//.test(link.url) &&
    typeof link.savedURL === "string" && SAVED_URL_PATTERN.test(link.savedURL) &&
    typeof link.savedOn === "string" && DAY_PATTERN.test(link.savedOn)
  );
}

/** The site's dead links by address. Empty without a file; a broken file or entry is warned about and skipped. */
export function readSavedLinks(siteRoot: string, warn: (message: string) => void = console.warn): Map<string, SavedLink> {
  let raw: string;
  try {
    raw = readFileSync(join(siteRoot, SAVED_LINKS_FILE), "utf-8");
  } catch {
    return new Map();
  }
  let links: unknown;
  try {
    links = (JSON.parse(raw) as { links?: unknown } | null)?.links;
  } catch (err) {
    warn(`${SAVED_LINKS_FILE} is not valid JSON, so links keep their original addresses: ${err}`);
    return new Map();
  }
  if (!Array.isArray(links)) {
    warn(`${SAVED_LINKS_FILE} has no list of links, so links keep their original addresses.`);
    return new Map();
  }
  const valid = links.filter(isSavedLink);
  if (valid.length < links.length) {
    warn(`${links.length - valid.length} entries in ${SAVED_LINKS_FILE} can't be read and are skipped.`);
  }
  return new Map(valid.map((link) => [link.url, link]));
}

/** The character references a link's address can be written with in HTML. */
export function decodeAttribute(value: string): string {
  return value.replace(/&(?:amp|#38|#x26);/gi, "&").replace(/&(?:quot|#34|#x22);/gi, '"').replace(/&(?:#39|#x27|apos);/gi, "'");
}

function encodeAttribute(value: string): string {
  return value.replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

/** An element's classes. */
export function classesOf(element: PageElement): string[] {
  return (element.attributes.get("class") ?? "").split(/\s+/).filter(Boolean);
}

/** `saved copy, March 2024`. */
export function savedCopyLabel(link: SavedLink): string {
  const [year, month] = link.savedOn.split("-");
  return `saved copy, ${MONTHS[Number(month) - 1]} ${year}`;
}

/** Where the `</a>` of the link that starts before `from` is, or -1 when the page doesn't write one. */
function endOfLink(html: string, from: number): number {
  const next = /<!--[\s\S]*?-->|<(\/?)a(?=[\s>/])/gi;
  next.lastIndex = from;
  for (let match = next.exec(html); match; match = next.exec(html)) {
    if (match[1] === undefined) continue; // a comment
    return match[1] === "/" ? match.index : -1;
  }
  return -1;
}

/** One whole attribute, so that `href=` in the text of another one isn't taken for the link's own. */
const ATTRIBUTE = /([^\s=/"'<>]+)(\s*=\s*)(?:"[^"]*"|'[^']*'|[^\s"'>]+)/g;

/** The start tag with its `href` changed and the original kept beside it. */
function startTag(tag: string, link: SavedLink): string {
  let changed = false;
  return tag.replace(ATTRIBUTE, (attribute, name: string, equals: string) => {
    if (changed || name.toLowerCase() !== "href") return attribute;
    changed = true;
    return `${name}${equals}"${encodeAttribute(link.savedURL)}" data-originalurl="${encodeAttribute(link.url)}" data-versiondate="${link.savedOn}"`;
  });
}

/** `html` with every link in `links` leading to its saved copy; the same string when there is none. */
export function useSavedLinks(html: string, links: Map<string, SavedLink>, siteHosts: Set<string> = new Set()): string {
  if (links.size === 0) return html;
  let out = "";
  let from = 0;
  // The label is English; a page in another language says so, for screen readers.
  const pageLanguage = /<html\b[^>]*\slang\s*=\s*["']?([a-z]+)/i.exec(html)?.[1]?.toLowerCase() ?? "en";
  const lang = pageLanguage === "en" ? "" : ' lang="en"';
  for (const element of pageElements(html)) {
    const href = element.attributes.get("href");
    if (element.tag !== "a" || href === undefined || element.attributes.has("data-originalurl")) continue;
    const target = classify(decodeAttribute(href), siteHosts);
    if (target.kind !== "external") continue;
    const link = links.get(target.url);
    if (!link || closestTag(element, "svg")) continue;
    const end = endOfLink(html, element.end);
    if (end === -1) continue;

    const label = savedCopyLabel(link);
    if (classesOf(element).some((name) => KEEPS_ADDRESS.has(name))) {
      const close = html.indexOf(">", end) + 1;
      out += html.slice(from, close);
      out += ` <small class="saved-copy" data-pagefind-ignore${lang}>(<a href="${encodeAttribute(link.savedURL)}"`;
      out += ` data-originalurl="${encodeAttribute(link.url)}" data-versiondate="${link.savedOn}">${label}</a>)</small>`;
      from = close;
    } else {
      out += html.slice(from, element.start);
      out += startTag(html.slice(element.start, element.end), link);
      out += html.slice(element.end, end);
      out += ` <small class="saved-copy" data-pagefind-ignore${lang}>(${label})</small>`;
      from = end;
    }
  }
  return out + html.slice(from);
}

export interface SavedLinksOptions {
  /** The built public files. */
  distDir: string;
  /** Where `saved-links.json` is. */
  siteRoot: string;
  /** Hosts treated as this site. */
  siteHosts?: Set<string>;
  log?: { info(message: string): void; warn(message: string): void };
}

/** Changes the dead links on every built page. Never throws. Returns the `dist`-relative pages it changed. */
export function applySavedLinks(options: SavedLinksOptions): string[] {
  const { distDir, siteRoot, siteHosts, log = console } = options;
  const changed: string[] = [];
  try {
    const links = readSavedLinks(siteRoot, (message) => log.warn(message));
    if (links.size === 0) return changed;
    for (const page of walkFiles(distDir).filter((file) => file.endsWith(".html"))) {
      const path = join(distDir, page);
      try {
        const html = readFileSync(path, "utf-8");
        const patched = useSavedLinks(html, links, siteHosts);
        if (patched === html) continue;
        writeFileSync(path, patched);
        changed.push(page);
      } catch (err) {
        log.warn(`${page} keeps its original links: ${err}`);
      }
    }
    if (changed.length > 0) log.info(`Used saved copies for dead links on ${changed.length} page(s).`);
  } catch (err) {
    log.warn(`Links keep their original addresses: ${err}`);
  }
  return changed;
}
