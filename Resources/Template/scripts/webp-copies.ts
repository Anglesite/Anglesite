/**
 * WebP copies of the site's pictures, made when the site builds (Anglesite #1997).
 *
 * A picture under `public/` is published as it is, usually as a JPEG or PNG. After the build, this
 * writes a WebP copy beside each one a built page shows (`photo.jpg` → `photo.jpg.webp`) and offers
 * it to the browser:
 *
 *     <picture style="display:contents"><source srcset="/images/photo.jpg.webp" type="image/webp"><img src="/images/photo.jpg" …></picture>
 *
 * The `<img>` and its file don't change, so a browser without WebP, a feed reader and a share card
 * still get the original. Only `dist/` changes, never the site's source or the preview.
 *
 * macOS has no WebP encoder, so the copies can't be made when a picture is dropped on a page
 * (`ImageOptimizer`). `sharp` makes them: it isn't a dependency of the site, but Astro installs it
 * for its own pictures. Astro lists it as optional, so a site can be without it; the build then
 * says so and publishes the originals alone. No failure here ever fails the build.
 *
 * Left as they are:
 * - a picture whose copy would save less than a tenth, or less than 2 KB;
 * - GIFs, SVGs, pictures that are WebP or AVIF already, animated PNGs, and what WebP can't hold:
 *   16-bit PNGs, and the extra brightness of HDR photos;
 * - an `<img>` that already offers a choice (`srcset`, or inside a `<picture>`);
 * - an `<img>` that a stylesheet selects by its position (`figure > img`): the `<picture>` around
 *   it would stop the rule from matching (`position-selectors.ts`);
 * - an `<img>` that a microformat takes its photo from without a `u-photo` class, for the same
 *   reason;
 * - pictures from other sites, CSS backgrounds, and pages rendered on request (an EmDash site's
 *   articles), which aren't in the build.
 *
 * Two ways to opt out: `WEBP_COPIES=off` in `.site-config` for the whole site, and `data-no-webp`
 * on one `<img>`, for example one whose `src` a script changes.
 *
 * Copies are cached by the picture's content in Astro's cache directory, so a picture is encoded
 * once and not on every build.
 */
import { createHash, randomUUID } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { availableParallelism } from "node:os";
import { join } from "node:path";
import { OutputIndex, classify, resolvePath, urlPathForDistPath, walkFiles } from "./broken-links.ts";
import { closestTag, pageElements, type PageElement } from "./html-tree.ts";
import { positionSelectors, styledByPosition, type Selector } from "./position-selectors.ts";

/** A copy must be at least this much smaller than its original, in both ways, to be worth a file. */
const MIN_SAVING_RATIO = 0.1;
const MIN_SAVING_BYTES = 2048;
/** Part of every cache key: change it when the encoding below changes. */
const ENCODING = "1";
const COPY_SUFFIX = ".webp";
/** An `@import`, with its address in quotes, in `url()` or both. */
const IMPORT_PATTERN = /@import\s+(?:url\(\s*)?(?:"([^"]*)"|'([^']*)'|([^\s"');]+))/gi;
const CONVERTED_EXTENSION = /\.(?:jpe?g|png)$/i;

/** The part of `sharp` used here. Its own types aren't imported: a site may not have the package. */
interface SharpImage {
  metadata(): Promise<{ space?: string; channels?: number; depth?: string; xmp?: Uint8Array }>;
  rotate(): SharpImage;
  keepIccProfile(): SharpImage;
  /** Missing from the `sharp` that sites on an older Astro have. */
  keepXmp?(): SharpImage;
  webp(options: { quality?: number; lossless?: boolean }): SharpImage;
  toBuffer(): Promise<Uint8Array>;
}
export type Sharp = (input: Uint8Array) => SharpImage;

export interface WebpCopiesOptions {
  /** The built public files. */
  distDir: string;
  /** Where encoded copies are kept between builds. */
  cacheDir: string;
  /** Hosts treated as this site, so a picture written with the site's full address counts. */
  siteHosts?: Set<string>;
  log?: { info(message: string): void; warn(message: string): void };
  /** Loads the encoder; tests replace it. */
  loadSharp?: () => Sharp;
}

export interface WebpCopiesResult {
  /** `dist`-relative pictures that got a copy. */
  copied: string[];
  /** `dist`-relative pages that offer at least one. */
  pages: string[];
  bytesSaved: number;
}

/**
 * The `dist`-relative original that `file` is a WebP copy of, or `null`. Whether that original
 * exists is the caller's to check.
 */
export function originalOfCopy(file: string): string | null {
  if (!file.endsWith(COPY_SUFFIX)) return null;
  const original = file.slice(0, -COPY_SUFFIX.length);
  return CONVERTED_EXTENSION.test(original) ? original : null;
}

/** Astro's own `sharp`, found from Astro, so it doesn't matter where the package manager put it. */
function astroSharp(): Sharp {
  const fromSite = createRequire(import.meta.url);
  return createRequire(fromSite.resolve("astro/package.json"))("sharp") as Sharp;
}

// ---------------------------------------------------------------------------
// Encoding
// ---------------------------------------------------------------------------

/** Whether a PNG is animated: its animation chunk comes before the first image data. */
function isAnimatedPng(bytes: Buffer): boolean {
  const animation = bytes.indexOf("acTL");
  return animation !== -1 && animation < bytes.indexOf("IDAT");
}

/** Whether a photo carries an HDR gain map (Ultra HDR, ISO 21496-1 or Apple's own), which WebP can't hold. */
function hasGainMap(bytes: Buffer): boolean {
  return ["hdrgm:", "urn:iso:std:iso:ts:21496", "HDRGainMap"].some((marker) => bytes.includes(marker));
}

/** The WebP bytes for a picture, or `null` when it should stay as it is. */
async function encode(bytes: Buffer, sharp: Sharp): Promise<Uint8Array | null> {
  const jpeg = bytes.subarray(0, 3).equals(Buffer.from([0xff, 0xd8, 0xff]));
  const png = bytes.subarray(0, 4).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47]));
  if (!(jpeg && !hasGainMap(bytes)) && !(png && !isAnimatedPng(bytes))) return null;

  const { space, channels = 0, depth, xmp } = await sharp(bytes).metadata();
  if (depth === "ushort") return null;
  // `rotate()` applies the photo's own orientation, which the copy doesn't carry.
  let image = sharp(bytes).rotate();
  // A profile describes the color space it came with. Only an RGB picture stays in its own;
  // `sharp` converts the others to sRGB.
  if (space === "srgb" && channels >= 3) image = image.keepIccProfile();
  // XMP is where the app writes a picture's license (`LicenseMetadataEmbedder`). It can also hold
  // the place a photo was taken, which a copy must not repeat.
  if (xmp && !Buffer.from(xmp).includes("GPS")) image = image.keepXmp?.() ?? image;
  // A PNG is usually a screenshot, a drawing or a logo, so its copy keeps every pixel.
  const copy = await image.webp(png ? { lossless: true } : { quality: 80 }).toBuffer();
  const saving = bytes.length - copy.length;
  return saving >= MIN_SAVING_BYTES && saving >= bytes.length * MIN_SAVING_RATIO ? copy : null;
}

/**
 * Encoded copies kept between builds, by the original's content. An empty file records a picture
 * that is better left as it is. Two builds can share the directory (a publish and an audit), so an
 * entry is written whole, and one that another build removed is made again.
 */
class CopyCache {
  private readonly used = new Set<string>();

  constructor(private readonly directory: string) {}

  async copyOf(bytes: Buffer, make: () => Promise<Uint8Array | null>): Promise<Uint8Array | null> {
    const name = `${createHash("sha256").update(ENCODING).update(bytes).digest("hex")}.webp`;
    this.used.add(name);
    const path = join(this.directory, name);
    try {
      const cached = readFileSync(path);
      return cached.length > 0 ? cached : null;
    } catch {
      // Not cached yet.
    }
    const copy = await make();
    try {
      mkdirSync(this.directory, { recursive: true });
      const partial = `${path}.${randomUUID()}`;
      writeFileSync(partial, copy ?? new Uint8Array());
      renameSync(partial, path);
    } catch {
      // A cache that can't be written only costs the next build time.
    }
    return copy;
  }

  /** Removes what this build didn't use, so pictures the site dropped don't pile up. */
  prune(): void {
    try {
      for (const name of readdirSync(this.directory)) {
        if (!this.used.has(name)) rmSync(join(this.directory, name), { force: true });
      }
    } catch {
      // No cache directory: nothing to remove.
    }
  }
}

// ---------------------------------------------------------------------------
// Pages
// ---------------------------------------------------------------------------

/**
 * Whether a microformat may take `img` as its photo from where it sits. Without a `u-photo`, an
 * h-card's photo is its only child image (or its only child's), and a `<picture>` in between hides it.
 */
function isImpliedPhoto(img: PageElement): boolean {
  const has = (element: PageElement | null | undefined, name: RegExp) => name.test(element?.attributes.get("class") ?? "");
  const root = /(?:^|\s)h-[a-z]/;
  return !has(img, /(?:^|\s)u-[a-z]/) && (has(img.parent, root) || has(img.parent?.parent, root));
}

/** One `<img>` that may be offered a copy. */
interface Candidate {
  element: PageElement;
  /** The picture's `dist`-relative file. */
  file: string;
}

interface Stylesheet {
  selectors: Selector[];
  /** The addresses it imports, as written. */
  imports: string[];
}

function readStylesheet(css: string): Stylesheet {
  const imports = [...css.matchAll(IMPORT_PATTERN)].map((match) => match[1] ?? match[2] ?? match[3]);
  return { selectors: positionSelectors(css), imports };
}

class Site {
  private readonly index: OutputIndex;
  private readonly stylesheets = new Map<string, Stylesheet>();

  constructor(
    private readonly distDir: string,
    readonly files: string[],
    private readonly siteHosts: Set<string>,
  ) {
    this.index = new OutputIndex(files);
  }

  /** The `dist`-relative file `reference` names on the page at `page`, or `null`. */
  private resolve(reference: string, page: string): string | null {
    const target = classify(reference, this.siteHosts);
    if (target.kind !== "internal" || target.path === "") return null;
    return this.index.servedFile(resolvePath(target.path, urlPathForDistPath(page)));
  }

  /**
   * The selectors that a stylesheet link on `from` (a page, or another stylesheet) brings, with
   * those of the stylesheets it imports. One from another site is left out: the site's CSP
   * (`style-src 'self'`) blocks it.
   */
  private linked(reference: string, from: string, seen: Set<string>): Selector[] {
    const file = this.resolve(reference, from);
    if (file === null || seen.has(file)) return [];
    seen.add(file);
    let sheet = this.stylesheets.get(file);
    if (!sheet) {
      sheet = readStylesheet(readFileSync(join(this.distDir, file), "utf-8"));
      this.stylesheets.set(file, sheet);
    }
    return this.applied(sheet, file, seen);
  }

  private applied({ selectors, imports }: Stylesheet, from: string, seen: Set<string>): Selector[] {
    return [...selectors, ...imports.flatMap((reference) => this.linked(reference, from, seen))];
  }

  /** The pictures on a page that may be offered a copy. */
  candidates(page: string, html: string): Candidate[] {
    if (!/<img\b/i.test(html)) return [];
    const elements = pageElements(html);
    const candidates: Candidate[] = [];
    for (const element of elements) {
      const { attributes } = element;
      if (element.tag !== "img" || attributes.has("srcset") || attributes.has("data-no-webp")) continue;
      if (closestTag(element, "picture") || closestTag(element, "svg") || isImpliedPhoto(element)) continue;
      const file = this.resolve(attributes.get("src") ?? "", page);
      if (file !== null && CONVERTED_EXTENSION.test(file)) candidates.push({ element, file });
    }
    if (candidates.length === 0) return [];

    const selectors: Selector[] = [];
    const seen = new Set<string>();
    for (const { tag, attributes, end } of elements) {
      if (tag === "style") {
        const css = html.slice(end, html.toLowerCase().indexOf("</style", end));
        selectors.push(...this.applied(readStylesheet(css), page, seen));
      } else if (tag === "link" && /\bstylesheet\b/i.test(attributes.get("rel") ?? "")) {
        selectors.push(...this.linked(attributes.get("href") ?? "", page, seen));
      }
    }
    return candidates.filter(({ element }) => !styledByPosition(element, selectors));
  }
}

/** The copy's address as a `srcset` holds it: the `src` as written, plus the suffix. */
function copyAddress(src: string): string {
  const [, path, rest] = /^([^?#]*)(.*)$/s.exec(src.trim())!;
  // A space ends an address in `srcset`, and a comma ends a candidate.
  return `${path}${COPY_SUFFIX}${rest}`.replace(/\s/g, "%20").replaceAll(",", "%2C").replaceAll('"', "&quot;");
}

/** `html` with a `<picture>` around each of `candidates` that has a copy. */
function offerCopies(html: string, candidates: Candidate[], copied: Set<string>): string {
  let out = "";
  let from = 0;
  for (const { element, file } of candidates) {
    if (!copied.has(file)) continue;
    const srcset = copyAddress(element.attributes.get("src") ?? "");
    out += html.slice(from, element.start);
    // `display: contents` leaves the layout to the <img>, as if the <picture> weren't there. The
    // site's CSP allows inline styles.
    out += `<picture style="display:contents"><source srcset="${srcset}" type="image/webp">`;
    out += `${html.slice(element.start, element.end)}</picture>`;
    from = element.end;
  }
  return out + html.slice(from);
}

async function inParallel<T>(items: T[], work: (item: T) => Promise<void>): Promise<void> {
  const queue = items.values();
  const worker = async () => {
    for (const item of queue) await work(item);
  };
  await Promise.all(Array.from({ length: Math.min(4, availableParallelism()) }, worker));
}

/** Writes the copies into `distDir` and offers them on its pages. Never throws. */
export async function writeWebpCopies(options: WebpCopiesOptions): Promise<WebpCopiesResult> {
  const { distDir, log = console } = options;
  const result: WebpCopiesResult = { copied: [], pages: [], bytesSaved: 0 };
  try {
    const site = new Site(distDir, walkFiles(distDir), options.siteHosts ?? new Set());
    const pages = new Map<string, Candidate[]>();
    for (const page of site.files.filter((file) => file.endsWith(".html"))) {
      const candidates = site.candidates(page, readFileSync(join(distDir, page), "utf-8"));
      if (candidates.length > 0) pages.set(page, candidates);
    }
    const pictures = [...new Set([...pages.values()].flat().map((candidate) => candidate.file))].sort();
    if (pictures.length === 0) return result;

    let sharp: Sharp;
    try {
      sharp = (options.loadSharp ?? astroSharp)();
    } catch (err) {
      log.warn(`No WebP copies of the site's pictures were made, because sharp isn't installed: ${err}`);
      return result;
    }

    const cache = new CopyCache(options.cacheDir);
    const copied = new Set<string>();
    await inParallel(pictures, async (file) => {
      try {
        // The owner may already have a file of that name.
        if (existsSync(join(distDir, file + COPY_SUFFIX))) return;
        const bytes = readFileSync(join(distDir, file));
        const copy = await cache.copyOf(bytes, () => encode(bytes, sharp));
        if (!copy) return;
        writeFileSync(join(distDir, file + COPY_SUFFIX), copy);
        copied.add(file);
        result.bytesSaved += bytes.length - copy.length;
      } catch (err) {
        log.warn(`${file} has no WebP copy, so visitors get the original: ${err}`);
      }
    });
    cache.prune();

    for (const [page, candidates] of pages) {
      if (!candidates.some((candidate) => copied.has(candidate.file))) continue;
      const path = join(distDir, page);
      writeFileSync(path, offerCopies(readFileSync(path, "utf-8"), candidates, copied));
      result.pages.push(page);
    }
    result.copied = [...copied].sort();
    log.info(
      `Made WebP copies of ${copied.size} of ${pictures.length} picture(s), ${Math.round(result.bytesSaved / 1024)} KB smaller in all.`,
    );
  } catch (err) {
    log.warn(`Stopped making WebP copies of the site's pictures: ${err}`);
  }
  return result;
}
