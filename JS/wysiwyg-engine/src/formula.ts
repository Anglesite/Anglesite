import type { BlockModel, RichTextRun } from "./types.js";
import { BLOCK_ID_ATTR } from "./hit-test.js";

/**
 * MathML formulas in a page's text. A formula is one object there, as a picture is in a document: the
 * owner selects it, goes past it with the arrow keys and deletes it, and no caret goes in it.
 *
 * The page's file keeps each formula as its author wrote it. What a browser makes of that source isn't
 * the same text, and Astro's preview adds attributes to it, so each `<math>` on the page has its source
 * from the model in an attribute (`markFormulas`).
 *
 * While a text is edited, each formula in it is in a holder that can't be edited. A browser shows no
 * caret next to such an element when there is no text there, so the holder also gets an invisible
 * character (`FILLER`) on a side with no text. Neither of the two is ever in the text that is saved.
 */

/** What stands for a formula in the text of a run: Unicode's sign for an object in a text. */
export const FORMULA_TEXT = "\ufffc";

const SOURCE_ATTR = "data-anglesite-mathml";
const HOLDER_TAG = "anglesite-formula";
/** A zero-width no-break space. It has no use in a page's own text. */
const FILLER = "\ufeff";

const isText = (node: Node | null): node is Text => node?.nodeType === 3; /* Node.TEXT_NODE */
const isHolder = (node: Node | null): node is HTMLElement => (node as Element | null)?.localName === HOLDER_TAG;

/** `text` without the characters that only keep a place for the caret. */
export const withoutFiller = (text: string): string => text.replaceAll(FILLER, "");

/** Text in HTML and in an Astro page, where a brace starts an expression. */
const escapeBraces = (html: string): string => html.replaceAll("{", "&#123;").replaceAll("}", "&#125;");

/** The `<math>` elements in `root`, and not those in another one. */
export function formulasIn(root: ParentNode): Element[] {
  return Array.from(root.querySelectorAll("math")).filter((math) => !math.parentElement?.closest("math"));
}

/** The source of `math`: the one from the page's file, or else what the browser has, in the form that an
 *  Astro page can hold. */
export function formulaSource(math: Element): string {
  const source = math.getAttribute(SOURCE_ATTR);
  if (source !== null) return source;
  const copy = math.cloneNode(true) as Element;
  for (const el of [copy, ...Array.from(copy.querySelectorAll("*"))]) {
    for (const { name } of Array.from(el.attributes)) {
      if (name.startsWith("data-astro-") || name === BLOCK_ID_ATTR) el.removeAttribute(name);
    }
  }
  return escapeBraces(copy.outerHTML);
}

/** A `<math>` for `source`, which is one whole `<math>` element. `null` for anything else. */
export function createFormula(source: string, doc: Document): Element | null {
  // In a document of its own, nothing runs or loads.
  const { head, body } = new DOMParser().parseFromString(source, "text/html");
  const [math] = Array.from(body.childNodes);
  if (head.childNodes.length > 0 || body.childNodes.length !== 1 || (math as Element).localName !== "math") return null;
  (math as Element).setAttribute(SOURCE_ATTR, source);
  return doc.importNode(math as Element, true);
}

const MATHML_ELEMENTS = new Set([
  "math", "annotation", "maction", "menclose", "merror", "mfrac", "mi", "mmultiscripts", "mn", "mo", "mover", "mpadded", "mphantom",
  "mprescripts", "mroot", "mrow", "ms", "mspace", "msqrt", "mstyle", "msub", "msubsup", "msup", "mtable", "mtd", "mtext", "mtr",
  "munder", "munderover", "none", "semantics",
]);

/** A tag of MathML with its attributes, or text. */
const PART = /<(\/?)([a-z]+)((?:\s+[a-z][\w:-]*(?:\s*=\s*(?:"[^"<]*"|'[^'<]*'|[^\s"'<>=`]+))?)*)\s*\/?>|[^<]+/giy;
/** An attribute that can run or load something. */
const ACTIVE = /^on|href$|^src$|^style$/i;

/** Whether `source` is one `<math>` element with only MathML in it, and nothing that runs or loads. */
function isPlainSource(source: string): boolean {
  if (!/^<math[\s>]/i.test(source) || source.search(/<\/math\s*>/i) !== source.lastIndexOf("</")) return false;
  PART.lastIndex = 0;
  let end = 0;
  for (let part = PART.exec(source); part; part = PART.exec(source)) {
    end = PART.lastIndex;
    const [, , tag, attributes] = part;
    if (tag === undefined) continue;
    const names = (attributes ?? "").replace(/=\s*(?:"[^"]*"|'[^']*'|\S+)/g, " ").trim().split(/\s+/);
    if (!MATHML_ELEMENTS.has(tag.toLowerCase()) || names.some((name) => ACTIVE.test(name))) return false;
  }
  return end === source.length && source.endsWith(">");
}

/**
 * The formula in copied HTML, when it is one that this editor put there. Any page can write the same
 * attribute, and its text goes into the owner's page, so both that text and the element must be only MathML
 * that can't run or load anything. The text isn't read as HTML here.
 */
export function copiedFormula(math: Element, doc: Document): Element | null {
  const source = math.getAttribute(SOURCE_ATTR);
  if (source === null || !isPlainSource(source)) return null;
  const copy = math.cloneNode(true) as Element;
  for (const el of [copy, ...Array.from(copy.querySelectorAll("*"))]) {
    if (!MATHML_ELEMENTS.has(el.localName) || el.namespaceURI !== "http://www.w3.org/1998/Math/MathML") return null;
    // Safari puts a `style` on each element of a copy, and the preview its own attributes.
    for (const { name } of Array.from(el.attributes)) {
      if (ACTIVE.test(name) || /^(?:class|data-.*)$/i.test(name)) el.removeAttribute(name);
    }
  }
  copy.setAttribute(SOURCE_ATTR, source);
  return doc.importNode(copy, true);
}

/** The sources of the formulas in `runs`, in order. */
function sourcesIn(runs: RichTextRun[]): string[] {
  return runs.flatMap((run) => (run.kind === "math" ? [run.value ?? ""] : sourcesIn(run.children ?? [])));
}

/** Gives each `<math>` in `el` its source from `runs`. Where the page has another number of them, a
 *  plugin of the site changed them, and nothing says which is which. */
function markSources(el: Element, runs: RichTextRun[]): void {
  const sources = sourcesIn(runs);
  if (sources.length === 0) return;
  const own = formulasIn(el).filter((math) => {
    const list = math.closest("ul, ol"); // the items of a list in a list item are blocks of their own
    return math.closest(`[${BLOCK_ID_ATTR}]`) === el && !(list && el.contains(list));
  });
  if (own.length !== sources.length) return;
  own.forEach((math, i) => {
    // One that has its source keeps it: the owner can have moved it since the model was made.
    if (!math.hasAttribute(SOURCE_ATTR)) math.setAttribute(SOURCE_ATTR, sources[i]!);
  });
}

/** Gives each formula on the page its source. Call it each time the page or the model is new. */
export function markFormulas(model: BlockModel, root: ParentNode): void {
  for (const el of Array.from(root.querySelectorAll(`[${BLOCK_ID_ATTR}]`))) {
    const block = model.blocks[el.getAttribute(BLOCK_ID_ATTR) ?? ""];
    if (block?.richText) markSources(el, block.richText);
  }
}

/** Takes the sources off the page again. */
export function unmarkFormulas(root: ParentNode): void {
  for (const math of Array.from(root.querySelectorAll(`[${SOURCE_ATTR}]`))) math.removeAttribute(SOURCE_ATTR);
}

/** Puts each formula in `root` in a holder, for an edit of the text around it. */
export function holdFormulas(root: HTMLElement | DocumentFragment): void {
  for (const math of formulasIn(root)) {
    if (isHolder(math.parentNode)) continue;
    const holder = math.ownerDocument.createElement(HOLDER_TAG);
    holder.contentEditable = "false";
    // A click or a drag takes all of it. A line of its own needs a box that can hold it.
    holder.style.cssText = `-webkit-user-select: all; user-select: all; display: ${isOnOwnLine(math) ? "block" : "inline"};`;
    math.replaceWith(holder);
    holder.append(math);
  }
  keepCaretPlaces(root);
}

const isOnOwnLine = (math: Element): boolean => math.getAttribute("display")?.toLowerCase() === "block";

/** Gives each formula in a line of text a place for the caret on its two sides. One on a line of its own
 *  has none, because that place would be a new line on the page; the arrow keys make it
 *  (`caretBeside`). */
export function keepCaretPlaces(root: ParentNode): void {
  for (const holder of Array.from(root.querySelectorAll<HTMLElement>(HOLDER_TAG))) {
    if (isOnOwnLine(holder.firstElementChild ?? holder)) continue;
    for (const back of [true, false]) textBeside(holder, back);
  }
}

/** The text right before (`back`) or after `holder`, which is a new one with only `FILLER` when there is
 *  none. */
function textBeside(holder: HTMLElement, back: boolean): Text {
  const beside = back ? holder.previousSibling : holder.nextSibling;
  if (isText(beside) && beside.data !== "") return beside;
  const filler = holder.ownerDocument.createTextNode(FILLER);
  if (back) holder.before(filler);
  else holder.after(filler);
  return filler;
}

/** Ends what `holdFormulas` did. */
export function releaseFormulas(root: HTMLElement): void {
  for (const holder of Array.from(root.querySelectorAll(HOLDER_TAG))) holder.replaceWith(...Array.from(holder.childNodes));
  const walker = root.ownerDocument.createTreeWalker(root, 4 /* NodeFilter.SHOW_TEXT */);
  const fillers: Text[] = [];
  while (walker.nextNode()) if ((walker.currentNode as Text).data.includes(FILLER)) fillers.push(walker.currentNode as Text);
  for (const text of fillers) {
    text.data = withoutFiller(text.data);
    if (text.data === "") text.remove();
  }
}

/** The held formula that `node` is, or is in. */
export function formulaAround(node: Node | null): HTMLElement | null {
  const el = node?.nodeType === 1 /* Node.ELEMENT_NODE */ ? (node as Element) : node?.parentElement;
  return el?.closest<HTMLElement>(HOLDER_TAG) ?? null;
}

/** Moves the ends of `range` out of the formulas that they are in, so that it has all of each one. Returns
 *  `range`. */
export function growOverFormulas(range: Range): Range {
  const first = formulaAround(range.startContainer);
  const last = formulaAround(range.endContainer);
  if (first) range.setStartBefore(first);
  if (last) range.setEndAfter(last);
  return range;
}

/** The held formula right before (`back`) or after the place `offset` in `container`. */
export function formulaBeside(root: HTMLElement, container: Node, offset: number, back: boolean): HTMLElement | null {
  if (isText(container) && withoutFiller(back ? container.data.slice(0, offset) : container.data.slice(offset)) !== "") return null;
  let node: Node | null = isText(container) ? null : (container.childNodes[back ? offset - 1 : offset] ?? null);
  let at: Node = container;
  for (;;) {
    while (!node) {
      if (at === root) return null;
      node = back ? at.previousSibling : at.nextSibling;
      if (!node) at = at.parentNode!;
    }
    if (isHolder(node)) return node;
    const inner: Node | null = back ? node.lastChild : node.firstChild;
    if (inner) {
      node = inner;
      continue;
    }
    if (!isText(node) || withoutFiller(node.data) !== "") return null;
    at = node;
    node = null;
  }
}

/** The formula that `range` has, and nothing else. */
export function selectedFormula(root: HTMLElement, range: Range): HTMLElement | null {
  if (range.collapsed) return null;
  const whole = growOverFormulas(range.cloneRange());
  const formula = formulaBeside(root, whole.startContainer, whole.startOffset, false);
  return formula && formula === formulaBeside(root, whole.endContainer, whole.endOffset, true) ? formula : null;
}

/** Selects all of `formula`. */
export function selectFormula(formula: HTMLElement): void {
  const range = formula.ownerDocument.createRange();
  range.selectNode(formula);
  select(range);
}

/** Puts the caret before (`back`) or after `formula`. */
export function caretBeside(formula: HTMLElement, back: boolean): void {
  const text = textBeside(formula, back);
  const range = formula.ownerDocument.createRange();
  const isFiller = text.data.startsWith(FILLER) && !back;
  range.setStart(text, back ? text.length : isFiller ? 1 : 0);
  range.collapse(true);
  select(range);
}

function select(range: Range): void {
  const selection = range.startContainer.ownerDocument?.getSelection();
  selection?.removeAllRanges();
  selection?.addRange(range);
}
