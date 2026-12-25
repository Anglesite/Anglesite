/**
 * A light read of a built page: every element's start tag, with its place in the tree, without a
 * DOM library. `webp-copies.ts` (Anglesite #1997) uses it to find the pictures it may wrap and to
 * tell whether a stylesheet selects one by its position.
 *
 * It is a tokenizer, not an HTML parser: a tag's attributes may hold a `>` in quotes, comments and
 * the text of `<script>`, `<style>`, `<textarea>` and `<title>` are skipped, and an end tag closes
 * the nearest open element of that name. End tags the author left out (`<p>`, `<li>`) are not
 * inferred, so such an element's later siblings read as its children.
 */

export interface PageElement {
  tag: string;
  /** Attribute names, lowercased, with their raw (still entity-encoded) value; the first of a repeated name. */
  attributes: Map<string, string>;
  parent: PageElement | null;
  /** The element right before this one under the same parent. */
  previous: PageElement | null;
  /** Where the start tag begins and ends in the page's HTML. */
  start: number;
  end: number;
}

const VOID_TAGS = new Set([
  "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
]);
const RAW_TEXT_TAGS = new Set(["script", "style", "textarea", "title"]);
/** A comment, or a tag with its attributes. The attribute part steps over quoted values whole. */
const TOKEN_PATTERN = /<!--[\s\S]*?-->|<(\/?)([a-zA-Z][^\s/>]*)((?:"[^"]*"|'[^']*'|[^>"'])*)>/g;
const ATTRIBUTE_PATTERN = /([^\s=/"'<>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g;

function parseAttributes(source: string): Map<string, string> {
  const attributes = new Map<string, string>();
  for (const match of source.matchAll(ATTRIBUTE_PATTERN)) {
    const name = match[1].toLowerCase();
    if (!attributes.has(name)) attributes.set(name, match[2] ?? match[3] ?? match[4] ?? "");
  }
  return attributes;
}

/** Every element in `html`, in document order. */
export function pageElements(html: string): PageElement[] {
  const elements: PageElement[] = [];
  const open: PageElement[] = [];
  /** The last element seen under each parent (`null` is the top level). */
  const last = new Map<PageElement | null, PageElement>();
  const tokens = new RegExp(TOKEN_PATTERN); // its own `lastIndex`
  for (let match = tokens.exec(html); match; match = tokens.exec(html)) {
    if (match[2] === undefined) continue; // a comment
    const tag = match[2].toLowerCase();
    if (match[1] === "/") {
      const index = open.findLastIndex((element) => element.tag === tag);
      if (index !== -1) open.length = index;
      continue;
    }
    const parent = open.at(-1) ?? null;
    const element: PageElement = {
      tag,
      attributes: parseAttributes(match[3]),
      parent,
      previous: last.get(parent) ?? null,
      start: match.index,
      end: tokens.lastIndex,
    };
    elements.push(element);
    last.set(parent, element);
    if (RAW_TEXT_TAGS.has(tag)) {
      // Skip to the end tag, so its text is never read as markup.
      const close = new RegExp(`</${tag}(?=[\\s/>])`, "gi");
      close.lastIndex = tokens.lastIndex;
      const found = close.exec(html);
      if (!found) break;
      tokens.lastIndex = found.index;
      open.push(element);
    } else if (!VOID_TAGS.has(tag) && !(inSvg(element) && /\/\s*$/.test(match[3]))) {
      open.push(element);
    }
  }
  return elements;
}

/** `<path/>` closes itself only inside SVG and MathML; in HTML the slash means nothing. */
function inSvg(element: PageElement): boolean {
  return closestTag(element, "svg") || closestTag(element, "math");
}

/** Whether `element` is, or sits inside, a `tag`. */
export function closestTag(element: PageElement, tag: string): boolean {
  for (let at: PageElement | null = element; at; at = at.parent) if (at.tag === tag) return true;
  return false;
}
