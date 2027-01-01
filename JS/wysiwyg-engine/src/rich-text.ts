import type { FormatKind, RichTextRun, ValueKind } from "./types.js";
import type { BlockId } from "./types.js";
import type { WysiwygEngine, EngineEvent } from "./engine.js";
import { findBlockElement } from "./selection.js";
import {
  FORMULA_TEXT, caretBeside, createFormula, formulaAround, formulaBeside, formulaSource, growOverFormulas, holdFormulas, keepCaretPlaces, markFormulas,
  releaseFormulas, selectFormula, selectedFormula, withoutFiller,
} from "./formula.js";

export type { FormatKind, ValueKind } from "./types.js";

/** Every format, in the order that the page's file has them in when a text has more than one, outermost
 *  first (`MARKS` in the sidecar's `text-run-edit.mjs`). */
export const FORMAT_KINDS: readonly FormatKind[] = [
  "bdi", "bdo-ltr", "bdo-rtl", "ins", "del", "strong", "b", "em", "i", "u", "s", "mark", "small", "q", "cite", "dfn", "abbr", "code", "kbd", "samp", "var", "sup", "sub",
];

/** The formats that Copy Style copies: those in Format ▸ Font. What is in Phrase says what a text is, such
 *  as a citation, and that is no style. */
export const STYLE_KINDS: readonly FormatKind[] = ["strong", "em", "u", "s", "mark", "small", "sup", "sub"];

/** The format that `el` gives its text. `null` for any other element. */
export function formatOf(el: Element): FormatKind | null {
  const kind = el.localName === "bdo" ? `bdo-${el.getAttribute("dir")?.toLowerCase()}` : el.localName;
  return (FORMAT_KINDS as readonly string[]).includes(kind) ? (kind as FormatKind) : null;
}

function createFormat(kind: FormatKind, doc: Document): HTMLElement {
  if (!kind.startsWith("bdo-")) return doc.createElement(kind);
  const el = doc.createElement("bdo");
  el.dir = kind.slice(4);
  return el;
}

/** The reading over or beside the text of a `<ruby>`, and the brackets around it for old browsers. */
const isReading = (node: Node): boolean => node.nodeName === "RT" || node.nodeName === "RP";

/** A part of the text of a `<ruby>`, and the reading over it. */
export interface RubyReading {
  text: string;
  value: string;
}

export interface RubyPart {
  nodes: ChildNode[];
  value: string;
  brackets?: [string, string];
}

/** The parts of a `<ruby>`: each `<rt>` is the reading of the text right before it
 *  (https://html.spec.whatwg.org/multipage/text-level-semantics.html#the-ruby-element). None when it has no
 *  `<rt>`. */
export function rubyParts(ruby: Element): RubyPart[] {
  const parts: RubyPart[] = [];
  let nodes: ChildNode[] = [];
  let bracket: string | null = null;
  let previous = "";
  for (const node of Array.from(ruby.childNodes)) {
    const text = node.textContent ?? "";
    const last = parts[parts.length - 1];
    if (node.nodeName === "RP") {
      if (previous === "RT" && bracket !== null && last) last.brackets = [bracket, text];
      bracket = previous === "RT" ? null : text;
    } else if (node.nodeName !== "RT") {
      nodes.push(node);
    } else if (nodes.length === 0 && last) {
      last.value += text; // a second reading of the same text
    } else {
      parts.push({ nodes, value: text });
      nodes = [];
    }
    previous = node.nodeName;
  }
  if (parts.length > 0 && nodes.length > 0) parts.push({ nodes, value: "" });
  return parts;
}

const textOf = (nodes: ChildNode[]): string => nodes.map((node) => node.textContent ?? "").join("");

/** What `el` has as its value: a date, or the reading of a `<ruby>`. */
function valueOf(el: Element): string {
  if (el.localName === "time") return el.getAttribute("datetime") ?? "";
  return rubyParts(el).map(({ value }) => value).join("");
}

function setValue(el: HTMLElement, value: string): void {
  if (el.localName === "ruby") setReadings(el, [{ text: textOf(Array.from(el.childNodes).filter((node) => !isReading(node))), value }]);
  else if (value === "") el.removeAttribute("datetime");
  else el.setAttribute("datetime", value);
}

/** Puts each of `readings` over its part of the text of `ruby`. The formats of the text stay, and so do
 *  the brackets that the readings had. */
function setReadings(ruby: HTMLElement, readings: RubyReading[]): void {
  const doc = ruby.ownerDocument;
  const before = rubyParts(ruby);
  for (const node of Array.from(ruby.childNodes).filter(isReading)) node.remove();
  const rest = doc.createElement("span");
  rest.append(...Array.from(ruby.childNodes));
  rest.normalize();
  readings.forEach(({ text, value }, i) => {
    if (i < readings.length - 1) ruby.append(takeText(rest, text.length));
    else ruby.append(...Array.from(rest.childNodes));
    appendReading(ruby, value, (before.length === readings.length ? before[i] : before[0])?.brackets);
  });
  ruby.contentEditable = "false";
}

/** Ends a part of the text of `ruby` with its reading. */
export function appendReading(ruby: Element, value: string, brackets?: [string, string]): void {
  const element = (tag: string, text: string): HTMLElement => {
    const el = ruby.ownerDocument.createElement(tag);
    el.textContent = text;
    return el;
  };
  const reading = element("rt", value);
  ruby.append(...(brackets ? [element("rp", brackets[0]), reading, element("rp", brackets[1])] : [reading]));
}

/** Takes the first `length` characters out of `el`, with the formats around them. */
function takeText(el: HTMLElement, length: number): DocumentFragment {
  const range = el.ownerDocument.createRange();
  range.setStart(el, 0);
  const walker = el.ownerDocument.createTreeWalker(el, 4 /* NodeFilter.SHOW_TEXT */);
  let left = length;
  for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) {
    if (left < text.length) {
      range.setEnd(text, left);
      break;
    }
    left -= text.length;
    // Not at the end inside the format: that would leave an empty one.
    let end: Node = text;
    while (end.parentNode !== el && end === end.parentNode!.lastChild) end = end.parentNode!;
    range.setEndAfter(end);
    if (left === 0) break;
  }
  return range.extractContents();
}

/** The characters of `text` as the reader counts them, for a reading over each. A space goes with the
 *  character before it. */
export function charactersOf(text: string): string[] {
  const characters: string[] = [];
  for (const { segment } of new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(text)) {
    if (characters.length > 0 && (segment.trim() === "" || characters[0]!.trim() === "")) characters[characters.length - 1] += segment;
    else characters.push(segment);
  }
  return characters;
}

/** Moves the ends of `range` out of a `<ruby>`, whose text and readings belong together. */
function growOverRuby(range: Range, root: Element): void {
  const rubyAround = (node: Node): Element | null => {
    const ruby = (node.nodeType === 1 /* Node.ELEMENT_NODE */ ? (node as Element) : node.parentElement)?.closest("ruby");
    return ruby && ruby !== root && root.contains(ruby) ? ruby : null;
  };
  const start = rubyAround(range.startContainer);
  const end = range.collapsed ? start : rubyAround(range.endContainer);
  if (start) range.setStartBefore(start);
  if (end) range.setEndAfter(end);
}

/** Leaves the text of a `<time>` or a `<ruby>`, without its value. */
function takeValueOff(el: HTMLElement): void {
  for (const node of Array.from(el.childNodes).filter(isReading)) node.remove();
  unwrapElement(el);
}

/** The `<time>` or the `<ruby>` that `range` is in, or that it has in it. */
export function valueElement(range: Range, kind: ValueKind, root: Element): HTMLElement | null {
  const inside = range.collapsed ? undefined
    : Array.from(root.querySelectorAll<HTMLElement>(kind)).find((el) => range.intersectsNode(el) && range.toString() !== "");
  return findAncestorTag(range.commonAncestorContainer, kind, root) ?? inside ?? null;
}

/**
 * Serializes a contenteditable element's live DOM into the honest-runs vocabulary (spec §4): only
 * links, the elements in `FORMAT_KINDS`, formulas and line breaks ever survive as anything but text. Anything else the browser's
 * contenteditable implementation might inject — a stray `<div>` from a paste, a styled `<span>` —
 * is not represented; its text content flattens into the surrounding run. This is the structural
 * backstop for roundtrip honesty, independent of how careful the editing UI upstream is.
 *
 * Composing two recognized formats (bold containing italic, etc.) nests one recognized tag inside
 * another — that nesting is preserved via `RichTextRun.children`, not flattened. `text` on a
 * composed run still carries the full flattened content, so a consumer that ignores `children`
 * gets a reasonable plain-text fallback rather than nothing.
 *
 * A line break is a run of its own: `{ kind: "break", text: "\n" }`. A `<br>` is one, and so is the
 * start of a new block, such as a `<div>` or `<p>` that a paste brought (#2831). A `<br>` at the very
 * end is dropped, because browsers add one there. `keepLastBreak` keeps it: the page had its own.
 */
export function runsFromElement(el: Element, { keepLastBreak = false } = {}): RichTextRun[] {
  return separateRubies(readRuns(withPlainBreaks(el, keepLastBreak)));
}

/** Says of each `<ruby>` right after one with the same reading that it is another one. */
function separateRubies(runs: RichTextRun[], before: { reading?: string } = {}): RichTextRun[] {
  for (const run of runs) {
    if (run.kind === "ruby") {
      if (!run.start && run.value === before.reading) run.start = "ruby";
      before.reading = run.value ?? "";
    } else if (run.children) {
      separateRubies(run.children, before);
    } else {
      delete before.reading;
    }
  }
  return runs;
}

/** Whether the last thing in `runs` is a line break, inside a format or not. */
export function endsWithBreak(runs: RichTextRun[]): boolean {
  const last = runs[runs.length - 1];
  if (last === undefined) return false;
  return last.kind === "break" || endsWithBreak(last.children ?? []);
}

/** Whether `a` and `b` are the same text with the same formats. A model from the host has its fields in
 *  any order, so their JSON doesn't say. */
export function sameRuns(a: RichTextRun[], b: RichTextRun[]): boolean {
  return a.length === b.length && a.every((run, i) => {
    const other = b[i]!;
    return run.kind === other.kind && run.text === other.text && (run.href ?? "") === (other.href ?? "") &&
      (run.value ?? "") === (other.value ?? "") && run.start === other.start &&
      JSON.stringify(run.brackets) === JSON.stringify(other.brackets) &&
      sameRuns(run.children ?? [], other.children ?? []);
  });
}

/**
 * The text of `runs` as the reader sees it: a newline for each line break and nowhere else. A line
 * wrap in the page's source is only a space there.
 */
export function plainText(runs: RichTextRun[]): string {
  const raw = (run: RichTextRun): string =>
    run.kind === "break" ? "\n" : run.kind === "wbr" ? "" : run.children ? run.children.map(raw).join("") : run.text.replace(/[ \t\n\r\f]+/g, " ");
  const lines = runs.map(raw).join("").replace(/ {2,}/g, " ").split("\n");
  // The page doesn't show a space next to a line break.
  const last = lines.length - 1;
  return lines
    .map((line, i) => line.slice(i > 0 && line.startsWith(" ") ? 1 : 0))
    .map((line, i) => (i < last && line.endsWith(" ") ? line.slice(0, -1) : line))
    .join("\n");
}

/**
 * The runs of a whole block, as an op sends them: `runsFromElement` without the spaces at the two
 * ends, which the page doesn't show. The host trims them too, and Undo needs each edit to put back
 * exactly what the source held (#2831). A space the owner just typed stays on the page, and goes
 * out with the next word.
 *
 * Lists in a list item are blocks of their own, so they aren't in its runs.
 *
 * In code, spaces and lines count. Only the empty lines at its end go.
 */
export function blockRuns(el: Element, options: { keepLastBreak?: boolean } = {}): RichTextRun[] {
  if (el.localName === "pre") return trimEnd(readRuns(withNewlines(el)), "end");
  const runs = runsFromElement(withoutLists(el), options);
  return trimEnd(trimEnd(runs, "start"), "end");
}

/** `el`, with a newline for each `<br>`. A copy, unless there is none. */
function withNewlines<T extends Element | DocumentFragment>(el: T): T {
  if (!el.querySelector("br")) return el;
  const copy = el.cloneNode(true) as T;
  for (const lineBreak of Array.from(copy.querySelectorAll("br"))) lineBreak.replaceWith("\n");
  copy.normalize();
  return copy;
}

/** The text of a part of a code block, with a newline for each line break. */
export function visibleText(part: DocumentFragment): string {
  return withNewlines(part).textContent ?? "";
}

/** The `<code>` that holds all the text of a code block. `null` when there is none, or text beside it. */
export function codeOf(pre: Element): HTMLElement | null {
  const code = Array.from(pre.children).find((child) => child.localName === "code") as HTMLElement | undefined;
  if (!code) return null;
  for (let node = pre.firstChild; node; node = node.nextSibling) {
    if (node === code || node.nodeName === "BR" || node.nodeType === 8 /* Node.COMMENT_NODE */) continue;
    // The empty lines at the end aren't text.
    const isBefore = (node.compareDocumentPosition(code) & 4) /* Node.DOCUMENT_POSITION_FOLLOWING */ !== 0;
    if (node.nodeType === 1 /* Node.ELEMENT_NODE */ || (isBefore ? node.textContent !== "" : node.textContent?.trim() !== "")) return null;
  }
  return code;
}

/** Whether the code block holds only text, with no links or formats in it. */
export function isPlainCode(pre: Element): boolean {
  return !pre.querySelector(":not(code, br)") && pre.querySelectorAll("code").length <= 1;
}

/** Lines of code for a text such as a list item, where only a line break and these spaces show. */
export function codeLines(text: string, doc: Document): Node[] {
  return text.trimEnd().split("\n").flatMap((line, i) => {
    const code = doc.createElement("code");
    code.append(line.trimEnd().replace(/^[ \t]+/, (indent) => "\u00a0".repeat(indent.replaceAll("\t", "  ").length)));
    return [...(i > 0 ? [doc.createElement("br")] : []), ...(code.textContent === "" ? [] : [code])];
  });
}

/** Makes `text` all that is in the code block. An empty one keeps a line open for the caret. */
export function fillCode(pre: HTMLElement, text: string): void {
  const code = pre.ownerDocument.createElement("code");
  code.append(text === "" ? pre.ownerDocument.createElement("br") : text);
  pre.replaceChildren(code);
}

/** The runs of a code block that has only `text` in it. */
export function codeRuns(text: string): RichTextRun[] {
  const code = text.trimEnd();
  return code === "" ? [] : [{ kind: "code", text: code }];
}

/** The lists in a list item. They come after its text. */
export function listsIn(el: Element): HTMLElement[] {
  return el.localName === "li" ? (Array.from(el.children).filter((child) => child.matches("ul, ol")) as HTMLElement[]) : [];
}

function withoutLists(el: Element): Element {
  if (listsIn(el).length === 0) return el;
  const copy = el.cloneNode(true) as Element;
  for (const list of listsIn(copy)) list.remove();
  return copy;
}

/** Around the text of a list item with lists in it, while that text is edited: the lists must not be
 *  editable with it, or Select All and a key would delete them. No style of the page names it. */
const TEXT_TAG = "anglesite-text";

/** The element to edit the text of `block` in. */
function openText(block: HTMLElement): HTMLElement {
  const [list] = listsIn(block);
  if (!list) return block;
  const text = block.ownerDocument.createElement(TEXT_TAG);
  while (block.firstChild && block.firstChild !== list) text.append(block.firstChild);
  block.prepend(text);
  return text;
}

function closeText(el: HTMLElement): void {
  if (el.localName === TEXT_TAG) el.replaceWith(...Array.from(el.childNodes));
}

function trimEnd(runs: RichTextRun[], end: "start" | "end"): RichTextRun[] {
  const at = end === "start" ? 0 : runs.length - 1;
  const run = runs[at];
  if (!run || run.kind === "break" || run.kind === "wbr") return runs;
  let trimmed: RichTextRun;
  if (run.children) {
    const children = trimEnd(run.children, end);
    trimmed = { ...run, text: children.map((child) => child.text).join(""), children };
  } else {
    // Also a non-breaking space, which is what a browser puts in for a space typed at the end.
    trimmed = { ...run, text: end === "start" ? run.text.trimStart() : run.text.trimEnd() };
  }
  const rest = runs.filter((_, i) => i !== at);
  if (trimmed.text === "") return trimEnd(rest, end);
  return end === "start" ? [trimmed, ...rest] : [...rest, trimmed];
}

const BLOCK_SELECTOR =
  "address, article, aside, blockquote, dd, div, dl, dt, figcaption, figure, footer, h1, h2, h3, h4, h5, h6, " +
  "header, hr, li, main, nav, ol, p, pre, section, table, td, th, tr, ul";

/**
 * `el` itself when it holds no line break. Otherwise a copy in which each `<br>` is a break the
 * reader sees, and each place where a block starts or ends between two lines has a `<br>` too. A
 * `<br>` at the end of a block shows nothing (browsers put one in an empty line to keep it open),
 * so the last one goes, unless `keepLastBreak`. The live page isn't touched: that would move the caret.
 */
function withPlainBreaks(el: Element, keepLastBreak: boolean): Element {
  if (el.querySelector(`br, ${BLOCK_SELECTOR}`) === null) return el;
  const copy = el.cloneNode(true) as Element;
  let lineHasText = false;
  let blockEnded = false;
  let lastBreak: Element | null = null;
  const startLineBefore = (node: ChildNode): void => {
    if (blockEnded) node.before(copy.ownerDocument.createElement("br"));
    blockEnded = false;
  };
  const edgeOfBlock = (): void => {
    if (lineHasText) blockEnded = true;
    lineHasText = false;
  };
  const visit = (node: Node): void => {
    for (const child of Array.from(node.childNodes)) {
      if (child.nodeType === Node.TEXT_NODE) {
        // Not `trim()`: a line with only a non-breaking space in it is an empty line that shows.
        if (/^[ \t\n\r\f]*$/.test(child.textContent ?? "")) continue;
        startLineBefore(child);
        lineHasText = true;
        lastBreak = null;
      } else if (child.nodeType === Node.ELEMENT_NODE) {
        const element = child as Element;
        if (element.matches("br")) {
          startLineBefore(child);
          lineHasText = false;
          lastBreak = element;
          continue;
        }
        const isBlock = element.matches(BLOCK_SELECTOR);
        if (isBlock) edgeOfBlock();
        visit(child);
        if (isBlock) edgeOfBlock();
      }
    }
  };
  visit(copy);
  if (!keepLastBreak) (lastBreak as Element | null)?.remove();
  return copy;
}

function readRuns(el: Element): RichTextRun[] {
  return mergeAdjacentTextRuns(Array.from(el.childNodes).flatMap(runsFromNode));
}

function runsFromNode(node: ChildNode): RichTextRun[] {
  if (node.nodeType === Node.TEXT_NODE) {
    const text = withoutFiller(node.textContent ?? "");
    return text.length > 0 ? [{ kind: "text", text }] : [];
  }
  if (node.nodeType !== Node.ELEMENT_NODE) return [];

  const el = node as Element;
  const tag = el.tagName.toLowerCase();
  if (tag === "br") return [{ kind: "break", text: "\n" }];
  if (tag === "wbr") return [{ kind: "wbr", text: "\u200b" }];
  if (tag === "math") return [{ kind: "math", text: FORMULA_TEXT, value: formulaSource(el) }];
  const parts = tag === "ruby" ? rubyParts(el) : [];
  if (parts.length > 0) return runsOfRuby(parts);
  const value = tag === "time" ? valueOf(el) : undefined;
  const kind = tag === "a" ? "link" : tag === "time" ? tag : formatOf(el);
  const children = readRuns(el);
  if (children.length === 0) return [];
  // Unrecognized markup has no run of its own, but the formats and breaks inside it stay.
  if (!kind) return children;

  // Composing two recognized formats (e.g. toggling italic on a selection already inside a bold
  // run) nests one recognized tag inside another — an entirely ordinary editing gesture. Keep the
  // children so that composition survives a commit instead of collapsing to a single flat run;
  // `children` is populated only when a genuinely nested format or a break is present, so a
  // plain (non-composed) recognized run stays exactly as flat as before.
  const text = children.map((child) => child.text).join("");
  const run: RichTextRun = { kind, text };
  if (kind === "link") run.href = el.getAttribute("href") ?? "";
  if (value !== undefined) run.value = value;
  if (children.some((child) => child.kind !== "text")) run.children = children;
  return [run];
}

/** One run for each part of a `<ruby>`. */
function runsOfRuby(parts: RubyPart[]): RichTextRun[] {
  const runs: RichTextRun[] = [];
  for (const { nodes, value, brackets } of parts) {
    const children = mergeAdjacentTextRuns(nodes.flatMap(runsFromNode));
    if (children.length === 0) continue;
    const run: RichTextRun = { kind: "ruby", text: children.map((child) => child.text).join(""), value };
    if (runs.length > 0) run.start = "pair";
    if (brackets) run.brackets = brackets;
    if (children.some((child) => child.kind !== "text")) run.children = children;
    runs.push(run);
  }
  return runs;
}

function mergeAdjacentTextRuns(runs: RichTextRun[]): RichTextRun[] {
  const merged: RichTextRun[] = [];
  for (const run of runs) {
    const prev = merged[merged.length - 1];
    if (prev && prev.kind === "text" && run.kind === "text") {
      prev.text += run.text;
    } else {
      merged.push({ ...run });
    }
  }
  return merged;
}

/** Coalesces a burst of changes into a single `commit()` call after `delayMs` of quiet, or
 *  immediately via `flush()` — the mechanism behind `RichTextEditor`'s debounced `editText`
 *  commits (design doc §4). Pure timer logic, no DOM dependency. */
export class DebouncedCommitter {
  #commit: () => void;
  #delayMs: number;
  #timer: ReturnType<typeof setTimeout> | null = null;
  #held = false;
  #changedWhileHeld = false;

  constructor(commit: () => void, delayMs: number) {
    this.#commit = commit;
    this.#delayMs = delayMs;
  }

  notifyChange(): void {
    this.cancel();
    if (this.#held) {
      this.#changedWhileHeld = true;
      return;
    }
    this.#timer = setTimeout(() => {
      this.#timer = null;
      this.#commit();
    }, this.#delayMs);
  }

  /** Commits now if a debounced commit is pending; otherwise does nothing. */
  flush(): void {
    const pending = this.#timer !== null || this.#changedWhileHeld;
    this.cancel();
    if (pending) this.#commit();
  }

  /** While held, changes wait for `flush` or for the end of the hold. */
  hold(held: boolean): void {
    if (held === this.#held) return;
    this.#held = held;
    if (held ? this.#timer !== null : this.#changedWhileHeld) this.notifyChange();
  }

  /** Discards a pending commit without running it. */
  cancel(): void {
    this.#changedWhileHeld = false;
    if (this.#timer !== null) {
      clearTimeout(this.#timer);
      this.#timer = null;
    }
  }
}

/** Walks up from `node` to the nearest ancestor (inclusive) whose tag matches `tagName`, stopping
 *  at (and not including past) `root`. */
export function findAncestorTag(node: Node, tagName: string, root: Element): HTMLElement | null {
  let current: Node | null = node;
  while (current && current !== root.parentNode) {
    if (current.nodeType === Node.ELEMENT_NODE && (current as Element).tagName.toLowerCase() === tagName) {
      return current as HTMLElement;
    }
    if (current === root) return null;
    current = current.parentNode;
  }
  return null;
}

/** Wraps `range`'s contents in a new `tagName` element, or in `tagName` itself, replacing the range with
 *  it, and leaves the element's contents selected (so a follow-up format command composes naturally). */
export function wrapRange(range: Range, tagName: string | HTMLElement, doc: Document = document): HTMLElement {
  const wrapper = typeof tagName === "string" ? doc.createElement(tagName) : tagName;
  wrapper.appendChild(range.extractContents());
  range.insertNode(wrapper);
  range.selectNodeContents(wrapper);
  const selection = doc.getSelection();
  selection?.removeAllRanges();
  selection?.addRange(range);
  return wrapper;
}

/** Replaces `el` with its own children, at the same position — the inverse of `wrapRange`. */
export function unwrapElement(el: HTMLElement): void {
  const parent = el.parentNode;
  if (!parent) return;
  while (el.firstChild) parent.insertBefore(el.firstChild, el);
  parent.removeChild(el);
}

/** Two formats that no text has at the same time: one takes the place of the other. `b` and `strong` look
 *  the same, so with both of them a second ⌘B would seem to do nothing. */
const INSTEAD_OF: Partial<Record<FormatKind, FormatKind>> = {
  sup: "sub", sub: "sup", ins: "del", del: "ins", "bdo-ltr": "bdo-rtl", "bdo-rtl": "bdo-ltr",
  strong: "b", b: "strong", em: "i", i: "em",
};

/** The nearest element around `node` that gives it `kind`, inside `root`. */
function formatAround(node: Node, kind: FormatKind, root: Element): HTMLElement | null {
  for (let el = node.parentElement; el && el !== root; el = el.parentElement) {
    if (formatOf(el) === kind) return el;
  }
  return null;
}

/** The text nodes that `range` has at least one character of, and its formulas. The reading of a `<ruby>`
 *  goes with its text. */
function textIn(range: Range, root: Element): (Text | HTMLElement)[] {
  const walker = root.ownerDocument.createTreeWalker(root, 4 /* NodeFilter.SHOW_TEXT */);
  const texts: (Text | HTMLElement)[] = [];
  for (let node = walker.nextNode() as Text | null; node; node = walker.nextNode() as Text | null) {
    const formula = formulaAround(node);
    if (formula) {
      if (!texts.includes(formula) && range.intersectsNode(formula)) texts.push(formula);
      continue;
    }
    const from = node === range.startContainer ? range.startOffset : 0;
    const to = node === range.endContainer ? range.endOffset : node.length;
    if (withoutFiller(node.data.slice(from, to)) !== "" && range.intersectsNode(node) && !node.parentElement?.closest("rt, rp")) texts.push(node);
  }
  return texts;
}

/** Whether all of the text in `range` has `kind`. A selection can start or end just outside of it. */
export function hasFormat(range: Range, kind: FormatKind, root: Element): boolean {
  const texts = textIn(range, root);
  return texts.length > 0 && texts.every((text) => formatAround(text, kind, root) !== null);
}

function showsSomething(node: Node): boolean {
  return node.textContent !== "" || (node as Element).querySelector?.("br, img, wbr, math") != null;
}

/** Takes `format` off `node`, and leaves it on what is before and after that. */
function takeOutOf(format: HTMLElement, node: Node): void {
  for (let inside = node; inside !== format; inside = inside.parentNode!) {
    const parent = inside.parentNode as HTMLElement;
    const after = parent.cloneNode(false) as HTMLElement;
    after.removeAttribute("id");
    while (inside.nextSibling) after.append(inside.nextSibling);
    if (showsSomething(after)) parent.after(after);
    const before = parent.cloneNode(false) as HTMLElement;
    while (parent.firstChild !== inside) before.append(parent.firstChild!);
    if (showsSomething(before)) {
      parent.before(before);
      parent.removeAttribute("id");
    }
  }
  unwrapElement(format);
}

/** Makes one format of `wrapper` and the same one right before or after it, and removes what taking
 *  the text out of a format left empty. */
function joinWithNeighbors(wrapper: HTMLElement): void {
  for (const side of ["previousSibling", "nextSibling"] as const) {
    let next = wrapper[side];
    while (next && !showsSomething(next) && !["BR", "IMG", "WBR"].includes(next.nodeName)) {
      next.remove();
      next = wrapper[side];
    }
    if (!next?.cloneNode(false).isEqualNode(wrapper.cloneNode(false))) continue;
    if (side === "nextSibling") wrapper.append(...Array.from(next.childNodes));
    else wrapper.prepend(...Array.from(next.childNodes));
    next.remove();
  }
}

/**
 * Toggles `kind` on the current selection within `root`: takes it off if all of the selected text has
 * it, otherwise puts it on. Live-`Selection`-dependent — real behavior is
 * covered by Playwright e2e goldens (Task 9), not jsdom, matching this package's established
 * test split (jsdom has no real text-selection behavior to verify against).
 */
export function toggleInlineFormat(root: HTMLElement, kind: FormatKind, doc: Document = document): void {
  const selection = doc.getSelection();
  if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return;
  const range = growOverFormulas(selection.getRangeAt(0));
  if (!root.contains(range.commonAncestorContainer)) return;

  if (hasFormat(range, kind, root)) takeOff(range, kind, root);
  else putOn(range, kind, doc);
}

/** Gives all of the text in `range` `kind`, once. */
function putOn(range: Range, kind: FormatKind, doc: Document): void {
  const wrapper = wrapRange(range, createFormat(kind, doc), doc);
  for (const nested of Array.from(wrapper.querySelectorAll<HTMLElement>("*"))) if (formatOf(nested) === kind) unwrapElement(nested);
  joinWithNeighbors(wrapper);
}

/** Takes `kind` off the text in `range`, where it has it. */
function takeOff(range: Range, kind: FormatKind, root: HTMLElement): void {
  const { startContainer, startOffset, endContainer, endOffset } = range;
  for (let text of textIn(range, root)) {
    if (text === endContainer && endOffset < (text as Text).length) (text as Text).splitText(endOffset);
    if (text === startContainer && startOffset > 0) text = (text as Text).splitText(startOffset);
    const ruby = text.parentElement?.closest("ruby");
    for (let format = formatAround(text, kind, root); format; format = formatAround(text, kind, root)) {
      takeOutOf(format, ruby && format.contains(ruby) ? ruby : text); // a `<ruby>` cut in two would lose its reading
    }
  }
}

/** Wraps the current selection in `<a href>`, replacing any existing link ancestor first. */
export function setLinkFormat(root: HTMLElement, href: string, doc: Document = document): void {
  const selection = doc.getSelection();
  if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return;
  const range = growOverFormulas(selection.getRangeAt(0));
  if (!root.contains(range.commonAncestorContainer)) return;

  const existing = findAncestorTag(range.commonAncestorContainer, "a", root);
  if (existing && range.toString() === existing.textContent) {
    // The whole link is selected: change its address in place, no unwrap/re-wrap.
    existing.setAttribute("href", href);
    return;
  }
  if (existing) {
    // Part of a link: unwrap it, then link just the selection. Unwrapping moves the link's
    // children, which collapses any live Range boundary inside them, so re-anchor afterwards —
    // translating a boundary that sat on the `<a>` itself to the same spot in its parent.
    const parent = existing.parentNode;
    const index = parent ? Array.prototype.indexOf.call(parent.childNodes, existing) : 0;
    const remap = (container: Node, offset: number): [Node, number] =>
      container === existing && parent ? [parent, index + offset] : [container, offset];
    const [startContainer, startOffset] = remap(range.startContainer, range.startOffset);
    const [endContainer, endOffset] = remap(range.endContainer, range.endOffset);
    unwrapElement(existing);
    range.setStart(startContainer, startOffset);
    range.setEnd(endContainer, endOffset);
  }
  const anchor = wrapRange(range, "a", doc);
  anchor.setAttribute("href", href);
  // A selection spanning a whole link plus more text extracts that link inside the new one;
  // nested links aren't valid HTML, so keep only the outer one.
  for (const nested of Array.from(anchor.querySelectorAll("a"))) unwrapElement(nested as HTMLElement);
}

/** Removes the link ancestor around the current selection or caret, if any. */
export function unsetLinkFormat(root: HTMLElement, doc: Document = document): void {
  const selection = doc.getSelection();
  if (!selection || selection.rangeCount === 0) return;
  const existing = findAncestorTag(selection.getRangeAt(0).commonAncestorContainer, "a", root);
  if (existing) unwrapElement(existing);
}

/** Schemes a link the owner types may never carry: each runs script or smuggles content
 *  instead of navigating. Rejected outright rather than escaped — there's no safe spelling. */
const UNSAFE_LINK_SCHEMES = new Set(["javascript", "vbscript", "data"]);

/**
 * Turns what an owner types into a link field into an `href` (#2216), or `null` when it can't be
 * one. Whitespace-only input normalizes to `""`, which `commitLinkEdit` treats as Remove Link —
 * same as clearing the URL field in Pages or Mail. An explicit scheme (`https:`, `mailto:`, `tel:`)
 * and a site-relative reference (`/about`, `#top`, `?q`, `./x`, `../x`) pass through untouched.
 * A bare address gets the scheme people leave off: `name@example.com` → `mailto:`, anything else
 * (`example.com/path`) → `https://`.
 */
export function normalizeHref(input: string): string | null {
  const value = input.trim();
  if (value.length === 0) return "";
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(value)?.[1]?.toLowerCase();
  if (scheme !== undefined) {
    // `localhost:4321` and `example.com:8080` parse as a scheme too. Treat them as host:port only
    // when the part before the colon looks like a host, so `tel:5551212` stays a phone link.
    const looksLikeHost = scheme === "localhost" || scheme.includes(".");
    if (looksLikeHost && /^[^:]+:\d/.test(value) && !value.includes("://")) return `https://${value}`;
    return UNSAFE_LINK_SCHEMES.has(scheme) ? null : value;
  }
  if (/^[/#?]/.test(value) || value.startsWith("./") || value.startsWith("../")) return value;
  if (/\s/.test(value)) return null;
  if (looksLikeEmail(value)) return `mailto:${value}`;
  return `https://${value}`;
}

/** `local@domain.tld`, with no `/` anywhere. Plain string checks rather than a regex: two
 *  dot-matching quantifiers around `\.` backtrack polynomially on long dotted input. */
function looksLikeEmail(value: string): boolean {
  if (value.includes("/")) return false;
  const at = value.indexOf("@");
  if (at <= 0 || at !== value.lastIndexOf("@")) return false;
  const domain = value.slice(at + 1);
  const dot = domain.lastIndexOf(".");
  return dot > 0 && dot < domain.length - 1;
}

/** A selection rect in the top-level page's viewport coordinates (CSS px). */
export interface ViewportRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

/** Characters of `root`'s text before (`container`, `offset`). */
function textOffset(root: Node, container: Node, offset: number): number {
  const range = (root.ownerDocument ?? document).createRange();
  range.setStart(root, 0);
  range.setEnd(container, offset);
  return range.toString().length;
}

/**
 * Rebuilds a Range over characters [`start`, `end`) of `root`'s text. A boundary that falls
 * between two text nodes goes inside the one the selected text is in — the start into the later
 * node, the end into the earlier — so a selection of a link's text resolves inside the `<a>`. A `<ruby>`
 * is all in it or all out of it.
 */
function rangeFromTextOffsets(root: HTMLElement, start: number, end: number): Range | null {
  const doc = root.ownerDocument;
  const walker = doc.createTreeWalker(root, 4 /* NodeFilter.SHOW_TEXT */);
  const range = doc.createRange();
  let seen = 0;
  let startSet = false;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const length = (node as Text).data.length;
    if (!startSet && start < seen + length) {
      range.setStart(node, start - seen);
      startSet = true;
    }
    if (startSet && end <= seen + length) {
      range.setEnd(node, end - seen);
      growOverRuby(range, root);
      return growOverFormulas(range);
    }
    seen += length;
  }
  return null;
}

/** The caret after `offset` characters of `root`'s text, and never in a formula. */
function caretFromTextOffset(root: HTMLElement, offset: number): Range {
  const walker = root.ownerDocument.createTreeWalker(root, 4 /* NodeFilter.SHOW_TEXT */);
  const caret = root.ownerDocument.createRange();
  caret.setStart(root, root.textContent === "" ? 0 : root.childNodes.length); // before the `<br>` of an empty text
  let seen = 0;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const { length } = (node as Text).data;
    if (offset <= seen + length && !formulaAround(node)) {
      caret.setStart(node, Math.max(0, offset - seen));
      break;
    }
    seen += length;
  }
  caret.collapse(true);
  return caret;
}

/** The selection `beginLinkEdit` holds, as text offsets in the block rather than a live `Range`,
 *  so it survives a re-render of the block while the popover is open (#2223 review). */
interface HeldLinkSelection {
  start: number;
  end: number;
  text: string;
  /** What `beginFormulaEdit` holds: a formula, or the place for a new one. */
  formula?: "old" | "new";
}

/** What `beginLinkEdit` hands the native host to anchor and pre-fill its URL popover. */
export interface LinkEditContext {
  /** The existing link's `href` when the selection is inside one, else `null`. */
  href: string | null;
  /** The selected text, for the popover's accessibility label. */
  text: string;
  /** Where to anchor the popover. */
  rect: ViewportRect;
}

/** What `beginValueEdit` hands the native host for its field. */
export interface ValueEditContext {
  /** The value that the text has now, or `null` when it isn't such an element yet. */
  value: string | null;
  text: string;
  rect: ViewportRect;
  /** Only for a `<ruby>` with more than one reading: each, with its part of the text. */
  readings?: RubyReading[];
  /** Only for a `<ruby>`: the parts of the text for a reading over each character. */
  characters?: string[];
}

/** Why `commitLinkEdit` didn't change the page. `invalid`: the address can't be a link (keep the
 *  popover open). `stale`: no held session, or the held text was replaced underneath it. */
export type LinkCommitResult = "applied" | "removed" | "invalid" | "stale";

/**
 * Translates `rect` from `doc`'s own viewport into the top-level viewport by adding each
 * enclosing iframe's offset — BreakpointCanvas renders blocks into same-origin frames, and the
 * native host only knows the top-level web view's coordinate space.
 */
export function toTopLevelViewport(rect: DOMRect, doc: Document): ViewportRect {
  let x = rect.left;
  let y = rect.top;
  let view: Window | null = doc.defaultView;
  while (view && view !== view.parent) {
    let frame: Element | null = null;
    try {
      frame = view.frameElement;
    } catch {
      break; // Cross-origin parent: nothing further to translate through.
    }
    if (!frame) break;
    const frameRect = frame.getBoundingClientRect();
    x += frameRect.left + (frame as HTMLElement).clientLeft;
    y += frameRect.top + (frame as HTMLElement).clientTop;
    view = view.parent;
  }
  return { x, y, width: rect.width, height: rect.height };
}

export interface RichTextEditorOptions {
  debounceMs?: number;
  /** How long a blur waits before ending the session, so focus churn around native UI or a
   *  breakpoint frame doesn't end an edit that never really lost focus (#2216). */
  blurExitDelayMs?: number;
  /** Called with `true` when a text session starts and `false` when it ends, so the host knows
   *  when Cut/Paste belong to the text rather than to the selected block (#2316). Switching
   *  straight from one block to another reports `false` then `true`. */
  onEditingChange?: (editing: boolean) => void;
  /** A double click or Return on a formula in the text: the host opens its Equation sheet, which calls
   *  `beginFormulaEdit`. */
  onEditFormula?: () => void;
}

const DEFAULT_DEBOUNCE_MS = 400;
const DEFAULT_BLUR_EXIT_DELAY_MS = 200;

/**
 * Contenteditable lifecycle for one text block at a time (design doc §4). `enter()` activates
 * editing and snapshots the current runs as the commit baseline; an `input` listener schedules a
 * debounced `editText` commit; `exit()` flushes any pending commit and deactivates. `previousRuns`
 * on every commit is always the baseline captured at `enter()`, not the prior debounce tick — so a
 * version-mismatch rejection mid-edit discards the whole in-progress edit in one step rather than
 * reconstructing intermediate state.
 */
/**
 * Makes the space before `next`, in `el`, a plain one, now that there is text after it (#2831). A
 * browser keeps a space at the end of a text as a non-breaking one, and only its own typing turns it
 * back. The line couldn't wrap between the two words.
 */
export function plainSpaceBefore(el: HTMLElement, next: Node | undefined): void {
  if (!next) return;
  const before = el.ownerDocument.createRange();
  before.setStart(el, 0);
  before.setEndBefore(next);
  const after = el.ownerDocument.createRange();
  after.setStartBefore(next);
  after.setEnd(el, el.childNodes.length);
  if (!/[^\s]\u00a0$/.test(withoutFiller(before.toString())) || !/^\S/.test(withoutFiller(after.toString()))) return;
  const walker = el.ownerDocument.createTreeWalker(el, 4 /* NodeFilter.SHOW_TEXT */);
  walker.currentNode = next;
  let text = walker.previousNode() as Text | null;
  while (text && withoutFiller(text.data) === "") text = walker.previousNode() as Text | null;
  text?.replaceData(text.data.lastIndexOf("\u00a0"), 1, " ");
}

/** The formats that a browser, or a service of the system, can ask for by itself. */
const FORMAT_COMMANDS: Partial<Record<string, FormatKind>> = { formatBold: "strong", formatItalic: "em", formatUnderline: "u" };

export class RichTextEditor {
  #engine: WysiwygEngine;
  #committer: DebouncedCommitter;
  #activeBlockId: BlockId | null = null;
  #activeElement: HTMLElement | null = null;
  #textAtStart = "";
  #baselineRuns: RichTextRun[] = [];
  #unsubscribeEngine: (() => void) | null = null;
  #blurExitDelayMs: number;
  #blurTimer: ReturnType<typeof setTimeout> | null = null;
  #onEditFormula: RichTextEditorOptions["onEditFormula"];
  #onEditingChange: ((editing: boolean) => void) | undefined;
  /** The selection saved by `beginLinkEdit`, while the native link popover holds the session. */
  #held: HeldLinkSelection | null = null;
  #onInput = () => {
    this.#plainSpace();
    if (this.#activeElement) keepCaretPlaces(this.#activeElement);
    this.#committer.notifyChange();
  };

  /** The non-breaking space that `keepSpaceAtEnd` put in, until there is text after it. */
  #spaceAtEnd: { text: Text; at: number } | null = null;

  /**
   * Makes the space at `at` a non-breaking one, for a caret at the end of a text: a page doesn't show
   * a plain space there, and a browser drops it when the owner types on. A browser does this itself
   * for a space that is typed. With text after it, the space is a plain one again.
   */
  keepSpaceAtEnd(text: Text, at: number): void {
    text.replaceData(at, 1, "\u00a0");
    this.#spaceAtEnd = { text, at };
  }

  #plainSpace(): void {
    if (!this.#spaceAtEnd) return;
    const { text, at } = this.#spaceAtEnd;
    let next: string | undefined = text.data[at + 1];
    if (next === undefined && this.#activeElement?.contains(text)) {
      const after = text.ownerDocument.createRange(); // a paste puts its text in nodes of its own
      after.setStart(text, text.length);
      after.setEnd(this.#activeElement, this.#activeElement.childNodes.length);
      next = withoutFiller(after.toString())[0];
    }
    if (text.data[at] === "\u00a0" && next === undefined && text.isConnected) return; // still at the end
    this.#spaceAtEnd = null;
    if (text.data[at] === "\u00a0" && next !== undefined && next.trim() !== "") text.replaceData(at, 1, " ");
  }

  /**
   * Blur no longer ends the session on the spot (#2216). While a link edit holds the session,
   * blur is expected — focus is in the native URL field — and is ignored. Otherwise the exit waits
   * `blurExitDelayMs`, then happens only if focus really left: the element isn't the active
   * element, or the document itself lost focus (the owner clicked native app chrome).
   */
  #onBlur = () => {
    if (this.#held) return;
    this.#cancelBlurTimer();
    this.#blurTimer = setTimeout(() => {
      this.#blurTimer = null;
      const el = this.#activeElement;
      if (!el || this.#held) return;
      const doc = el.ownerDocument;
      if (doc.activeElement !== el || !doc.hasFocus()) this.exit();
    }, this.#blurExitDelayMs);
  };
  #onKeydown = (event: KeyboardEvent) => {
    if (event.key === "Escape") {
      this.exit();
      event.stopPropagation();
      return;
    }
    if (this.#formulaKey(event)) {
      event.preventDefault();
      event.stopPropagation();
      return;
    }
    // A space opens a `<details>` or presses a button, unless it goes in as text.
    if (event.key === " " && !event.isComposing && !event.metaKey && !event.ctrlKey && !event.altKey) {
      const el = this.#activeElement;
      if (el?.closest("summary, button")) {
        event.preventDefault();
        el.ownerDocument.execCommand("insertText", false, " ");
      }
      return;
    }
    // Return ends the edit and leaves the block selected (#2831), in a block where it can't start a
    // new paragraph; `BlockTyping` takes the key first in the others. While an input method
    // is composing, Return accepts its text; WebKit reports that key with code 229.
    if (event.key === "Enter" && !event.isComposing && event.keyCode !== 229) {
      if (event.shiftKey) {
        event.stopPropagation(); // the browser adds the line break
        return;
      }
      event.preventDefault();
      event.stopPropagation(); // else `KeyboardNavigation` starts the edit again
      // A held key repeats: the Return that started this edit must not also end it.
      if (!event.repeat) this.exit();
    }
  };
  /**
   * The keys at a formula: an arrow key that comes to one selects it, and the next one goes on past it.
   * Delete takes it away. Browsers differ in all of this. Returns `false` for a key that is about
   * something else.
   */
  #formulaKey(event: KeyboardEvent): boolean {
    if (event.key === "Enter" && this.hasSelectedFormula && !event.shiftKey && !event.isComposing && event.keyCode !== 229) {
      if (!event.repeat) this.#onEditFormula?.();
      return true;
    }
    const el = this.#activeElement;
    const selection = el?.ownerDocument.getSelection();
    if (!el || !selection?.rangeCount || event.isComposing || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return false;
    const isRightToLeft = el.ownerDocument.defaultView?.getComputedStyle(el).direction === "rtl";
    const back = event.key === "Backspace" || event.key === (isRightToLeft ? "ArrowRight" : "ArrowLeft");
    const deletes = event.key === "Backspace" || event.key === "Delete";
    if (!deletes && event.key !== "ArrowLeft" && event.key !== "ArrowRight") return false;
    const range = selection.getRangeAt(0);
    if (!el.contains(range.commonAncestorContainer)) return false;
    const selected = selectedFormula(el, range);
    const formula = selected ?? (range.collapsed ? formulaBeside(el, range.startContainer, range.startOffset, back) : null);
    if (!formula) return false;
    if (deletes) this.change(() => this.#deleteFormula(el, formula));
    else if (selected) caretBeside(formula, back);
    else selectFormula(formula);
    return true;
  }

  /** Whether a formula is selected, and nothing else. */
  get hasSelectedFormula(): boolean {
    const el = this.#activeElement;
    const selection = el?.ownerDocument.getSelection();
    const range = selection?.rangeCount ? selection.getRangeAt(0) : null;
    return !!el && !!range && el.contains(range.commonAncestorContainer) && selectedFormula(el, range) !== null;
  }

  /** After `/equation` went out of the text: has the host ask for a formula, which goes at the caret. */
  askForFormula(): void {
    const el = this.#activeElement;
    if (!el) return;
    this.change(() => this.#keepOpen(el));
    this.#onEditFormula?.();
  }

  #onDoubleClick = (event: MouseEvent) => {
    const formula = formulaAround(event.target as Node | null);
    if (!formula || !this.#activeElement?.contains(formula)) return;
    event.preventDefault();
    selectFormula(formula);
    this.#onEditFormula?.();
  };

  #deleteFormula(el: HTMLElement, formula: HTMLElement): void {
    caretBeside(formula, true);
    formula.remove();
    this.#keepOpen(el);
  }

  /** Keeps the line of an empty text open, with the caret in it. */
  #keepOpen(el: HTMLElement): void {
    if (readRuns(el).length > 0) return;
    el.replaceChildren(el.ownerDocument.createElement("br"));
    el.ownerDocument.getSelection()?.collapse(el, 0);
  }

  /** Stops a new paragraph that doesn't come from the Return key, such as a dictated one: the
   *  browser would put a second block inside this one. */
  #onBeforeInput = (event: InputEvent) => {
    if (event.inputType === "insertParagraph") event.preventDefault();
    // The browser's own commands write `<b>` and `<i>`, which don't say that the words are important.
    const format = FORMAT_COMMANDS[event.inputType];
    if (!format) return;
    event.preventDefault();
    this.toggleFormat(format);
  };
  /** The reading of a `<ruby>` belongs to its text, so a click selects both, and no caret goes in. A click
   *  on a formula selects it. */
  #onClick = (event: MouseEvent) => {
    const formula = formulaAround(event.target as Node | null);
    if (formula && this.#activeElement?.contains(formula)) return selectFormula(formula);
    const ruby = (event.target as Element | null)?.closest("ruby");
    if (ruby && this.#activeElement?.contains(ruby)) this.#activeElement.ownerDocument.getSelection()?.selectAllChildren(ruby);
  };

  constructor(engine: WysiwygEngine, options: RichTextEditorOptions = {}) {
    this.#engine = engine;
    this.#committer = new DebouncedCommitter(() => this.#commit(), options.debounceMs ?? DEFAULT_DEBOUNCE_MS);
    this.#blurExitDelayMs = options.blurExitDelayMs ?? DEFAULT_BLUR_EXIT_DELAY_MS;
    this.#onEditingChange = options.onEditingChange;
    this.#onEditFormula = options.onEditFormula;
  }

  /** Whether a link edit currently holds the session open (`beginLinkEdit` → commit/cancel). */
  get isHoldingForLinkEdit(): boolean {
    return this.#held !== null;
  }

  get activeBlockId(): BlockId | null {
    return this.#activeBlockId;
  }

  /** What the block said when this edit of it started. */
  get textAtStart(): string {
    return this.#textAtStart;
  }

  /** The element whose text is being edited, or `null`. */
  get activeElement(): HTMLElement | null {
    return this.#activeElement;
  }

  /** The element of the block being edited: `activeElement`, or the list item around it. */
  get activeBlockElement(): HTMLElement | null {
    const el = this.#activeElement;
    return el?.localName === TEXT_TAG ? el.parentElement : el;
  }

  /** Test-only accessor for the currently-attached DOM node — lets a test prove reattachment
   *  (identity change) without reaching into private state. */
  get activeElementForTesting(): HTMLElement | null {
    return this.#activeElement;
  }

  /**
   * The current text selection's context, if one exists inside the block currently being edited
   * (#1227 PR 2) — `null` when nothing is active, the selection is collapsed (a caret, not a
   * range), or the selection lies outside the active element. Selection-live-behavior is exactly
   * `toggleInlineFormat`'s own guard shape (this file, above) — same reasoning, same Selection
   * API usage.
   */
  currentSelectionContext(doc: Document = document): { blockId: BlockId; range: Range; text: string } | null {
    if (this.#activeBlockId === null || this.#activeElement === null) return null;
    const selection = doc.getSelection();
    if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return null;
    const range = selection.getRangeAt(0);
    if (!this.#activeElement.contains(range.commonAncestorContainer)) return null;
    const selected = doc.createElement("div");
    selected.append(range.cloneContents());
    // In preformatted text a newline in the source is a line the reader sees.
    const isPreformatted = doc.defaultView?.getComputedStyle(this.#activeElement).whiteSpace.startsWith("pre");
    const text = isPreformatted ? range.toString() : plainText(runsFromElement(selected));
    if (text.replaceAll(FORMULA_TEXT, "") === "") return null;
    return { blockId: this.#activeBlockId, range, text };
  }

  /**
   * Replaces `range`'s live DOM content with `newText`, each newline in it as a line break, then re-serializes and submits an
   * `editText` op through the same commit path typing already uses — no positional run-splicing
   * (see plan Global Constraints): the DOM mutation plus `runsFromElement` re-serialization is
   * the "diff." `previousRuns` is this editor's `enter()`-time baseline, same invariant `#commit()`
   * already preserves — a version-mismatch rejection mid-flow still discards the whole pending
   * edit in one step. Uses `this.#activeElement.ownerDocument` to handle cross-frame editing
   * (BreakpointCanvas), matching the pattern established in `enter()` and the format commands.
   */
  applyTextReplacement(range: Range, newText: string): void {
    if (this.#activeBlockId === null || this.#activeElement === null) return;
    const doc = this.#activeElement.ownerDocument;
    range.deleteContents();
    const lines = newText.split(/\r?\n/);
    while (lines.length > 1 && lines[0] === "") lines.shift();
    while (lines.length > 1 && lines.at(-1) === "") lines.pop();
    const replacement = doc.createDocumentFragment();
    lines.forEach((line, index) => {
      if (index > 0) replacement.append(doc.createElement("br"));
      if (line !== "") replacement.append(doc.createTextNode(line));
    });
    range.insertNode(replacement);
    // Collapse and clear the live selection so a stray leftover Range doesn't confuse the next
    // selectionchange listener (the toolbar's own trigger, added in Task 6) into reopening itself
    // immediately after Accept.
    const selection = doc.getSelection();
    selection?.removeAllRanges();
    const runs = this.#readRuns(this.#activeElement);
    void this.#engine.submit({
      kind: "editText",
      blockId: this.#activeBlockId,
      runs,
      previousRuns: this.#baselineRuns,
    });
    this.#baselineRuns = runs;
  }

  /** Puts `nodes` at the caret, over the selected text, as an Undo step of its own (#2831). */
  insert(nodes: Node[]): void {
    const el = this.#activeElement;
    const selection = el?.ownerDocument.getSelection();
    const range = selection?.rangeCount ? selection.getRangeAt(0) : null;
    if (!el || !selection || !range || !el.contains(range.commonAncestorContainer) || nodes.length === 0) return;
    this.endUndoStep();
    const isCode = el.localName === "pre"; // where each space shows as it is
    const isInCode = isCode && (codeOf(el) !== null || el.textContent === "");
    range.deleteContents();
    // All of it was selected, or a new block has nothing in it yet.
    if (isInCode && !el.querySelector("code")) fillCode(el, el.textContent ?? "");
    const code = isCode ? codeOf(el) : null;
    if (code && !code.contains(range.startContainer)) {
      // The caret beside a `<code>` with all the text in it is the same place on the page.
      if (range.comparePoint(code, 0) <= 0) range.setStart(code, code.childNodes.length);
      else range.setStart(code, 0);
      range.collapse(true);
    }
    const before = range.cloneRange();
    before.setStart(el, 0);
    if (!isCode && nodes[0]!.textContent === " " && before.toString() === "") nodes = nodes.slice(1); // it wouldn't show
    if (nodes.length === 0) return;
    const added = el.ownerDocument.createDocumentFragment();
    added.append(...nodes);
    holdFormulas(added);
    nodes = Array.from(added.childNodes);
    const holder = code ?? el;
    const [first] = holder.childNodes;
    if (holder.childNodes.length === 1 && first!.nodeName === "BR") first!.remove(); // it only kept the line open
    for (const node of nodes) {
      range.insertNode(node);
      range.collapse(false);
    }
    this.#lockRubies(el);
    // The `<br>` that kept an empty line open isn't a break in the text.
    const last = nodes.at(-1)!;
    if (last.nextSibling?.nodeName === "BR" && last.nextSibling === holder.lastChild) last.nextSibling.remove();
    if (isCode) {
      // A line at the end shows only with something after it.
      if (holder.textContent?.endsWith("\n") && holder.lastChild?.nodeName !== "BR") holder.append(el.ownerDocument.createElement("br"));
    } else {
      this.#plainSpace();
      plainSpaceBefore(el, nodes[0]);
    }
    const caret = el.ownerDocument.createRange();
    if (last.nodeType === 3 /* Node.TEXT_NODE */) caret.setStart(last, last.textContent?.length ?? 0);
    else caret.setStartAfter(last);
    selection.removeAllRanges();
    selection.addRange(caret);
    const text = last.nodeType === 3 /* Node.TEXT_NODE */ ? (last as Text) : null;
    const after = caret.cloneRange();
    after.setEnd(el, el.childNodes.length);
    if (!isCode && text?.data.endsWith(" ") && after.toString() === "") {
      this.keepSpaceAtEnd(text, text.length - 1);
      selection.collapse(text, text.length);
    }
    this.#committer.notifyChange();
    this.endUndoStep();
  }

  enter(blockId: BlockId, root: ParentNode = document, focusOptions?: FocusOptions): void {
    // `root` exists precisely so a caller can pass another frame's Document (BreakpointCanvas), and
    // an element from another realm is not `instanceof` *this* realm's HTMLElement — an
    // `instanceof` guard here silently no-ops every cross-document edit. Duck-type on the DOM
    // interface instead, the way hit-test.ts already does.
    const blockEl = findBlockElement(blockId, root) as HTMLElement | null;
    if (blockEl === null || blockEl.nodeType !== 1 /* Node.ELEMENT_NODE */) return;

    // Compare by element identity, not just blockId: BreakpointCanvas renders the same blockId into
    // every frame simultaneously, so re-entering "the same block" can still mean switching to a
    // different frame's element. Only a redundant call for the exact element already being edited
    // is a true no-op.
    if (this.activeBlockElement === blockEl) return;
    if (this.#activeBlockId !== null) this.exit();
    markFormulas(this.#engine.modelSync.current, root);
    const el = openText(blockEl);

    this.#baselineRuns = this.#engine.modelSync.getBlock(blockId)?.richText ?? [];
    this.#activeBlockId = blockId;
    this.#activeElement = el;
    this.#textAtStart = el.textContent ?? "";
    el.contentEditable = "true";
    this.#attach(el);
    el.focus(focusOptions);
    // A text that had the focus as the selected block gets no caret from `focus()` in Chromium, and then
    // it takes no typing.
    const selection = el.ownerDocument.getSelection();
    if (selection && !el.contains(selection.anchorNode)) selection.collapse(el, 0);
    this.#onEditingChange?.(true);

    // Design doc §7a's known limitation: any applied op makes the host re-render the whole block
    // subtree (BreakpointCanvas#render), which can replace `el` with a fresh node carrying the same
    // block-id attribute — disconnecting the element above without telling us. Subscribe so a
    // reattach happens instead of silently editing a detached node. Re-resolved against this call's
    // `root`, since the active element can live in a specific breakpoint frame's document.
    this.#unsubscribeEngine?.();
    this.#unsubscribeEngine = this.#engine.onEvent((event) => this.#onEngineEvent(event, root));
  }

  /** While held, what is typed isn't sent on its own: a `/` command being typed isn't text for the
   *  page (#2831). The end of the edit still sends it. */
  holdCommits(held: boolean): void {
    this.#committer.hold(held);
  }

  /** Sends what was typed so far, without the wait. */
  flush(): void {
    this.#committer.flush();
  }

  /** Saves what was typed so far as an Undo step. What comes next is another one: the host makes one
   *  step of all the saves that name the same text as the one before them. */
  endUndoStep(): void {
    this.#committer.flush();
    if (this.#activeElement) this.#baselineRuns = this.#readRuns(this.#activeElement);
  }

  /** The caller submits an op that carries this block's text, `runs`: typing up to now is in it, so
   *  there is nothing left to commit. */
  adoptRuns(runs: RichTextRun[]): void {
    this.#committer.cancel();
    this.#baselineRuns = runs;
  }

  /** Ends the edit and drops what wasn't sent yet. */
  abandon(): void {
    this.#committer.cancel();
    this.exit();
  }

  /** Flushes any pending debounced commit and deactivates — called explicitly, or automatically on
   *  blur/Escape (design doc §4: both commit immediately, alongside a format command). */
  exit(): void {
    this.#cancelBlurTimer();
    this.#held = null;
    this.#unsubscribeEngine?.();
    this.#unsubscribeEngine = null;
    this.#committer.flush();
    const wasEditing = this.#activeElement !== null;
    if (this.#activeElement) {
      this.#activeElement.removeEventListener("input", this.#onInput);
      this.#activeElement.removeEventListener("blur", this.#onBlur);
      this.#activeElement.removeEventListener("keydown", this.#onKeydown);
      this.#activeElement.removeEventListener("beforeinput", this.#onBeforeInput);
      this.#activeElement.removeEventListener("click", this.#onClick);
      this.#activeElement.removeEventListener("dblclick", this.#onDoubleClick);
      for (const ruby of this.#activeElement.querySelectorAll("ruby")) ruby.removeAttribute("contenteditable");
      releaseFormulas(this.#activeElement);
      this.#activeElement.contentEditable = "false";
      closeText(this.#activeElement);
    }
    this.#activeBlockId = null;
    this.#activeElement = null;
    this.#baselineRuns = [];
    if (wasEditing) this.#onEditingChange?.(false);
  }

  // The three format commands all derive their Document from the active element rather than letting
  // the format helpers fall back to the global `document`: the active element can live in a
  // breakpoint frame, whose Selection/Range — and whose ownership of any wrapper element created by
  // `wrapRange` — belong to that frame's document, not this module's.

  toggleFormat(kind: FormatKind): void {
    const el = this.#activeElement;
    if (!el || (kind === "code" && el.localName === "pre")) return; // all of it is code
    this.endUndoStep();
    this.#growSelectionOverRuby();
    const selection = el.ownerDocument.getSelection();
    const range = selection?.rangeCount ? selection.getRangeAt(0) : null;
    const isInText = range !== null && el.contains(range.commonAncestorContainer);
    const [start, end] = isInText
      ? [textOffset(el, range.startContainer, range.startOffset), textOffset(el, range.endContainer, range.endOffset)] : [0, 0];
    const other = INSTEAD_OF[kind];
    if (other && end > start && !hasFormat(range!, kind, el)) {
      takeOff(range!, other, el);
      const same = rangeFromTextOffsets(el, start, end);
      if (same) this.#restoreSelection(el, same);
    }
    toggleInlineFormat(el, kind, el.ownerDocument);
    // Taking a format off moves its text, which loses the selection. Keep it, for the next format.
    const kept = end > start ? rangeFromTextOffsets(el, start, end) : null;
    if (kept) this.#restoreSelection(el, kept);
    this.#committer.notifyChange();
    this.endUndoStep();
  }

  /** The selected text, or all of the text with only a caret in it. */
  #styledText(el: HTMLElement): { start: number; end: number; isAll: boolean } {
    const selection = el.ownerDocument.getSelection();
    const range = selection?.rangeCount ? selection.getRangeAt(0) : null;
    const length = (el.textContent ?? "").length;
    if (!range || range.collapsed || !el.contains(range.commonAncestorContainer)) return { start: 0, end: length, isAll: true };
    const start = textOffset(el, range.startContainer, range.startOffset);
    const end = textOffset(el, range.endContainer, range.endOffset);
    return { start, end, isAll: start === 0 && end === length };
  }

  /** Format ▸ Copy Style: the formats of the first character of the selected text, or of the one before
   *  the caret. */
  styleAtSelection(): FormatKind[] {
    const el = this.#activeElement;
    if (!el) return [];
    const range = el.ownerDocument.getSelection()?.rangeCount ? el.ownerDocument.getSelection()!.getRangeAt(0) : null;
    let { start } = this.#styledText(el);
    if (range?.collapsed && el.contains(range.startContainer)) {
      start = textOffset(el, range.startContainer, range.startOffset) - 1;
      // Beside a formula there is a character for the caret, which nobody sees.
      while (start > 0 && withoutFiller(el.textContent![start]!) === "") start--;
      start = Math.max(0, start);
    }
    const first = rangeFromTextOffsets(el, start, start + 1);
    return first ? STYLE_KINDS.filter((kind) => hasFormat(first, kind, el)) : [];
  }

  /** Format ▸ Paste Style: gives the selected text, or all of the text, the formats in `kinds` and none of
   *  the others in `STYLE_KINDS`, as one Undo step. Says how much of the text that was. */
  applyStyle(kinds: readonly FormatKind[]): "all" | "part" {
    const el = this.#activeElement;
    if (!el) return "all";
    this.#growSelectionOverRuby();
    const selection = el.ownerDocument.getSelection();
    const live = selection?.rangeCount ? selection.getRangeAt(0) : null;
    const caret = live?.collapsed && el.contains(live.startContainer) ? textOffset(el, live.startContainer, live.startOffset) : null;
    const { start, end, isAll } = this.#styledText(el);
    if (end === start) return "all";
    const at = (): Range => rangeFromTextOffsets(el, start, end)!;
    this.change(() => {
      for (const kind of STYLE_KINDS) if (!kinds.includes(kind)) takeOff(at(), kind, el);
      // The last one goes around the others, so the order of the page's file is the other way.
      for (const kind of [...STYLE_KINDS].reverse()) {
        if (kinds.includes(kind) && !hasFormat(at(), kind, el)) putOn(at(), kind, el.ownerDocument);
      }
      if (caret === null && live) this.#restoreSelection(el, at());
      if (caret !== null) {
        const place = rangeFromTextOffsets(el, Math.max(0, caret - 1), Math.max(1, caret));
        place?.collapse(caret === 0);
        if (place) this.#restoreSelection(el, place);
      }
    });
    return isAll ? "all" : "part";
  }

  /** A click on a `<ruby>` selects what is in it. A format or a link goes around all of it. */
  #growSelectionOverRuby(): void {
    const el = this.#activeElement!;
    const selection = el.ownerDocument.getSelection();
    if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return;
    const range = selection.getRangeAt(0).cloneRange();
    if (!el.contains(range.commonAncestorContainer)) return;
    growOverRuby(range, el);
    selection.removeAllRanges();
    selection.addRange(range);
  }

  /** Insert ▸ Line Break: what Shift-Return does, as an Undo step of its own. */
  insertLineBreak(): void {
    const el = this.#activeElement;
    if (el) this.change(() => el.ownerDocument.execCommand("insertLineBreak"));
  }

  /** Runs `change`, which changes the text being edited, as an Undo step of its own. */
  change(change: () => void): void {
    this.endUndoStep();
    change();
    this.#committer.notifyChange();
    this.endUndoStep();
  }

  setLink(href: string): void {
    if (!this.#activeElement) return;
    this.endUndoStep();
    this.#growSelectionOverRuby();
    setLinkFormat(this.#activeElement, href, this.#activeElement.ownerDocument);
    this.#committer.notifyChange();
    this.endUndoStep();
  }

  unsetLink(): void {
    if (!this.#activeElement) return;
    this.endUndoStep();
    unsetLinkFormat(this.#activeElement, this.#activeElement.ownerDocument);
    this.#committer.notifyChange();
    this.endUndoStep();
  }

  /**
   * Format ▸ Add Link… (#2216), step 1: saves the selection and holds the session open so moving
   * focus into the native URL popover doesn't end it. With the caret or selection inside an
   * existing link, the whole link is selected, so the edit replaces its address. Returns `null` —
   * and holds nothing — when there's no active session, or no text selected and no link under the
   * caret.
   */
  beginLinkEdit(): LinkEditContext | null {
    const el = this.#activeElement;
    if (!el) return null;
    const doc = el.ownerDocument;
    const selection = doc.getSelection();
    if (!selection || selection.rangeCount === 0) return null;
    const range = selection.getRangeAt(0).cloneRange();
    if (!el.contains(range.commonAncestorContainer)) return null;

    const link = findAncestorTag(range.commonAncestorContainer, "a", el);
    if (link) {
      range.selectNodeContents(link);
      selection.removeAllRanges();
      selection.addRange(range);
    } else if (range.collapsed) {
      return null;
    } else {
      growOverRuby(range, el);
    }
    const text = range.toString();
    if (text.length === 0) return null;
    this.#hold(el, range);
    return { href: link?.getAttribute("href") ?? null, text, rect: toTopLevelViewport(range.getBoundingClientRect(), doc) };
  }

  #hold(el: HTMLElement, range: Range): void {
    this.#cancelBlurTimer();
    this.#held = {
      start: textOffset(el, range.startContainer, range.startOffset),
      end: textOffset(el, range.endContainer, range.endOffset),
      text: range.toString(),
    };
  }

  /**
   * Format ▸ Phrase ▸ Date or Time… and Ruby Annotation…, step 1: `beginLinkEdit` for an element with
   * another value. Then `commitValueEdit` or `cancelLinkEdit`. Returns `null` in code and over a line
   * break, which can't have these.
   */
  beginValueEdit(kind: ValueKind): ValueEditContext | null {
    const el = this.#activeElement;
    const selection = el?.ownerDocument.getSelection();
    if (!el || el.localName === "pre" || !selection || selection.rangeCount === 0) return null;
    const range = selection.getRangeAt(0).cloneRange();
    if (!el.contains(range.commonAncestorContainer)) return null;
    const existing = valueElement(range, kind, el);
    if (existing) {
      range.selectNodeContents(existing);
      this.#restoreSelection(el, range);
    } else if (!range.collapsed) {
      growOverRuby(range, el);
    }
    const selected = el.ownerDocument.createElement("p");
    selected.append(range.cloneContents());
    for (const reading of selected.querySelectorAll("rt, rp")) reading.remove();
    const text = selected.textContent ?? "";
    if (text.trim() === "" || selected.querySelector("br")) return null;
    this.#hold(el, range);
    const context: ValueEditContext = {
      value: existing && valueOf(existing), text: text.trim(), rect: toTopLevelViewport(range.getBoundingClientRect(), el.ownerDocument),
    };
    if (kind === "ruby") {
      const readings = existing ? rubyParts(existing).map(({ nodes, value }) => ({ text: textOf(nodes), value })) : [];
      if (readings.length > 1) context.readings = readings;
      context.characters = charactersOf(text);
    }
    return context;
  }

  /** Step 2: gives the held text `value`, or takes the element off with `null`. One undo step. A `<ruby>`
   *  can have a list of readings, each with its part of the text. With no reading in it, it goes too. */
  commitValueEdit(kind: ValueKind, value: string | RubyReading[] | null): Exclude<LinkCommitResult, "invalid"> {
    if (Array.isArray(value) && value.every((reading) => reading.value === "")) value = null;
    const el = this.#activeElement;
    if (!this.#held || !el) return "stale";
    const range = this.#releaseHold(el);
    if (!range) {
      el.focus();
      return "stale";
    }
    const existing = valueElement(range, kind, el);
    const held = existing ? textOf(Array.from(existing.childNodes).filter((node) => !isReading(node))) : range.toString();
    const isOther = Array.isArray(value) && value.map(({ text }) => text).join("") !== held;
    if (isOther || (!existing && value === null)) {
      this.#restoreSelection(el, range);
      return isOther ? "stale" : "removed";
    }
    this.change(() => {
      if (existing && value === null) return takeValueOff(existing);
      const changed = existing ?? wrapRange(range, kind, el.ownerDocument);
      for (const nested of Array.from(changed.querySelectorAll<HTMLElement>(kind))) takeValueOff(nested);
      if (Array.isArray(value)) setReadings(changed, value);
      else setValue(changed, value!);
      const after = el.ownerDocument.createRange();
      after.selectNodeContents(changed);
      if (kind === "ruby") {
        after.setStartAfter(changed); // no caret goes in it, so typing goes on after it
        after.collapse(true);
      }
      this.#restoreSelection(el, after);
    });
    return value === null ? "removed" : "applied";
  }

  /**
   * Insert ▸ Equation…, step 1: holds the selected formula, or the caret, where a new one goes. With words
   * selected, it goes after them. Then `commitFormulaEdit` or `cancelLinkEdit`. Returns `null` with no text
   * being edited, and in code. `isAlone` says that the text has nothing in it yet.
   */
  beginFormulaEdit(): { source: string | null; isAlone: boolean } | null {
    const el = this.#activeElement;
    const selection = el?.ownerDocument.getSelection();
    if (!el || el.localName === "pre" || !selection?.rangeCount) return null;
    const range = growOverFormulas(selection.getRangeAt(0).cloneRange());
    if (!el.contains(range.commonAncestorContainer)) return null;
    const formula = selectedFormula(el, range);
    if (!formula) range.collapse(false);
    this.#hold(el, range);
    this.#held!.formula = formula ? "old" : "new";
    return { source: formula && formulaSource(formula.querySelector("math")!), isAlone: blockRuns(el).length === 0 };
  }

  /** Step 2: puts the formula of `source` in the held place. One undo step. `"stale"` changes nothing: the
   *  text changed since then, or `source` isn't one `<math>`. */
  commitFormulaEdit(source: string): Exclude<LinkCommitResult, "invalid" | "removed"> {
    const el = this.#activeElement;
    const held = this.#held;
    if (!held || !el) return "stale";
    const isNew = held.formula === "new";
    const range = isNew ? caretFromTextOffset(el, held.start) : this.#releaseHold(el);
    this.#held = null;
    const old = range && selectedFormula(el, range);
    const math = createFormula(source, el.ownerDocument);
    if (!range || !math || (!isNew && !old)) {
      el.focus();
      return "stale";
    }
    if (old) range.selectNode(old);
    this.#restoreSelection(el, range);
    this.insert([math]);
    return "applied";
  }

  /** Insert ▸ Line Break Opportunity: a place where a long word can go on in the next line. */
  insertWordBreak(): void {
    const el = this.#activeElement;
    if (el && el.localName !== "pre") this.insert([el.ownerDocument.createElement("wbr")]);
  }

  /**
   * Step 2, on Return: restores the held selection, then links it to `input` (normalized by
   * `normalizeHref`) or, for an empty address, removes the link — one commit, one undo step.
   * An `invalid` address keeps the hold so the owner can fix it in the still-open popover.
   */
  commitLinkEdit(input: string): LinkCommitResult {
    const el = this.#activeElement;
    if (!this.#held || !el) return "stale";
    const href = normalizeHref(input);
    if (href === null) return "invalid";
    const range = this.#releaseHold(el);
    if (!range) {
      el.focus();
      return "stale";
    }
    this.#restoreSelection(el, range);
    if (href === "") {
      this.unsetLink();
      return "removed";
    }
    this.setLink(href);
    return "applied";
  }

  /** Step 2, on Escape or a popover dismissed without Return: releases the hold and puts the
   *  selection and focus back where they were, changing nothing. */
  cancelLinkEdit(): void {
    const el = this.#activeElement;
    const range = el && this.#held?.formula === "new" ? caretFromTextOffset(el, this.#held.start) : el ? this.#releaseHold(el) : null;
    this.#held = null;
    if (range && el) this.#restoreSelection(el, range);
  }

  /**
   * Ends the hold and rebuilds its range in `el` — the current element, which a re-render while
   * the popover was open (a debounced commit landing, another op) may have replaced. `null` when
   * the held text isn't at the held offsets any more: the block's text itself changed.
   */
  #releaseHold(el: HTMLElement): Range | null {
    const held = this.#held;
    this.#held = null;
    if (!held) return null;
    const range = rangeFromTextOffsets(el, held.start, held.end);
    return range && range.toString() === held.text ? range : null;
  }

  /**
   * Unified entry point the native host's Format menu calls (#1225 Task 10) — a thin dispatcher
   * onto `toggleFormat`/`setLink` above, so the Swift bridge (`WYSIWYGCanvasController.applyFormat`)
   * can post one JS method name regardless of which command was requested instead of needing a
   * method-per-command mapping on the native side. The formats reuse `toggleFormat`'s existing
   * Range-based wrap/unwrap (already covered above and by the Playwright e2e goldens for real
   * Selection support); `link` reuses `setLink`. `href` defaults to `""` when omitted, matching
   * `MarkdownEditorController.perform(.link)`'s empty-URL convention — the selection gets wrapped
   * in an empty-href link for the user to fill in, rather than being treated as "clear".
   */
  applyFormat(command: FormatKind | "link" | "unlink", href?: string): void {
    if (command === "link") {
      this.setLink(href ?? "");
    } else if (command === "unlink") {
      // Format ▸ Remove Link (#2216).
      this.unsetLink();
    } else {
      this.toggleFormat(command);
    }
  }

  dispose(): void {
    this.exit();
  }

  #cancelBlurTimer(): void {
    if (this.#blurTimer !== null) {
      clearTimeout(this.#blurTimer);
      this.#blurTimer = null;
    }
  }

  /** Focus first, then the range: focusing a contenteditable element can move the caret. */
  #restoreSelection(el: HTMLElement, range: Range): void {
    el.focus();
    const selection = el.ownerDocument.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(range);
  }

  /** Wires the five listeners `enter()`'s initial attach and the reattach path below both need —
   *  factored out so the same `addEventListener` calls aren't duplicated in both places. */
  #attach(element: HTMLElement): void {
    element.addEventListener("input", this.#onInput);
    element.addEventListener("blur", this.#onBlur);
    element.addEventListener("keydown", this.#onKeydown);
    element.addEventListener("beforeinput", this.#onBeforeInput);
    element.addEventListener("click", this.#onClick);
    element.addEventListener("dblclick", this.#onDoubleClick);
    this.#lockRubies(element);
    holdFormulas(element);
  }

  /** No caret goes in a `<ruby>`, or typing could go in its reading. */
  #lockRubies(element: HTMLElement): void {
    for (const ruby of element.querySelectorAll("ruby")) ruby.setAttribute("contenteditable", "false");
  }

  /** Any event carrying a model (`model-updated`, `applied`, or a `rejected` that adopted a fresh
   *  model) is a potential whole-subtree re-render — exactly the events `BreakpointCanvas#render`
   *  reacts to. Re-resolve the live element for the block currently being edited and reattach if
   *  its identity changed underneath us. */
  #onEngineEvent(event: EngineEvent, root: ParentNode): void {
    if (!("model" in event) || !event.model) return;
    if (this.#activeBlockId === null) return;
    if (event.type === "applied") this.#activeBlockId = event.renamed?.get(this.#activeBlockId) ?? this.#activeBlockId;

    const currentBlock = findBlockElement(this.#activeBlockId, root) as HTMLElement | null;
    if (currentBlock && currentBlock !== this.activeBlockElement) {
      markFormulas(this.#engine.modelSync.current, root);
      const current = openText(currentBlock);
      this.#activeElement?.removeEventListener("input", this.#onInput);
      this.#activeElement?.removeEventListener("blur", this.#onBlur);
      this.#activeElement?.removeEventListener("keydown", this.#onKeydown);
      this.#activeElement?.removeEventListener("beforeinput", this.#onBeforeInput);
      this.#activeElement?.removeEventListener("click", this.#onClick);
      this.#activeElement?.removeEventListener("dblclick", this.#onDoubleClick);
      this.#activeElement = current;
      this.#attach(current);
      // The replacement node arrives from a fresh render — plain, non-editable DOM, same as any
      // other block. Without these two lines the pointer moves correctly on the JS side but the
      // owner's in-progress edit still effectively dies from their perspective: the new node isn't
      // editable and doesn't hold focus, so the next keystroke goes nowhere (#1225 final-review fix
      // wave, Finding 4).
      current.contentEditable = "true";
      // While a link edit holds the session, focus belongs to the native URL popover;
      // `commitLinkEdit`/`cancelLinkEdit` refocus once it closes.
      if (!this.#held) current.focus();
      // `#baselineRuns` is deliberately NOT re-resolved from `current`'s content here: the whole
      // point of a fixed enter()-time baseline (see this class's header comment) is that a
      // version-mismatch rejection mid-edit can discard the whole in-progress edit in one step. The
      // re-render that triggered this reattach was some *other* op applying to the model (this
      // block's own content is exactly what's still being locally edited and hasn't been submitted
      // yet) — re-reading `current`'s content now would just read back the same pre-edit text the
      // baseline already holds, so there's nothing to gain and re-resolving would risk masking a
      // real divergence (e.g. a genuinely conflicting concurrent edit) behind a silently-updated
      // baseline instead of surfacing it through the normal rejection path.
    }
  }

  #readRuns(el: HTMLElement): RichTextRun[] {
    return blockRuns(el, { keepLastBreak: endsWithBreak(this.#baselineRuns) });
  }

  #commit(): void {
    if (!this.#activeBlockId || !this.#activeElement) return;
    const runs = this.#readRuns(this.#activeElement);
    // A touch-and-revert (type, then delete back to the same text before the debounce or a
    // blur/Escape flush fires) would otherwise still submit a spurious no-op editText, reaching the
    // host/undo pipeline for an edit that never actually happened. The model has what was saved last:
    // a change that goes back to the text from before the edit must be saved too.
    const saved = this.#engine.modelSync.getBlock(this.#activeBlockId)?.richText ?? this.#baselineRuns;
    if (sameRuns(runs, saved)) return;
    void this.#engine.submit({
      kind: "editText",
      blockId: this.#activeBlockId,
      runs,
      previousRuns: this.#baselineRuns,
    });
  }
}
