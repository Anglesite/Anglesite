#!/usr/bin/env npx tsx
/**
 * Page-weight check over the built site in `dist/` (Anglesite #2020) — the first `.performance`
 * audit. Measures what a first-time visitor downloads per page and flags the things owners
 * actually get wrong: heavy pages, oversized images, image formats browsers can't show, and
 * images without dimensions (which make the page jump as it loads).
 *
 * A page's weight is its own HTML plus the on-disk size of every same-site asset it references
 * through `<img>`, `<link rel="stylesheet">`, `<script src>` and `<source srcset>`. Shared assets
 * count toward every page that uses them — a stylesheet on 40 pages is downloaded by a first
 * visit to any one of them. Responsive-image candidates are alternatives, not additions: the
 * candidates of one `srcset`, and every source inside one `<picture>`, count once, as the largest
 * of them (the worst single download), so a responsive image isn't charged for every width and
 * format it's offered in. When an `<img>` has a `srcset`, its `src` is the fallback for browsers
 * that ignore `srcset` and isn't a candidate. A picture the build made a WebP copy of
 * (`webp-copies.ts`) counts as the copy, which nearly every browser downloads, and is reported
 * under the picture's own name. Images marked `loading="lazy"` aren't part of the
 * first download and don't count toward page weight (they're still checked for size and format).
 * Off-site references count as 0 and are reported as skipped — this script does no network I/O.
 *
 * The total is a lower bound, not an exact figure: assets referenced from CSS (`url()` fonts and
 * background images), `<video>`/`<audio>`, `<link rel="preload">` and inline `data:` payloads
 * aren't counted.
 *
 * Reference resolution (same-site vs off-site, relative paths, directory-style URLs) is
 * `broken-links.ts`'s, so the two audits agree on what a reference points at. A reference whose
 * file doesn't exist counts as 0 here; the broken-link audit reports it.
 *
 * Usage:
 *   tsx scripts/page-weight.ts          # human-readable report
 *   tsx scripts/page-weight.ts --json   # machine-readable report (what the app's audit consumes)
 *   tsx scripts/page-weight.ts --pages  # every page's weight, as one line of JSON (what the app's
 *                                       # page-weight chip consumes, #2170)
 *
 * Exit codes mirror `broken-links.ts`: 0 — no problems, or only advisory ones (`INFO_KINDS`);
 * 1 — at least one warning or critical problem; 2 — the scan couldn't run (no `dist/` or no
 * built pages in it). `--pages` measures and doesn't judge, so it exits 0 or 2.
 */

import { existsSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import {
  OutputIndex,
  classify,
  collectSiteInputs,
  parseAttributes,
  resolvePath,
  routeForDistPath,
  urlPathForDistPath,
  walkFiles,
} from "./broken-links";
import { originalOfCopy } from "./webp-copies.ts";

// ---------------------------------------------------------------------------
// Thresholds
// ---------------------------------------------------------------------------

const KB = 1024;
const MB = 1024 * KB;
/** A page's total weight above this is a warning… */
export const HEAVY_PAGE_BYTES = 1.5 * MB;
/** …and above this, critical. */
export const VERY_HEAVY_PAGE_BYTES = 4 * MB;
/** Any single image above this is a warning. */
export const OVERSIZED_IMAGE_BYTES = 500 * KB;
/** Formats browsers can't display (or display only in Safari) — critical wherever they appear in `dist/`. */
export const NON_WEB_IMAGE_EXTENSIONS = new Set([".bmp", ".tif", ".tiff", ".heic", ".heif"]);
const IMAGE_EXTENSIONS = new Set([
  ".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif", ".svg", ".ico", ...NON_WEB_IMAGE_EXTENSIONS,
]);

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

export type ProblemKind =
  | "heavy-page"
  | "very-heavy-page"
  | "oversized-image"
  | "non-web-image-format"
  | "img-missing-dimensions";

/** Advisory kinds — reported, but they don't make the CLI exit 1 on their own. */
export const INFO_KINDS: ReadonlySet<ProblemKind> = new Set(["img-missing-dimensions"]);

/**
 * One problem. Page-level kinds (`heavy-page`, `very-heavy-page`, `img-missing-dimensions`) set
 * `page`; asset-level kinds (`oversized-image`, `non-web-image-format`) set `asset` and list the
 * `pages` that reference it — grouped by asset, since one image used site-wide is one fix.
 */
export interface PageWeightProblem {
  kind: ProblemKind;
  /** Route of the page, for page-level kinds. */
  page?: string;
  /** Site-absolute URL path of the asset, for asset-level kinds. */
  asset?: string;
  /** The page's total weight, or the asset's size. */
  bytes?: number;
  /** Pages referencing the asset (sorted), for asset-level kinds. May be empty for an unreferenced file. */
  pages?: string[];
  /** How many `<img>` on the page lack dimensions, for `img-missing-dimensions`. */
  count?: number;
  /** Up to three non-empty `src` values of those images, for `img-missing-dimensions`. */
  examples?: string[];
}

export interface PageWeightReport {
  version: 1;
  pagesScanned: number;
  /** The heaviest page's total, so the summary can say how close a clean site is to the limit. */
  heaviestPageBytes: number;
  /** Off-site references seen and counted as 0 — never fetched. */
  externalReferencesSkipped: number;
  /** Sorted: page-level problems by page, then asset-level ones by asset — deterministic across runs. */
  problems: PageWeightProblem[];
}

/** Which side of the two page thresholds a page's weight falls on. */
export type PageWeightLevel = "ok" | "heavy" | "very-heavy";

/** What a first visit to one page costs. */
export interface PageWeight {
  /** Route of the page. */
  page: string;
  /** The page's total weight, counted as the audit counts it. */
  bytes: number;
  level: PageWeightLevel;
  /** Whether the page carries any `<script>` that runs, inline or from a file on any site. */
  shipsScript: boolean;
}

/** What `--pages` prints. */
export interface PageWeightList {
  version: 1;
  /** One entry per built page, sorted by route. */
  pages: PageWeight[];
}

export class NoBuiltPagesError extends Error {
  constructor(public readonly distDir: string) {
    super(`no built pages found under ${distDir} — run \`npm run build\` first`);
    this.name = "NoBuiltPagesError";
  }
}

export interface ScanOptions {
  /** Hosts treated as this site (from `.site-config` `DOMAIN`), so absolute self-links still count. */
  siteHosts?: Set<string>;
  /** Called with each page's weight as it's measured, problem or not. */
  onPage?: (weight: PageWeight) => void;
}

// ---------------------------------------------------------------------------
// Reference extraction
// ---------------------------------------------------------------------------

const COMMENT_PATTERN = /<!--[\s\S]*?-->/g;
/** A `<script>` block, capturing its opening tag's attributes. Same end-tag leniency as `broken-links.ts`. */
const SCRIPT_BLOCK_PATTERN = /<script\b([^>]*)>[\s\S]*?<\/script\b[^>]*>/gi;
const PICTURE_BLOCK_PATTERN = /<picture\b[^>]*>([\s\S]*?)<\/picture\b[^>]*>/gi;
const TAG_PATTERN = /<([a-zA-Z][a-zA-Z0-9-]*)\b([^>]*)>/g;

/** The references one page makes that carry weight, plus its `<img>` elements for the dimensions check. */
export interface PageReferences {
  /** Stylesheets and scripts: each is downloaded. */
  single: string[];
  /** One per `<img>` or `<picture>`: downloaded once, as one of its candidates. */
  groups: ImageGroup[];
  /** Every `<img>`: its `src` and whether it reserves its space (both `width` and `height`, or a CSS `aspect-ratio`). */
  images: Array<{ src: string; hasDimensions: boolean }>;
  /** Whether any `<script>` runs in the visitor's browser: one with a JavaScript type, not a data block such as JSON-LD. */
  shipsScript: boolean;
}

export interface ImageGroup {
  /** The alternatives the browser picks one of: `srcset` candidates (or `src` when there's no `srcset`) and `<source>`s. */
  candidates: string[];
  /** Referenced but normally not downloaded — an `<img src>` fallback beside a `srcset`. Checked for size and format only. */
  fallbacks: string[];
  /** `loading="lazy"`: not part of the first download. */
  lazy: boolean;
}

function attributes(source: string): Map<string, string | null> {
  return new Map(parseAttributes(source));
}

/** `type` values that make a `<script>` run. Any other value (JSON-LD, speculation rules, an import map) is data. */
const SCRIPT_TYPES = new Set(["", "module", "text/javascript", "application/javascript"]);

function runsInBrowser(scriptAttributes: Map<string, string | null>): boolean {
  return SCRIPT_TYPES.has((scriptAttributes.get("type") ?? "").trim().toLowerCase());
}

function srcsetCandidates(srcset: string | null | undefined): string[] {
  if (!srcset) return [];
  return srcset
    .split(",")
    .map((candidate) => candidate.trim().split(/\s+/)[0])
    .filter((url): url is string => Boolean(url));
}

/**
 * Collects the `<img>` in `html` into `refs`, one group per image — or, with `into`, every `<img>`
 * and `<source>` into that one group (a `<picture>`).
 */
function collectImages(html: string, refs: PageReferences, into?: ImageGroup): void {
  for (const tag of html.matchAll(TAG_PATTERN)) {
    const name = tag[1].toLowerCase();
    const attrs = attributes(tag[2]);
    if (name === "source" && into) {
      into.candidates.push(...srcsetCandidates(attrs.get("srcset")));
      const src = attrs.get("src");
      if (src) into.candidates.push(src);
    }
    if (name !== "img") continue;
    const src = attrs.get("src") ?? "";
    const style = (attrs.get("style") ?? "").toLowerCase();
    refs.images.push({
      src,
      hasDimensions: (attrs.has("width") && attrs.has("height")) || style.includes("aspect-ratio"),
    });
    const srcset = srcsetCandidates(attrs.get("srcset"));
    const group = into ?? { candidates: [], fallbacks: [], lazy: false };
    if (srcset.length > 0) {
      group.candidates.push(...srcset);
      if (src) group.fallbacks.push(src);
    } else if (src) {
      group.candidates.push(src);
    }
    group.lazy ||= (attrs.get("loading") ?? "").toLowerCase() === "lazy";
    if (!into && (group.candidates.length > 0 || group.fallbacks.length > 0)) refs.groups.push(group);
  }
}

export function extractPageReferences(html: string): PageReferences {
  const refs: PageReferences = { single: [], groups: [], images: [], shipsScript: false };
  let rest = html.replace(COMMENT_PATTERN, " ");
  // Scripts: keep the `src`, then drop the block so inline code can't produce phantom tags.
  for (const block of rest.matchAll(SCRIPT_BLOCK_PATTERN)) {
    const attrs = attributes(block[1]);
    const src = attrs.get("src");
    if (src) refs.single.push(src);
    refs.shipsScript ||= runsInBrowser(attrs);
  }
  rest = rest.replace(SCRIPT_BLOCK_PATTERN, " ");
  // A <picture> is one image, whichever of its sources the browser picks.
  for (const block of rest.matchAll(PICTURE_BLOCK_PATTERN)) {
    const group: ImageGroup = { candidates: [], fallbacks: [], lazy: false };
    collectImages(block[1], refs, group);
    if (group.candidates.length > 0 || group.fallbacks.length > 0) refs.groups.push(group);
  }
  rest = rest.replace(PICTURE_BLOCK_PATTERN, " ");
  collectImages(rest, refs);
  for (const tag of rest.matchAll(TAG_PATTERN)) {
    if (tag[1].toLowerCase() !== "link") continue;
    const attrs = attributes(tag[2]);
    const rel = (attrs.get("rel") ?? "").toLowerCase().split(/\s+/);
    const href = attrs.get("href");
    if (rel.includes("stylesheet") && href) refs.single.push(href);
  }
  return refs;
}

// ---------------------------------------------------------------------------
// Scanning
// ---------------------------------------------------------------------------

function extensionOf(path: string): string {
  const dot = path.lastIndexOf(".");
  return dot > path.lastIndexOf("/") ? path.slice(dot).toLowerCase() : "";
}

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/** What one page makes a first-time visitor download beyond its own HTML. */
export interface PageAssets {
  /** On-disk size of every same-site asset in the page's first download, each file counted once. */
  bytes: number;
  /** dist-relative image files the page references, whether or not they count toward `bytes`. */
  images: Set<string>;
  /** Off-site references seen and counted as 0. */
  externalReferencesSkipped: number;
}

/**
 * Weighs pages against one built `dist/`. The audit below and the CO2 badge (`co2-badge.ts`,
 * Anglesite #1997) both use it, so the badge's estimate and the audit's totals agree on what a
 * page downloads. Lists `dist/` once, on construction, and stats each asset at most once.
 */
export class PageWeigher {
  /** Every file in `dist/`, as `/`-joined paths relative to it. */
  readonly files: string[];
  private readonly index: OutputIndex;
  private readonly siteHosts: Set<string>;
  private readonly sizes = new Map<string, number>();

  constructor(private readonly distDir: string, options: ScanOptions = {}) {
    this.files = walkFiles(distDir);
    this.index = new OutputIndex(this.files);
    this.siteHosts = options.siteHosts ?? new Set<string>();
  }

  sizeOf(file: string): number {
    let size = this.sizes.get(file);
    if (size === undefined) {
      size = statSync(join(this.distDir, file)).size;
      this.sizes.set(file, size);
    }
    return size;
  }

  /** Weighs what `refs`, extracted from the page at dist-relative `htmlPath`, adds to that page's HTML. */
  weighAssets(htmlPath: string, refs: PageReferences): PageAssets {
    const base = urlPathForDistPath(htmlPath);
    const assets: PageAssets = { bytes: 0, images: new Set(), externalReferencesSkipped: 0 };

    /** The dist file `reference` resolves to, or `null` (off-site, non-HTTP, or missing). */
    const resolve = (reference: string): string | null => {
      const classification = classify(reference, this.siteHosts);
      if (classification.kind === "external") {
        assets.externalReferencesSkipped += 1;
        return null;
      }
      if (classification.kind !== "internal" || classification.path === "") return null;
      return this.index.servedFile(resolvePath(classification.path, base));
    };
    const noteImage = (file: string) => {
      if (IMAGE_EXTENSIONS.has(extensionOf(file))) assets.images.add(file);
    };
    const counted = new Set<string>();
    const count = (file: string | null) => {
      if (file === null || counted.has(file)) return;
      counted.add(file);
      assets.bytes += this.sizeOf(file);
    };

    for (const reference of refs.single) count(resolve(reference));
    for (const group of refs.groups) {
      const candidates = group.candidates.map(resolve).filter((file): file is string => file !== null);
      const originals = new Set(candidates.map(originalOfCopy));
      const members = candidates.filter((file) => !originals.has(file));
      members.forEach(noteImage);
      for (const fallback of group.fallbacks) {
        const file = resolve(fallback);
        if (file) noteImage(file);
      }
      if (group.lazy) continue;
      count(members.reduce<string | null>((best, file) => (best === null || this.sizeOf(file) > this.sizeOf(best) ? file : best), null));
    }
    return assets;
  }
}

export function scan(distDir: string, options: ScanOptions = {}): PageWeightReport {
  const weigher = new PageWeigher(distDir, options);
  const htmlPaths = weigher.files.filter((f) => f.endsWith(".html")).sort();
  if (htmlPaths.length === 0) throw new NoBuiltPagesError(distDir);

  let externalSkipped = 0;
  let heaviest = 0;
  const problems: PageWeightProblem[] = [];
  /** dist-relative image file → pages referencing it. */
  const imagePages = new Map<string, Set<string>>();

  for (const htmlPath of htmlPaths) {
    const page = routeForDistPath(htmlPath);
    const refs = extractPageReferences(readFileSync(join(distDir, htmlPath), "utf-8"));
    const assets = weigher.weighAssets(htmlPath, refs);
    externalSkipped += assets.externalReferencesSkipped;
    for (const file of assets.images) {
      if (!imagePages.has(file)) imagePages.set(file, new Set());
      imagePages.get(file)!.add(page);
    }
    const bytes = weigher.sizeOf(htmlPath) + assets.bytes;
    heaviest = Math.max(heaviest, bytes);
    if (bytes > VERY_HEAVY_PAGE_BYTES) problems.push({ kind: "very-heavy-page", page, bytes });
    else if (bytes > HEAVY_PAGE_BYTES) problems.push({ kind: "heavy-page", page, bytes });
    options.onPage?.({ page, bytes, level: levelFor(bytes), shipsScript: refs.shipsScript });

    const undimensioned = refs.images.filter((image) => !image.hasDimensions);
    if (undimensioned.length > 0) {
      problems.push({
        kind: "img-missing-dimensions",
        page,
        count: undimensioned.length,
        examples: undimensioned
          .map((image) => image.src)
          .filter((src) => src !== "")
          .slice(0, 3),
      });
    }
  }

  const assetProblems: PageWeightProblem[] = [];
  for (const [file, pages] of imagePages) {
    if (NON_WEB_IMAGE_EXTENSIONS.has(extensionOf(file))) continue; // reported below, once
    const bytes = weigher.sizeOf(file);
    if (bytes > OVERSIZED_IMAGE_BYTES) {
      // The owner knows the picture, not the copy the build made of it.
      const original = originalOfCopy(file);
      const asset = original !== null && existsSync(join(distDir, original)) ? original : file;
      assetProblems.push({ kind: "oversized-image", asset: `/${asset}`, bytes, pages: [...pages].sort(compare) });
    }
  }
  // Non-web formats count wherever they sit in dist/, referenced or not — they ship either way.
  for (const file of weigher.files) {
    if (!NON_WEB_IMAGE_EXTENSIONS.has(extensionOf(file))) continue;
    assetProblems.push({
      kind: "non-web-image-format",
      asset: `/${file}`,
      bytes: weigher.sizeOf(file),
      pages: [...(imagePages.get(file) ?? [])].sort(compare),
    });
  }

  problems.sort((a, b) => compare(a.page ?? "", b.page ?? "") || compare(a.kind, b.kind));
  assetProblems.sort((a, b) => compare(a.asset ?? "", b.asset ?? "") || compare(a.kind, b.kind));
  return {
    version: 1,
    pagesScanned: htmlPaths.length,
    heaviestPageBytes: heaviest,
    externalReferencesSkipped: externalSkipped,
    problems: [...problems, ...assetProblems],
  };
}

function levelFor(bytes: number): PageWeightLevel {
  if (bytes > VERY_HEAVY_PAGE_BYTES) return "very-heavy";
  return bytes > HEAVY_PAGE_BYTES ? "heavy" : "ok";
}

/** Every page's weight, from the same scan as the audit, so the two can't disagree about a page. */
export function pageWeights(distDir: string, options: ScanOptions = {}): PageWeightList {
  const pages: PageWeight[] = [];
  scan(distDir, { ...options, onPage: (weight) => pages.push(weight) });
  pages.sort((a, b) => compare(a.page, b.page));
  return { version: 1, pages };
}

// ---------------------------------------------------------------------------
// Reporting
// ---------------------------------------------------------------------------

export function formatBytes(bytes: number): string {
  return bytes >= MB ? `${(bytes / MB).toFixed(1)} MB` : `${Math.round(bytes / KB)} KB`;
}

export function formatReport(report: PageWeightReport): string {
  const lines = [
    `Page-weight check: ${report.pagesScanned} page(s), heaviest ${formatBytes(report.heaviestPageBytes)}, ${report.problems.length} problem(s)` +
      (report.externalReferencesSkipped > 0 ? `; ${report.externalReferencesSkipped} off-site reference(s) not counted` : ""),
  ];
  for (const p of report.problems) {
    switch (p.kind) {
      case "very-heavy-page":
      case "heavy-page":
        lines.push(`  ✗ ${p.page}: ${formatBytes(p.bytes ?? 0)} total (${p.kind})`);
        break;
      case "oversized-image":
      case "non-web-image-format":
        lines.push(`  ✗ ${p.asset}: ${formatBytes(p.bytes ?? 0)} (${p.kind}), used on ${p.pages?.length ?? 0} page(s)`);
        break;
      case "img-missing-dimensions":
        lines.push(`  ✗ ${p.page}: ${p.count} image(s) without width/height`);
        break;
    }
  }
  if (report.problems.length === 0) lines.push("  ✓ every page is within its weight budget");
  return lines.join("\n");
}

export function exitCodeFor(report: PageWeightReport): number {
  return report.problems.some((p) => !INFO_KINDS.has(p.kind)) ? 1 : 0;
}

// ---------------------------------------------------------------------------
// Script entry — executed when run directly (not when imported by tests)
// ---------------------------------------------------------------------------

if (process.argv[1]?.endsWith("page-weight.ts")) {
  const wantJson = process.argv.slice(2).includes("--json");
  const wantPages = process.argv.slice(2).includes("--pages");
  const siteRoot = process.cwd();
  const distDir = join(siteRoot, "dist");
  try {
    if (!existsSync(distDir)) throw new NoBuiltPagesError(distDir);
    const { siteHosts } = collectSiteInputs(siteRoot, distDir);
    if (wantPages) {
      // Not `process.exit()`: a pipe can still be draining this line, which grows with the site.
      console.log(JSON.stringify(pageWeights(distDir, { siteHosts })));
    } else {
      const report = scan(distDir, { siteHosts });
      console.log(wantJson ? JSON.stringify(report, null, 2) : formatReport(report));
      process.exit(exitCodeFor(report));
    }
  } catch (err) {
    if (err instanceof NoBuiltPagesError) {
      console.error(`Page-weight check couldn't run: ${err.message}`);
      process.exit(2);
    }
    console.error("Page-weight check failed:", err);
    process.exit(2);
  }
}
