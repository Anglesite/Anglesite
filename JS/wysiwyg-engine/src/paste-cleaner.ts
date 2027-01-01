import { copiedFormula } from "./formula.js";
import { FORMAT_KINDS, appendReading, codeLines, rubyParts } from "./rich-text.js";
import type { FormatKind } from "./types.js";

/** What a paste can bring that a page's text can't hold. The note after the paste names it. */
export type Lost = "pictures" | "media" | "tables";

export interface CleanPaste {
  /** Paragraphs, headings, lists, quotes, code and lines, with nothing of the source's own look. */
  blocks: HTMLElement[];
  lost: ReadonlySet<Lost>;
}

const SKIPPED = "script, style, meta, link, title, head, template, noscript, input, select, textarea, option, rt, rp, rtc, [hidden]";
const PICTURES = "img, picture, svg, canvas";
const MEDIA = "video, audio, iframe, object, embed";
const BLOCKS =
  "address, article, aside, blockquote, center, dd, details, div, dl, dt, fieldset, figcaption, figure, footer, form, " +
  "h1, h2, h3, h4, h5, h6, header, hr, li, main, nav, ol, p, pre, section, summary, table, tbody, td, tfoot, th, thead, tr, ul";

interface Marks {
  formats: ReadonlySet<FormatKind>;
  href: string | null;
}

/** Where text goes now. */
interface Place {
  /** The block that gets new blocks: the paste itself, a quote, or `null` in a block that holds only
   *  text, such as a heading. */
  holder: ParentNode | null;
  /** The block that takes the next text, or `null` when that text starts a paragraph. */
  text: HTMLElement | null;
}

/**
 * Makes a page's own kind of blocks of copied HTML (#2831). Browsers, word processors and mail
 * programs copy their fonts, colors and layout too, and a page's look comes from its theme.
 *
 * The HTML is read in a document of its own, so nothing in it runs or loads.
 */
class PasteCleaner {
  readonly lost = new Set<Lost>();
  readonly root: DocumentFragment;
  #doc: Document;
  #hasTitle: boolean;

  constructor(doc: Document) {
    this.#doc = doc;
    this.root = doc.createDocumentFragment();
    this.#hasTitle = doc.querySelector("h1") !== null; // a page has one
  }

  read(html: string): void {
    const source = this.#doc.implementation.createHTMLDocument("");
    source.body.innerHTML = html;
    const place: Place = { holder: this.root, text: null };
    this.#children(source.body, { formats: new Set(), href: null }, place);
    this.#end(place);
  }

  #children(node: Node, marks: Marks, place: Place): void {
    for (const child of Array.from(node.childNodes)) {
      if (child.nodeType === 3 /* Node.TEXT_NODE */) this.#text(child.textContent ?? "", marks, place);
      else if (child.nodeType === 1 /* Node.ELEMENT_NODE */) this.#element(child as HTMLElement, marks, place);
    }
  }

  #element(el: HTMLElement, marks: Marks, place: Place): void {
    if (el.matches(SKIPPED) || el.style?.display === "none") return;
    if (el.matches(PICTURES)) {
      // A picture of one point is there to count readers.
      if (!(Number(el.getAttribute("width") ?? 2) <= 1)) this.lost.add("pictures");
      return;
    }
    if (el.matches(MEDIA)) {
      this.lost.add("media");
      return;
    }
    if (el.localName === "br") return this.#lineBreak(place);
    const formula = el.localName === "math" ? copiedFormula(el, this.#doc) : null;
    if (formula) return this.#inline(formula, marks, this.#textOf(place));
    if (el.localName === "ruby" && this.#ruby(el, marks, place)) return;
    if (!el.matches(BLOCKS)) return this.#children(el, this.#marksOf(el, marks), place);

    const tag = el.localName;
    if (tag === "table") return this.#table(el, marks, place);
    if ((tag === "ul" || tag === "ol") && this.#list(el, marks, place)) return;
    const loose: LooseItem | null = tag === "li" ? { tag: "ul", level: 1 } : wordListItem(el);
    if (loose && this.#looseItem(el, loose, marks, place)) return;
    const { holder } = place;
    this.#endLine(place);
    if (!holder && tag === "pre") {
      place.text?.append(...codeLines(codeText(el), this.#doc));
    } else if (!holder) {
      this.#children(el, marks, place);
    } else if (tag === "hr") {
      holder.append(this.#doc.createElement("hr"));
    } else if (tag === "blockquote") {
      const quote = this.#doc.createElement("blockquote");
      holder.append(quote);
      const inside: Place = { holder: quote, text: null };
      this.#children(el, marks, inside);
      this.#end(inside);
      if (!quote.hasChildNodes()) quote.remove();
    } else if (tag === "pre") {
      this.#code(el, holder);
    } else if (/^h[1-6]$/.test(tag)) {
      const heading = this.#doc.createElement(tag === "h1" && this.#hasTitle ? "h2" : tag);
      if (heading.localName === "h1") this.#hasTitle = true;
      holder.append(heading);
      const inside: Place = { holder: null, text: heading };
      // A heading is bold already.
      this.#children(el, { ...marks, formats: without(marks.formats, "strong") }, inside);
      for (const bold of Array.from(heading.querySelectorAll("strong"))) bold.replaceWith(...Array.from(bold.childNodes));
      this.#end(inside);
    } else {
      this.#children(el, this.#marksOf(el, marks), place);
    }
    this.#endLine(place);
  }

  /** The end of a line that isn't a line break: the next text starts a block, or a line in this one. */
  #endLine(place: Place): void {
    if (place.holder) this.#end(place);
    else if (place.text && !endsLine(place.text)) place.text.append(this.#doc.createElement("br"));
  }

  #end(place: Place): void {
    if (place.text) finish(place.text);
    if (place.holder) place.text = null;
  }

  #lineBreak(place: Place): void {
    const last = place.text?.lastChild;
    // Two line breaks are how many programs write a new paragraph.
    if (place.holder && last?.nodeName === "BR") {
      last.remove();
      this.#end(place);
    } else if (place.text) {
      place.text.append(this.#doc.createElement("br"));
    }
  }

  #text(raw: string, marks: Marks, place: Place): void {
    let text = raw.replace(/[ \t\n\r\f]+/g, " ").replace(/\u00a0(?= )|(?<= )\u00a0/g, "");
    if (!place.text || endsLine(place.text) || place.text.textContent?.endsWith(" ")) text = text.replace(/^ /, "");
    if (text === "" || (!place.text && text.trim() === "")) return;
    this.#inline(this.#doc.createTextNode(text), marks, this.#textOf(place));
  }

  /** A text with its readings. Returns `false` where it has none. */
  #ruby(el: HTMLElement, marks: Marks, place: Place): boolean {
    const ruby = this.#doc.createElement("ruby");
    for (const { nodes, value, brackets } of rubyParts(el)) {
      const part = this.#doc.createElement("p");
      const source = el.ownerDocument.createElement("span");
      source.append(...nodes);
      this.#children(source, { formats: new Set(), href: null }, { holder: null, text: part });
      if (part.textContent === "") continue;
      ruby.append(...Array.from(part.childNodes));
      appendReading(ruby, value.replace(/\s+/g, " ").trim(), brackets);
    }
    if (!ruby.hasChildNodes()) return false;
    this.#inline(ruby, marks, this.#textOf(place));
    return true;
  }

  /** The block that the next text goes in. */
  #textOf(place: Place): HTMLElement {
    if (!place.text) {
      place.text = this.#doc.createElement("p");
      place.holder?.append(place.text);
    }
    return place.text;
  }

  #inline(content: Node, marks: Marks, block: HTMLElement): void {
    let node = content;
    const tags = [...(marks.href !== null ? ["a"] : []), ...FORMAT_KINDS.filter((kind) => marks.formats.has(kind))];
    for (const tag of tags.reverse()) {
      const format = this.#doc.createElement(tag);
      if (tag === "a") format.setAttribute("href", marks.href!);
      format.append(node);
      node = format;
    }
    append(block, node);
  }

  #code(el: HTMLElement, holder: ParentNode): void {
    const text = codeText(el);
    if (text === "") return;
    const pre = this.#doc.createElement("pre");
    const code = this.#doc.createElement("code");
    code.textContent = text;
    pre.append(code);
    holder.append(pre);
  }

  /** Returns `false` where a list can't go, such as in a heading. */
  #list(el: HTMLElement, marks: Marks, place: Place): boolean {
    const item = place.text?.localName === "li" ? place.text : null;
    if (!place.holder && !item) return false;
    this.#endLine(place);
    if (item) finish(item);
    const list = this.#doc.createElement(el.localName === "ol" ? "ol" : "ul");
    (place.holder ?? item)!.append(list);
    this.#items(el, list, marks);
    if (!list.hasChildNodes()) list.remove();
    return true;
  }

  #items(el: HTMLElement, list: HTMLElement, marks: Marks): void {
    for (const child of Array.from(el.childNodes)) {
      if (child.nodeType === 8 /* Node.COMMENT_NODE */) continue;
      const name = child.nodeName.toLowerCase();
      if (name === "ul" || name === "ol") {
        // Some programs put a list in a list next to its item, and not in it.
        const last = list.lastElementChild ?? list.appendChild(this.#doc.createElement("li"));
        this.#list(child as HTMLElement, marks, { holder: null, text: last as HTMLElement });
      } else if (child.textContent?.trim() || name === "li") {
        const item = this.#doc.createElement("li");
        list.append(item);
        const inside: Place = { holder: null, text: item };
        if (name === "li") this.#children(child, this.#marksOf(child as HTMLElement, marks), inside);
        else if (child.nodeType === 1) this.#element(child as HTMLElement, marks, inside);
        else this.#text(child.textContent ?? "", marks, inside);
        const inner = Array.from(item.children).filter((part) => part.matches("ul, ol"));
        for (const part of inner) part.replaceWith(this.#doc.createElement("br"));
        finish(item);
        item.append(...inner); // after the text, as the page's own items have them
        this.#end(inside);
        if (item.textContent === "" && !item.querySelector("li")) item.remove();
      }
    }
  }

  /** An item with no list around it goes in the list just before it, or in a new one: at `level` 2, in
   *  the last item of that list, and so on. */
  #looseItem(el: HTMLElement, { tag, level }: LooseItem, marks: Marks, place: Place): boolean {
    if (!place.holder) return false;
    this.#end(place);
    const listAtEnd = (parent: ParentNode): Element | null => {
      const last = parent.lastElementChild;
      return last?.matches("ul, ol") ? last : null;
    };
    let holder: ParentNode = place.holder;
    for (let i = 1; i < level && listAtEnd(holder)?.lastElementChild; i++) holder = listAtEnd(holder)!.lastElementChild!;
    const last = listAtEnd(holder);
    const list = last?.localName === tag ? (last as HTMLElement) : this.#doc.createElement(tag);
    const around = el.ownerDocument.createElement(tag);
    const item = el.ownerDocument.createElement("li");
    item.append(...Array.from(el.cloneNode(true).childNodes));
    around.append(item);
    this.#items(around, list, marks);
    if (list !== last && list.hasChildNodes()) holder.append(list);
    return true;
  }

  /** Keeps a table's words: each row is a line. A table with one cell in a row is only layout. */
  #table(el: HTMLElement, marks: Marks, place: Place): void {
    const rows = Array.from(el.querySelectorAll("tr")).filter((row) => row.closest("table") === el);
    const isLayout = el.getAttribute("role") === "presentation" || el.querySelector("table") !== null || rows.every((row) => row.children.length < 2);
    if (isLayout) {
      for (const cell of rows.flatMap((row) => Array.from(row.children))) {
        this.#endLine(place);
        this.#children(cell, marks, place);
      }
    } else {
      this.lost.add("tables");
      if (el.querySelector(PICTURES)) this.lost.add("pictures");
      for (const row of rows) {
        this.#endLine(place);
        const cells = Array.from(row.children, (cell) => {
          for (const part of Array.from(cell.querySelectorAll(`br, ${BLOCKS}`))) {
            part.before(" ");
            part.after(" ");
          }
          return (cell.textContent ?? "").replace(/\s+/g, " ").trim();
        });
        this.#text(cells.filter((cell) => cell !== "").join(" | "), marks, place);
      }
    }
    this.#endLine(place);
  }

  /** The formats of `el` added to `marks`. A style counts for more than the tag: Google Docs puts all
   *  that it copies in a `<b>` that isn't bold. */
  #marksOf(el: HTMLElement, marks: Marks): Marks {
    const { fontWeight = "", fontStyle = "" } = el.style ?? {};
    const isBold = /^(bold|bolder|[6-9]\d\d)$/.test(fontWeight) || (!/^(normal|lighter|[1-5]\d\d)$/.test(fontWeight) && (marks.formats.has("strong") || el.matches("b, strong")));
    const isItalic = /^(italic|oblique)/.test(fontStyle) || (fontStyle !== "normal" && (marks.formats.has("em") || el.matches("i, em")));
    const formats = without(marks.formats, "strong", "em");
    if (isBold) formats.add("strong");
    if (isItalic) formats.add("em");
    const own = { tt: "code", strike: "s" }[el.localName] ?? el.localName;
    if (!["strong", "b", "em", "i"].includes(own) && (FORMAT_KINDS as readonly string[]).includes(own)) formats.add(own as FormatKind);
    return {
      formats,
      href: (el.localName === "a" && this.#address(el.getAttribute("href") ?? "")) || marks.href,
    };
  }

  /** The address of a pasted link, or `null` for one that isn't safe, or that says nothing without the
   *  page that it was on. A link copied from this site has the address of the preview, so it becomes
   *  one that also works when the site is published. */
  #address(href: string): string | null {
    if (!/^(https?|mailto|tel|sms):/i.test(href.trim())) return null;
    const { origin } = this.#doc.location ?? {};
    try {
      const url = new URL(href);
      return url.origin === origin && url.protocol.startsWith("http") ? url.pathname + url.search + url.hash : href.trim();
    } catch {
      return null;
    }
  }
}

function without(formats: ReadonlySet<FormatKind>, ...kinds: FormatKind[]): Set<FormatKind> {
  return new Set([...formats].filter((format) => !kinds.includes(format)));
}

interface LooseItem {
  tag: "ul" | "ol";
  level: number;
}

/** The kind of list that a paragraph from Word is an item of. Word writes the bullet as text. */
function wordListItem(el: HTMLElement): LooseItem | null {
  const [, name] = /mso-list:(?!\s*Ignore)([^;]*)/i.exec(el.getAttribute("style") ?? "") ?? [];
  if (el.localName !== "p" || name === undefined) return null;
  const mark = Array.from(el.querySelectorAll<HTMLElement>("[style]")).find((part) => /mso-list:\s*Ignore/i.test(part.getAttribute("style")!));
  const isNumber = /^\s*\(?\w{1,3}[.)]/.test(mark?.textContent ?? "");
  mark?.remove();
  return { tag: isNumber ? "ol" : "ul", level: Number(/level(\d)/i.exec(name)?.[1] ?? 1) };
}

/** The text of a copied code block, without the empty lines at its end. */
function codeText(pre: HTMLElement): string {
  const copy = pre.cloneNode(true) as HTMLElement;
  for (const lineBreak of Array.from(copy.querySelectorAll("br"))) lineBreak.replaceWith("\n");
  return (copy.textContent ?? "").replace(/^\n|\s+$/g, "");
}

const endsLine = (el: HTMLElement): boolean => !el.lastChild || el.lastChild.nodeName === "BR";

/** Adds `node` to the end of `parent`: into the same format, when that is what the text ends in. */
function append(parent: Node, node: Node): void {
  const last = parent.lastChild;
  if (last?.nodeType === 3 && node.nodeType === 3) {
    last.textContent += node.textContent ?? "";
  } else if (last instanceof Element && node instanceof Element && !["math", "ruby"].includes(node.localName) && last.localName === node.localName && last.getAttribute("href") === node.getAttribute("href")) {
    for (const child of Array.from(node.childNodes)) append(last, child);
  } else {
    parent.appendChild(node);
  }
}

/** Takes the space and the line breaks off the end, and a paragraph with nothing in it off the page. */
function finish(el: HTMLElement): void {
  const trim = (node: Node): void => {
    const last = node.lastChild;
    if (!last) return;
    if (last.nodeName === "BR") last.remove();
    else if (last.nodeType === 3) {
      const text = (last.textContent ?? "").replace(/[ \u00a0]+$/, "");
      if (text !== "") last.textContent = text;
      else last.remove();
      if (text !== "") return;
    } else if (!(last as Element).matches("ul, ol, math")) {
      trim(last);
      if (last.hasChildNodes()) return;
      last.remove();
    } else return;
    trim(node);
  };
  trim(el);
  if (el.localName !== "li" && !el.hasChildNodes()) el.remove();
}

/** The blocks that `html` is, for a paste into `doc`. */
export function cleanHtml(html: string, doc: Document = document): CleanPaste {
  const cleaner = new PasteCleaner(doc);
  cleaner.read(html);
  return { blocks: Array.from(cleaner.root.children) as HTMLElement[], lost: cleaner.lost };
}

/** Plain text as paragraphs. An empty line is what separates them, where there is one, and a line end
 *  is then a line break. */
export function cleanText(text: string, doc: Document = document): CleanPaste {
  const lines = text.replace(/\r\n?/g, "\n").trim();
  const blocks = lines.split(/\n[ \t]*\n\s*/).length > 1 ? lines.split(/\n[ \t]*\n\s*/) : lines.split("\n");
  return {
    lost: new Set(),
    blocks: blocks.filter((block) => block.trim() !== "").map((block) => {
      const p = doc.createElement("p");
      block.split("\n").forEach((line, i) => {
        if (i > 0) p.append(doc.createElement("br"));
        if (line.trim() !== "") p.append(line.trim());
      });
      return p;
    }),
  };
}
