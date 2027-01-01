/**
 * The text of a page from another site.
 *
 * `response.text()` reads every page as UTF-8, so an older page loses its quotes and accents. This
 * goes by the page instead, as a browser does (https://html.spec.whatwg.org/multipage/parsing.html#determining-the-character-encoding):
 * the byte order mark, the `Content-Type` header, the page's own name for its encoding, and last a
 * default. The app has the same steps in `WebText.swift`.
 *
 * `TextDecoder` knows the labels and encodings of https://encoding.spec.whatwg.org, except a few that
 * Node doesn't have: `iso-8859-16`, and the labels of the old encodings that the standard doesn't let
 * anyone read, such as `iso-2022-kr`. A page in one of these gets the default.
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

/** The elements with only text up to their end tag. */
const TEXT_ELEMENTS: ReadonlySet<string> = new Set([
  "script", "style", "title", "textarea", "noscript", "noframes", "noembed", "iframe", "xmp",
]);

/**
 * The encoding that the page names in its head, or in the XML declaration at its start. A tag in a
 * script or in other text is not an element.
 */
function pageEncoding(bytes: Uint8Array): string | undefined {
  // One character for each byte: the names are ASCII in every encoding that can have them here.
  const page = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString("latin1");
  const lowercase = page.toLowerCase();
  let position = page.indexOf("<");
  while (position >= 0) {
    // Long enough for every start that this looks for.
    const start = lowercase.slice(position, position + 7);
    let end: number;
    if (start.startsWith("<!--")) {
      // The two hyphens of the start can also be the ones of the end, as in `<!-->`.
      end = page.indexOf("-->", position + 2);
      if (end < 0) break;
    } else if (position >= 1024 && (start.startsWith("<body") || start.startsWith("</head"))) {
      break;
    } else if (/^<\/?[a-z]/.test(start)) {
      const tag = attributes(page, position + 1);
      if (/^<meta[\t\n\f\r /]/.test(start)) {
        const encoding = metaEncoding(tag.attributes);
        if (encoding !== undefined) return encoding;
      }
      end = TEXT_ELEMENTS.has(tag.name) ? lowercase.indexOf(`</${tag.name}`, tag.end) : tag.end;
      if (end < 0) break;
    } else {
      end = /^<[!/?]/.test(start) ? page.indexOf(">", position) : position;
      if (end < 0) break;
    }
    position = page.indexOf("<", end + 1);
  }
  return asciiEncoding(page.match(/^<\?xml[^>]*?encoding\s*=\s*["']([^"'>]+)["']/)?.[1]);
}

/** The encoding that the attributes of a `<meta>` element name. */
function metaEncoding(attributes: ReadonlyMap<string, string>): string | undefined {
  if (attributes.has("charset")) return asciiEncoding(attributes.get("charset"));
  if (attributes.get("http-equiv")?.toLowerCase() !== "content-type") return undefined;
  return asciiEncoding(attributes.get("content")?.match(/charset\s*=\s*["']?([^"';\s]+)/i)?.[1]);
}

const SPACE = /[\t\n\f\r ]/;
const SPACE_OR_SLASH = /[\t\n\f\r /]/;

/**
 * The tag whose name starts at `start`: the name, the attributes, and the position of the `>` at its
 * end. A `>` in a quoted value is not the end. Each character is read once, also when the tag never ends.
 */
function attributes(page: string, start: number): { name: string; attributes: Map<string, string>; end: number } {
  const found = new Map<string, string>();
  let position = start;
  /** Moves on while there is a character and it passes `test`, and returns those characters. */
  const take = (test: (character: string) => boolean): string => {
    const from = position;
    while (position < page.length && test(page.charAt(position))) position += 1;
    return page.slice(from, position);
  };
  const tagName = take((character) => !SPACE_OR_SLASH.test(character) && character !== ">").toLowerCase();
  for (;;) {
    take((character) => SPACE_OR_SLASH.test(character));
    if (position >= page.length || page.charAt(position) === ">") return { name: tagName, attributes: found, end: position };
    const first = position;
    const name = take((character) =>
      !SPACE_OR_SLASH.test(character) && character !== ">" && (character !== "=" || position === first)).toLowerCase();
    take((character) => SPACE.test(character));
    let value = "";
    if (page.charAt(position) === "=") {
      position += 1;
      take((character) => SPACE.test(character));
      const quote = page.charAt(position);
      if (quote === "\"" || quote === "'") {
        position += 1;
        value = take((character) => character !== quote);
        // The page ended inside the value, so this isn't an attribute.
        if (position >= page.length) return { name: tagName, attributes: found, end: position };
        position += 1;
      } else {
        value = take((character) => !SPACE.test(character) && character !== ">");
      }
    }
    if (!found.has(name)) found.set(name, value);
  }
}

/** The encoding for a label in a page that was readable as ASCII, so the page can't be UTF-16. */
function asciiEncoding(label: string | undefined): string | undefined {
  if (label?.trim().toLowerCase() === "x-user-defined") return "windows-1252";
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
