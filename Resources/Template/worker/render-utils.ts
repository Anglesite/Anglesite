/**
 * Small, dependency-free rendering helpers shared across the Worker's hand-rolled HTML responses
 * and mf2-JSON extraction. Extracted from `worker.ts` (rather than left there and imported back)
 * so modules like `reader-auth.ts`/`gated-content.ts` that `worker.ts` itself composes into
 * `ROUTES` can use them without an import cycle.
 */

export function escapeHTML(value: string): string {
  return value.replace(/[&<>"']/g, (character) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    "\"": "&quot;",
    "'": "&#39;",
  })[character] ?? character);
}

/**
 * Extracts a plain-text value from an mf2 `content` property entry. Microformats2-JSON — and
 * `@dwk/micropub`'s own accepted input shape — allows `content` to be either a plain string or a
 * rich-text object (`{ html, value }`); naively coercing the object form with `String(...)`
 * produces the literal `"[object Object]"`.
 */
export function extractMf2ContentString(raw: unknown): string {
  if (typeof raw === "string") return raw;
  if (raw && typeof raw === "object") {
    const obj = raw as { value?: unknown; html?: unknown };
    if (typeof obj.value === "string") return obj.value;
    // Standard Micropub JSON *create* shape for HTML content: { html } with no `value` key at
    // all — `value` only appears in mf2 read back off a rendered page, not in what a client
    // posts — so `html` is checked as a fallback, not just `value`.
    if (typeof obj.html === "string") return obj.html;
  }
  return "";
}

/**
 * An mf2 `content` entry as HTML, for a reader that takes only HTML (#1241): ActivityPub's `content`
 * is HTML, so plain text sent as it is loses its line breaks and shows `a < b` as broken markup.
 * `{ html }` is the author's own HTML and passes through. Plain text is escaped: a blank line starts
 * a paragraph, a line break stays one, and an `http(s)` address becomes a link.
 */
export function mf2ContentHTML(raw: unknown): string {
  const html = raw && typeof raw === "object" ? (raw as { html?: unknown }).html : undefined;
  if (typeof html === "string" && html.trim() !== "") return html;
  const text = extractMf2ContentString(raw).replace(/\r\n?/g, "\n").trim();
  if (text === "") return "";
  return text
    .split(/\n[ \t]*\n\s*/)
    .map((paragraph) => `<p>${linkedText(paragraph).replace(/\n/g, "<br>")}</p>`)
    .join("");
}

/** Escaped `text` with its `http(s)` addresses as links. Punctuation after an address isn't part of it. */
function linkedText(text: string): string {
  return text
    .split(/(https?:\/\/[^\s<>"']+)/i)
    // `split` with one group puts each match at an odd index.
    .map((part, index) => {
      const address = index % 2 === 1 ? withoutTrailingPunctuation(part) : "";
      if (!URL.canParse(address)) return escapeHTML(part);
      const escaped = escapeHTML(address);
      return `<a href="${escaped}">${escaped}</a>${escapeHTML(part.slice(address.length))}`;
    })
    .join("");
}

/** `address` up to its last character that isn't punctuation. A `)` that closes a `(` in it stays: `Swift_(bird)`. */
function withoutTrailingPunctuation(address: string): string {
  let unopened = address.split(")").length - address.split("(").length;
  let end = address.length;
  for (; end > 0 && ".,;:!?()[]{}".includes(address[end - 1]); end--) {
    if (address[end - 1] === ")" && unopened-- <= 0) break;
    if (address[end - 1] === "(") unopened++;
  }
  return address.slice(0, end);
}

/**
 * The address that an mf2 property such as `in-reply-to` names: a plain URL, or a cited post
 * (`{ type: ["h-cite"], properties: { url } }`, or `{ value }`). `undefined` if it isn't `http(s)`.
 */
export function extractMf2Url(raw: unknown): string | undefined {
  const cited = (raw ?? {}) as { value?: unknown; properties?: { url?: unknown } };
  const url = Array.isArray(cited.properties?.url) ? cited.properties.url[0] : cited.value;
  const value = typeof raw === "string" ? raw : url;
  return typeof value === "string" && URL.canParse(value) && /^https?:$/.test(new URL(value).protocol)
    ? value
    : undefined;
}

/** A photo attachment extracted from an mf2 `photo` property entry. */
export interface ExtractedPhoto {
  readonly url: string;
  readonly alt?: string;
}

/**
 * Extracts `{ url, alt? }` pairs from an mf2 `photo` property array — each entry is either a
 * plain URL string or the mf2 alt-text object shape `{ value, alt }`, mirroring
 * {@link extractMf2ContentString}'s tolerance for `content`'s two accepted shapes.
 */
export function extractMf2Photos(raw: unknown): ExtractedPhoto[] {
  if (!Array.isArray(raw)) return [];
  const photos: ExtractedPhoto[] = [];
  for (const entry of raw) {
    if (typeof entry === "string" && entry.length > 0) {
      photos.push({ url: entry });
      continue;
    }
    if (entry && typeof entry === "object") {
      const obj = entry as { value?: unknown; alt?: unknown };
      if (typeof obj.value === "string" && obj.value.length > 0) {
        photos.push(
          typeof obj.alt === "string" && obj.alt.length > 0
            ? { url: obj.value, alt: obj.alt }
            : { url: obj.value },
        );
      }
    }
  }
  return photos;
}

/**
 * File extension → image MIME type for the AS2 `mediaType` an `Image` attachment carries (#1770).
 * Deliberately small: only formats the app's own media pipeline or a phone upload can produce.
 * Anything else omits `mediaType` rather than guessing — see {@link imageMediaTypeForUrl}.
 */
const IMAGE_MEDIA_TYPES_BY_EXTENSION: Readonly<Record<string, string>> = {
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  png: "image/png",
  gif: "image/gif",
  webp: "image/webp",
  avif: "image/avif",
  heic: "image/heic",
};

/**
 * The image MIME type implied by a photo URL's path extension, or `undefined` when the extension
 * is missing or unrecognized (#1770).
 *
 * An mf2 `photo` value is a bare URL — the content type the Micropub media endpoint saw at upload
 * doesn't survive to fan-out time — so the extension is the only app-side signal. Consumers that
 * *require* `mediaType` (Pixelfed's inbox validator: `required|in(media_types)`) drop a Note whose
 * attachments lack it, while consumers that tolerate its absence (Mastodon, Misskey, Friendica)
 * sniff or HEAD-fetch the real type themselves — so a wrong guess is strictly worse than no field.
 * Only the URL's path is inspected: query and fragment can carry dotted tokens that aren't the
 * file's extension.
 */
export function imageMediaTypeForUrl(url: string): string | undefined {
  let path: string;
  try {
    path = new URL(url).pathname;
  } catch {
    // Relative or otherwise unparsable — strip query/fragment by hand and read the rest as a path.
    path = url.split(/[?#]/, 1)[0] ?? "";
  }
  const lastSegment = path.slice(path.lastIndexOf("/") + 1);
  const dot = lastSegment.lastIndexOf(".");
  if (dot < 0) return undefined;
  return IMAGE_MEDIA_TYPES_BY_EXTENSION[lastSegment.slice(dot + 1).toLowerCase()];
}

/**
 * Extracts the non-empty plain-string entries of an mf2 property array, dropping anything else
 * (rich-value objects, numbers, blanks). Used for flat IRI lists such as the restricted-post
 * fan-out's blind-recipient actor addresses, which — unlike `content`/`photo` — have no rich
 * object shape to accommodate.
 */
export function extractMf2StringList(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  return raw.filter((entry): entry is string => typeof entry === "string" && entry.length > 0);
}
