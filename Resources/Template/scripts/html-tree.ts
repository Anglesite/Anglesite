/**
 * A light read of a built page: every element's start tag, with its place in the tree, without a
 * DOM library. `webp-copies.ts` (Anglesite #1997) uses it to find the pictures it may wrap and to
 * tell whether a stylesheet selects one by its position.
 *
 * It is a tokenizer with the parts of the HTML parser that decide who is whose parent: a tag's
 * attributes may hold a `>` in quotes; comments and the text of `<script>`, `<style>`, `<textarea>`
 * and `<title>` are skipped; tags the author may leave out (`</p>`, `</li>`, `<tbody>`, `<body>`)
 * are filled in. It doesn't repair misnested markup (`<b><i></b></i>`).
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
/** Start tags that close an open `<p>`. */
const CLOSES_P = new Set([
  "address", "article", "aside", "blockquote", "center", "dd", "details", "dialog", "dir", "div", "dl", "dt",
  "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr",
  "li", "main", "menu", "nav", "ol", "p", "pre", "search", "section", "summary", "table", "ul",
]);
/** Elements a `<p>` outside of is not closed from within. */
const P_SCOPE = new Set(["button", "caption", "marquee", "object", "svg", "td", "template", "th"]);
/** Start tags that close an open element of one of `closes`, looking no further out than `within`. */
const CLOSES_SIBLING: Record<string, { closes: string[]; within: string[] }> = {};
for (const [tags, closes, within] of [
  [["li"], ["li"], ["ul", "ol", "menu"]],
  [["dt", "dd"], ["dt", "dd"], ["dl"]],
  [["td", "th"], ["td", "th"], ["tr", "table"]],
  [["tr"], ["tr", "caption", "colgroup"], ["table"]],
  [["thead", "tbody", "tfoot"], ["thead", "tbody", "tfoot", "caption", "colgroup"], ["table"]],
  [["option"], ["option"], ["select", "datalist", "optgroup"]],
  [["optgroup"], ["option", "optgroup"], ["select"]],
  [["rt", "rp"], ["rt", "rp"], ["ruby"]],
]) {
  for (const tag of tags) CLOSES_SIBLING[tag] = { closes, within };
}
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

/** Every element written in `html`, in document order. */
export function pageElements(html: string): PageElement[] {
  const elements: PageElement[] = [];
  const open: PageElement[] = [];
  /** The last element seen under each parent (`null` is the top level). */
  const last = new Map<PageElement | null, PageElement>();
  const place = (tag: string, attributes: Map<string, string>, start: number, end: number): PageElement => {
    const parent = open.at(-1) ?? null;
    const element = { tag, attributes, parent, previous: last.get(parent) ?? null, start, end };
    last.set(parent, element);
    return element;
  };
  /** Adds an element that the browser makes but the page doesn't write. */
  const infer = (tag: string, at: number) => place(tag, new Map(), at, at);
  /** Closes the innermost open element that is one of `closes` and not outside one of `within`. */
  const closeOpen = (closes: Iterable<string>, within: Set<string>): boolean => {
    const tags = new Set(closes);
    for (let i = open.length - 1; i >= 0 && !within.has(open[i].tag); i -= 1) {
      if (!tags.has(open[i].tag)) continue;
      open.length = i;
      return true;
    }
    return false;
  };
  const hasBody = /<body\b/i.test(html);
  if (!hasBody) {
    // What the head would hold is counted as the body's too, which only adds siblings.
    open.push(infer("html", 0));
    open.push(infer("body", 0));
  }
  const tokens = new RegExp(TOKEN_PATTERN); // its own `lastIndex`
  for (let match = tokens.exec(html); match; match = tokens.exec(html)) {
    if (match[2] === undefined) continue; // a comment
    const tag = match[2].toLowerCase();
    if (!hasBody && (tag === "html" || tag === "head")) {
      if (tag === "html" && match[1] !== "/") open[0].attributes = parseAttributes(match[3]);
      continue;
    }
    if (match[1] === "/") {
      const outside = tag === "li" ? CLOSES_SIBLING.li.within : tag === "p" ? P_SCOPE : [];
      // `</p>` with no `<p>` open is an empty paragraph.
      if (!closeOpen([tag], new Set(outside)) && tag === "p") infer("p", match.index);
      continue;
    }
    if (CLOSES_P.has(tag)) closeOpen(["p"], P_SCOPE);
    const sibling = CLOSES_SIBLING[tag];
    if (sibling) while (closeOpen(sibling.closes, new Set(sibling.within)));
    if (tag === "tr" && open.at(-1)?.tag === "table") open.push(infer("tbody", match.index));
    const element = place(tag, parseAttributes(match[3]), match.index, tokens.lastIndex);
    elements.push(element);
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
