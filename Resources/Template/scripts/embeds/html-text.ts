/**
 * The text of a page from another site.
 *
 * `response.text()` reads every page as UTF-8, so an older page loses its quotes and accents. This
 * goes by the page instead, as a browser does (https://html.spec.whatwg.org/multipage/parsing.html#determining-the-character-encoding):
 * the byte order mark, the `Content-Type` header, the page's own name for its encoding, and last a
 * default. `TextDecoder` knows the labels and encodings of https://encoding.spec.whatwg.org. The app
 * has the same steps in `WebText.swift`.
 */
export function decodeHTML(bytes: Uint8Array, contentType: string | null): string {
  const named = markedEncoding(bytes)
    ?? supported(contentType?.match(/;\s*charset\s*=\s*"?([^";,\s]+)/i)?.[1])
    ?? pageEncoding(bytes);
  if (named !== undefined) return new TextDecoder(named).decode(bytes);
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    return new TextDecoder("windows-1252").decode(bytes);
  }
}

/** The encoding that a byte order mark names. */
function markedEncoding(bytes: Uint8Array): string | undefined {
  const [first, second, third] = bytes;
  if (first === 0xef && second === 0xbb && third === 0xbf) return "utf-8";
  if (first === 0xfe && second === 0xff) return "utf-16be";
  if (first === 0xff && second === 0xfe) return "utf-16le";
  return undefined;
}

/** An attribute: its name, then its value in double quotes, in single quotes, or in none. */
const ATTRIBUTE = /([^\s=/>"']+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+)))?/g;

/** The encoding that the page names in its head, or in the XML declaration at its start. */
function pageEncoding(bytes: Uint8Array): string | undefined {
  // One character for each byte: the names are ASCII in every encoding that can have them here.
  const page = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("latin1");
  const end = page.slice(1024).search(/<body|<\/head/i);
  const head = end < 0 ? page : page.slice(0, 1024 + end);
  // A comment matches as one piece, so an element inside it doesn't count.
  for (const [tag] of head.matchAll(/<!--[\s\S]*?(?:-->|$)|<meta[\s/][^>]*>/gi)) {
    if (tag.startsWith("<!--")) continue;
    const attributes = new Map<string, string>();
    for (const [, name = "", double, single, bare] of tag.slice(5).matchAll(ATTRIBUTE)) {
      const key = name.toLowerCase();
      if (!attributes.has(key)) attributes.set(key, double ?? single ?? bare ?? "");
    }
    const isContentType = attributes.get("http-equiv")?.toLowerCase() === "content-type";
    const label = attributes.get("charset")
      ?? (isContentType ? attributes.get("content")?.match(/charset\s*=\s*["']?([^"';\s]+)/i)?.[1] : undefined);
    const encoding = asciiEncoding(label);
    if (encoding !== undefined) return encoding;
  }
  return asciiEncoding(page.match(/^<\?xml[^>]*?encoding\s*=\s*["']([^"']+)["']/)?.[1]);
}

/** The encoding for a label that was readable as ASCII, so the page can't be UTF-16. */
function asciiEncoding(label: string | undefined): string | undefined {
  const encoding = supported(label);
  return encoding?.startsWith("utf-16") ? "utf-8" : encoding;
}

/** The encoding that a label means, or `undefined` when there is no such label. */
function supported(label: string | undefined): string | undefined {
  if (label === undefined) return undefined;
  try {
    return new TextDecoder(label).encoding;
  } catch {
    return undefined;
  }
}
