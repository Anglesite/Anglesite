/**
 * Which WebP copies an EmDash article's main picture is offered in (#2754).
 *
 * EmDash's image endpoint (`/_image`) makes the copies on request with the Worker's `IMAGES`
 * binding (Cloudflare Images), as it does for the pictures in an article's text. The original's
 * address stays the picture's `src`, so its `u-photo`, the feeds, the share image and the
 * Standard.site record don't change. `MainImage.astro` writes the markup.
 *
 * Cloudflare's other way, `/cdn-cgi/image/` addresses, isn't used: Cloudflare, not the Worker,
 * decides there what a visitor gets when a conversion fails, and only a real account can show it.
 *
 * Dependency-free on purpose: the template's `npm test` runs this with no EmDash install.
 */

/** The parts of an EmDash image field value that decide its copies. */
export interface StoredImage {
  src?: string;
  provider?: string;
  mimeType?: string;
  width?: number;
  height?: number;
  meta?: Record<string, unknown>;
}

/** The copies to offer for one picture, and the original's size in pixels. */
export interface ImageCopies {
  width: number;
  height: number;
  /** The copies' widths, smallest first. */
  widths: number[];
}

/**
 * The copies' widths: a phone, a phone or laptop with a sharper screen, and a large sharp screen.
 * Few on purpose. Cloudflare's free plan converts 5,000 pictures a month, and each width counts as
 * one. The article page and the article list use the same widths, so they share the copies.
 */
const COPY_WIDTHS = [640, 1280, 1920];
const LARGEST_COPY = COPY_WIDTHS[COPY_WIDTHS.length - 1];

/** The template's own `--content-width` (72rem): the widest that a page shows a picture. */
const CONTENT_WIDTH = 1152;

/** The keys EmDash's image endpoint reads (`SAFE_STORAGE_KEY` in `emdash`); it answers 404 for others. */
const ENDPOINT_KEY = /^[A-Za-z0-9._-]+$/;

/**
 * The storage key of a picture that can get copies, or `undefined` when only its original is shown:
 * a picture from another site, and any type but JPEG and PNG, which are the ones
 * `scripts/webp-copies.ts` converts for built pages.
 */
export function convertibleKey(image: StoredImage | undefined): string | undefined {
  if (!image || image.src || (image.provider ?? "local") !== "local") return undefined;
  // Without a storage key the address holds EmDash's media id, which only its file route resolves.
  const key = image.meta?.storageKey;
  if (typeof key !== "string" || !ENDPOINT_KEY.test(key)) return undefined;
  const convertible = image.mimeType ? /^image\/(?:jpeg|png)$/i.test(image.mimeType) : /\.(?:jpe?g|png)$/i.test(key);
  return convertible ? key : undefined;
}

/**
 * The copies to offer for `image`, or `undefined` when only its original is shown. That includes a
 * picture whose size isn't known: the browser couldn't tell which copy to load.
 */
export function imageCopies(image: StoredImage | undefined): ImageCopies | undefined {
  if (!image || convertibleKey(image) === undefined) return undefined;
  const { width, height } = image;
  if (!isPixels(width) || !isPixels(height)) return undefined;

  const largest = Math.min(width, LARGEST_COPY);
  // A copy nearly as wide as the largest one saves a visitor little, and would count as one more.
  const smaller = COPY_WIDTHS.filter((copy) => copy <= largest * 0.8);
  return { width, height, widths: [...smaller, largest] };
}

/** A picture's size in pixels, as EmDash's media library has it. */
export interface MediaSize {
  width: number | null;
  height: number | null;
}

/**
 * `article` with its main picture's size taken from `sizes` (by storage key), or removed when it
 * isn't there. The size saved in the article itself is from the day the article was saved, and
 * EmDash's "Replace" gives a picture a new file, of any shape, without changing the article.
 */
export function withImageSize<T extends { image?: StoredImage }>(article: T, sizes: ReadonlyMap<string, MediaSize>): T {
  if (!article.image) return article;
  const size = sizes.get(convertibleKey(article.image) ?? "");
  return { ...article, image: { ...article.image, width: size?.width ?? undefined, height: size?.height ?? undefined } };
}

/** The `sizes` for a picture `width` pixels wide, which `MainImage.astro` never shows wider than its column. */
export function imageSizes(width: number): string {
  const shown = Math.min(width, CONTENT_WIDTH);
  return `(min-width: ${shown}px) ${shown}px, 100vw`;
}

/**
 * Whether `@emdash-cms/cloudflare` at `version` sends the original when a conversion fails, for
 * example when the month's free conversions are used up. It does since 1.7.0. Before that the
 * visitor got an error, and so no picture. The app updates this file in a site before the owner
 * accepts the site's package updates, so an older one can still be installed.
 */
export function sendsOriginalOnFailure(version: string | undefined): boolean {
  const [major, minor] = (version ?? "").split(".").map(Number);
  return major > 1 || (major === 1 && minor >= 7);
}

function isPixels(value: number | undefined): value is number {
  return Number.isInteger(value) && (value as number) > 0;
}
