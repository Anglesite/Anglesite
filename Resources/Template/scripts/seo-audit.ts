#!/usr/bin/env npx tsx
/**
 * Search and share-preview check over the built site in `dist/` (Anglesite #2004, #1995): the
 * things that decide how a page looks in search results and as a link card. For each page: a
 * `<title>`, a `<meta name="description">` that isn't too long (unless it's a kind of entry with
 * no place to write one, like a note), and a `<link rel="canonical">`.
 * For each share image (`og:image`): that it's big enough for a large link card. For a page with
 * no share image: that it doesn't hold a picture of its own that would do as one.
 *
 * The app runs this inside the site's container, where the build writes `dist/`, as it does
 * `broken-links.ts` and `page-weight.ts`; both supply the reference resolution used here. No
 * network I/O: a share image on another host isn't checked.
 *
 * `404.html` is skipped — it legitimately has no canonical URL and nobody shares it. So is a file
 * that isn't an HTML document, like the one-line file a search engine asks an owner to upload to
 * prove the site is theirs. A `noindex` page is out of search results by choice, so it isn't
 * asked for a description or a canonical URL.
 *
 * Usage:
 *   npx tsx scripts/seo-audit.ts          # human-readable report
 *   npx tsx scripts/seo-audit.ts --json   # machine-readable report (what the app's audit consumes)
 *
 * Exit codes mirror `page-weight.ts`: 0 — no problems, or only advisory ones (`INFO_KINDS`);
 * 1 — at least one other problem; 2 — the scan couldn't run (no `dist/` or no built pages in it).
 */

import { existsSync, readFileSync } from "node:fs";
import { basename, join } from "node:path";
import {
  NoBuiltPagesError,
  OutputIndex,
  classify,
  collectSiteInputs,
  parseAttributes,
  resolvePath,
  routeForDistPath,
  urlPathForDistPath,
  walkFiles,
} from "./broken-links";
import { MIN_SHARE_IMAGE, fillsShareCard, imageSize } from "./image-size";
import { ENTRY_COLLECTIONS } from "../src/lib/collections.ts";
import { pageShareImage } from "../src/lib/share-image.ts";

/** Search results and link cards cut a description off at roughly this length. */
export const MAX_DESCRIPTION_LENGTH = 160;
/**
 * Collections whose entries have no field for a description: notes, likes, photos and the like.
 * Their schemas are strict, so an owner told to add one would break the build. Articles have
 * `summary`, and blog posts (not an `ENTRY_COLLECTIONS` member) `description`.
 */
const NO_DESCRIPTION_FIELD: ReadonlySet<string> = new Set(ENTRY_COLLECTIONS.filter((c) => c !== "articles"));

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

export type ProblemKind =
  | "missing-title"
  | "missing-description"
  | "long-description"
  | "missing-canonical"
  | "unshared-picture"
  | "small-share-image";

/** Advisory kinds — reported, but they don't make the CLI exit 1 on their own. */
export const INFO_KINDS: ReadonlySet<ProblemKind> = new Set(["long-description"]);

/**
 * One problem. Page-level kinds set `page`, and `unshared-picture` also the `asset` that could be
 * the page's share image. `small-share-image` sets `asset`, its size, and the
 * `pages` that share it — grouped by image, since one image used site-wide is one fix.
 */
export interface SEOProblem {
  kind: ProblemKind;
  /** Route of the page, for page-level kinds. */
  page?: string;
  /** Length of the description, for `long-description`. */
  length?: number;
  /** Site-absolute URL path of the image, for `unshared-picture` and `small-share-image`. */
  asset?: string;
  width?: number;
  height?: number;
  /** Pages whose `og:image` is this image (sorted). */
  pages?: string[];
}

export interface SEOReport {
  version: 1;
  pagesScanned: number;
  /** Sorted: page-level problems by page, then share images by path — deterministic across runs. */
  problems: SEOProblem[];
}

export interface ScanOptions {
  /** Hosts treated as this site (from `.site-config` `DOMAIN`). */
  siteHosts?: Set<string>;
  /**
   * The picture that could be the share image of the page at this route, when the page doesn't
   * use one. Left out, nothing is said about pages with no share image.
   */
  unsharedPicture?: (page: string) => string | undefined;
}

// ---------------------------------------------------------------------------
// Reading a page's head
// ---------------------------------------------------------------------------

/** Script blocks and comments, dropped first so their contents can't read as tags. */
const STRIPPED_PATTERN = /<script\b[^>]*>[\s\S]*?<\/script\b[^>]*>|<!--[\s\S]*?-->/gi;
/** An accessible inline icon carries its own `<title>`, which isn't the page's. */
const SVG_PATTERN = /<svg\b[\s\S]*?<\/svg\b[^>]*>/gi;
/** Where the head ends, whether or not its closing tag is written. */
const HEAD_END_PATTERN = /<\/head\b|<body\b/i;
/** What every built page has at least one of. */
const DOCUMENT_PATTERN = /<!doctype\b|<html\b|<head\b/i;
const TITLE_PATTERN = /<title\b[^>]*>([\s\S]*?)<\/title\b[^>]*>/i;
/** `<meta>` and `<link>` tags. A `>` inside a quoted value doesn't end the tag. */
const HEAD_TAG_PATTERN = /<(meta|link)\b((?:[^>"']|"[^"]*"|'[^']*')*)>/gi;
const ENTITY_PATTERN = /&(?:#x?[0-9a-f]+|[a-z][a-z0-9]*);/gi;

export interface PageHead {
  title: string;
  description: string;
  canonical: string;
  /** The first `og:image`, as written. */
  image: string;
  /** Whether the page asks search engines to leave it out of their results. */
  noindex: boolean;
}

/**
 * The page's values, trimmed; `""` for one it doesn't have (or has only as an empty tag). `null`
 * for a file that isn't an HTML document.
 */
export function readHead(html: string): PageHead | null {
  const stripped = html.replace(STRIPPED_PATTERN, " ");
  if (!DOCUMENT_PATTERN.test(stripped)) return null;
  const headEnd = stripped.search(HEAD_END_PATTERN);
  const titleSource = (headEnd < 0 ? stripped : stripped.slice(0, headEnd)).replace(SVG_PATTERN, " ");
  const head: PageHead = {
    title: (TITLE_PATTERN.exec(titleSource)?.[1] ?? "").trim(),
    description: "",
    canonical: "",
    image: "",
    noindex: false,
  };
  for (const tag of stripped.matchAll(HEAD_TAG_PATTERN)) {
    const attrs = new Map(parseAttributes(tag[2]));
    if (tag[1].toLowerCase() === "link") {
      const rel = (attrs.get("rel") ?? "").toLowerCase().split(/\s+/);
      if (rel.includes("canonical")) head.canonical ||= (attrs.get("href") ?? "").trim();
      continue;
    }
    const content = (attrs.get("content") ?? "").trim();
    const key = (attrs.get("property") ?? attrs.get("name") ?? "").toLowerCase();
    const name = (attrs.get("name") ?? "").toLowerCase();
    if (name === "description") head.description ||= content;
    // `none` is shorthand for `noindex, nofollow`.
    if (name === "robots" && content.split(",").some((rule) => /^(?:noindex|none)$/i.test(rule.trim()))) {
      head.noindex = true;
    }
    if (key === "og:image") head.image ||= content.replace(/&(?:amp|#38|#x26);/gi, "&");
  }
  return head;
}

/** Whether the page at `route` is an entry (`/notes/hello/`, not the `/notes/` list) that can't have a description. */
function cannotDescribe(route: string): boolean {
  const [collection, slug] = route.split("/").slice(1);
  return Boolean(slug) && NO_DESCRIPTION_FIELD.has(collection);
}

/** Characters a reader sees: an HTML entity counts as one. */
function readableLength(text: string): number {
  return [...text.replace(ENTITY_PATTERN, "x")].length;
}

/** The host of an absolute URL, or `null` for a relative or malformed one. */
function hostOf(url: string): string | null {
  try {
    return new URL(url).hostname.toLowerCase();
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Scanning
// ---------------------------------------------------------------------------

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

export function scan(distDir: string, options: ScanOptions = {}): SEOReport {
  const files = existsSync(distDir) ? walkFiles(distDir) : [];
  const allPages = files.filter((f) => f.toLowerCase().endsWith(".html"));
  if (allPages.length === 0) throw new NoBuiltPagesError(distDir);
  const htmlPaths = allPages.filter((f) => basename(f) !== "404.html");
  const index = new OutputIndex(files);

  const pageProblems: SEOProblem[] = [];
  /** dist-relative image file → pages sharing it. */
  const shareImages = new Map<string, string[]>();

  let pagesScanned = 0;
  for (const htmlPath of htmlPaths) {
    const page = routeForDistPath(htmlPath);
    const head = readHead(readFileSync(join(distDir, htmlPath), "utf-8"));
    if (!head) continue;
    pagesScanned += 1;

    if (!head.title) pageProblems.push({ kind: "missing-title", page });
    if (!head.description) {
      if (!head.noindex && !cannotDescribe(page)) pageProblems.push({ kind: "missing-description", page });
    } else {
      const length = readableLength(head.description);
      if (length > MAX_DESCRIPTION_LENGTH) pageProblems.push({ kind: "long-description", page, length });
    }
    if (!head.canonical && !head.noindex) pageProblems.push({ kind: "missing-canonical", page });

    if (!head.image) {
      const asset = head.noindex ? undefined : options.unsharedPicture?.(page);
      if (asset) pageProblems.push({ kind: "unshared-picture", page, asset });
      continue;
    }
    // `og:image` is always written as a full URL, so the page's canonical host counts as this
    // site too: a site with no custom domain yet has no `DOMAIN` to compare with.
    const hosts = new Set(options.siteHosts);
    const canonicalHost = hostOf(head.canonical);
    if (canonicalHost) hosts.add(canonicalHost);
    const reference = classify(head.image, hosts);
    if (reference.kind !== "internal" || reference.path === "") continue;
    const file = index.servedFile(resolvePath(reference.path, urlPathForDistPath(htmlPath)));
    if (file === null) continue;
    const pages = shareImages.get(file);
    if (pages) pages.push(page);
    else shareImages.set(file, [page]);
  }

  const imageProblems: SEOProblem[] = [];
  for (const [file, pages] of shareImages) {
    // `null` for an SVG or AVIF, or a damaged file: nothing to say about its size.
    const size = imageSize(readFileSync(join(distDir, file)));
    if (!size || fillsShareCard(size)) continue;
    imageProblems.push({ kind: "small-share-image", asset: `/${file}`, ...size, pages: pages.sort(compare) });
  }

  pageProblems.sort((a, b) => compare(a.page ?? "", b.page ?? "")); // stable: keeps each page's order
  imageProblems.sort((a, b) => compare(a.asset ?? "", b.asset ?? ""));
  return { version: 1, pagesScanned, problems: [...pageProblems, ...imageProblems] };
}

/**
 * {@link ScanOptions.unsharedPicture} for a real site. `BaseLayout.astro` shares a page's own
 * picture by itself since #1995, so this is for a site made before that: its layouts are the
 * owner's and aren't updated. Only an `.astro` page can name its share image there, and only when
 * the site's layout takes one; nothing is said about a page whose owner couldn't act on it.
 */
export function unsharedPictureIn(siteRoot: string): (page: string) => string | undefined {
  const layout = join(siteRoot, "src", "layouts", "BaseLayout.astro");
  const takesImage = existsSync(layout) && /^\s*image\?:/m.test(readFileSync(layout, "utf-8"));
  return (page) => (takesImage ? pageShareImage(page, siteRoot, [".astro"]) : undefined);
}

// ---------------------------------------------------------------------------
// Reporting
// ---------------------------------------------------------------------------

export function formatReport(report: SEOReport): string {
  const lines = [`Search and sharing check: ${report.pagesScanned} page(s), ${report.problems.length} problem(s)`];
  for (const p of report.problems) {
    switch (p.kind) {
      case "missing-title":
        lines.push(`  ✗ ${p.page}: no <title>`);
        break;
      case "missing-description":
        lines.push(`  ✗ ${p.page}: no <meta name="description">`);
        break;
      case "long-description":
        lines.push(`  ✗ ${p.page}: description is ${p.length} characters (over ${MAX_DESCRIPTION_LENGTH})`);
        break;
      case "missing-canonical":
        lines.push(`  ✗ ${p.page}: no <link rel="canonical">`);
        break;
      case "unshared-picture":
        lines.push(`  ✗ ${p.page}: has no og:image, but its picture ${p.asset} is big enough to be one`);
        break;
      case "small-share-image":
        lines.push(
          `  ✗ ${p.asset}: ${p.width}×${p.height}, under ${MIN_SHARE_IMAGE.width}×${MIN_SHARE_IMAGE.height}, shared by ${p.pages?.length ?? 0} page(s)`,
        );
        break;
    }
  }
  if (report.problems.length === 0) lines.push("  ✓ every page is ready for search and sharing");
  return lines.join("\n");
}

export function exitCodeFor(report: SEOReport): number {
  return report.problems.some((p) => !INFO_KINDS.has(p.kind)) ? 1 : 0;
}

// ---------------------------------------------------------------------------
// Script entry — executed when run directly (not when imported by tests)
// ---------------------------------------------------------------------------

if (process.argv[1]?.endsWith("seo-audit.ts")) {
  const wantJson = process.argv.slice(2).includes("--json");
  const siteRoot = process.cwd();
  const distDir = join(siteRoot, "dist");
  try {
    const report = scan(distDir, {
      siteHosts: collectSiteInputs(siteRoot, distDir).siteHosts,
      unsharedPicture: unsharedPictureIn(siteRoot),
    });
    console.log(wantJson ? JSON.stringify(report, null, 2) : formatReport(report));
    process.exit(exitCodeFor(report));
  } catch (err) {
    if (err instanceof NoBuiltPagesError) {
      console.error(`Search and sharing check couldn't run: ${err.message}`);
      process.exit(2);
    }
    console.error("Search and sharing check failed:", err);
    process.exit(2);
  }
}
