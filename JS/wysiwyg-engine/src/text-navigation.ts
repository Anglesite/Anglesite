import type { WysiwygEngine } from "./engine.js";
import type { RichTextEditor } from "./rich-text.js";
import type { BlockId } from "./types.js";
import { withoutFiller } from "./formula.js";
import { BLOCK_ID_ATTR, blockIdForElement } from "./hit-test.js";
import { hasOwnSheet } from "./own-sheet.js";

/** A click on one of these does something of its own, and a mouse can't put a caret in some of
 *  them. Return on the selected block still edits their text. */
const CONTROL_TAGS = new Set(["button", "label", "option", "select", "summary", "textarea"]);

/** Command-click follows a link on a Mac, where Control-click is the context menu. Elsewhere it is
 *  Ctrl-click. */
function followsLinks(event: MouseEvent): boolean {
  return event.metaKey || (event.ctrlKey && !navigator.platform.startsWith("Mac"));
}

/**
 * Lets the owner edit a page's text the way a document works (#2831): one click puts the caret
 * where they clicked, and the arrow keys go from one text block to the next at its edges.
 *
 * The edit starts on `mousedown`, not on `click`. The block is editable by the time the browser
 * handles the press itself, so the browser places the caret, and a drag selects text and a double
 * click selects a word, with no code for them here.
 */
export class TextNavigation {
  #engine: WysiwygEngine;
  #richText: RichTextEditor;
  #doc: Document;
  #onLockedText: () => void;
  #onEditFormula: (blockId: BlockId) => void;
  #pressIsInText = false;

  constructor(
    engine: WysiwygEngine,
    richText: RichTextEditor,
    doc: Document = document,
    /** A double click on text that can't be edited in place: the host tells the owner why. */
    onLockedText: () => void = () => {},
    /** A double click on a formula that isn't in a text. */
    onEditFormula: (blockId: BlockId) => void = () => {},
  ) {
    this.#engine = engine;
    this.#richText = richText;
    this.#doc = doc;
    this.#onLockedText = onLockedText;
    this.#onEditFormula = onEditFormula;
    doc.addEventListener("mousedown", this.#onMouseDown);
    doc.addEventListener("click", this.#onClick);
    doc.addEventListener("dblclick", this.#onDoubleClick);
    doc.addEventListener("keydown", this.#onKeydown);
  }

  dispose(): void {
    this.#doc.removeEventListener("mousedown", this.#onMouseDown);
    this.#doc.removeEventListener("click", this.#onClick);
    this.#doc.removeEventListener("dblclick", this.#onDoubleClick);
    this.#doc.removeEventListener("keydown", this.#onKeydown);
  }

  /** Whether the last press was in the text being edited. The click that ends it, maybe over some
   *  other block after a drag, is about that text and selects no block. */
  get pressIsInText(): boolean {
    return this.#pressIsInText && this.#richText.activeElement !== null;
  }

  #onMouseDown = (event: MouseEvent): void => {
    if (event.button !== 0) return;
    this.#pressIsInText = false;
    const active = this.#richText.activeElement;
    // A browser doesn't follow a link in editable text, so end the edit.
    if (followsLinks(event) && active && this.#linkIn(active, event)) this.#richText.exit();
    const target = event.target as Element | null;
    const id = blockIdForElement(target);
    if (id !== null && id === this.#richText.activeBlockId) return this.#selectPressed(id);
    // Control-click is the context menu.
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    if (id === null || !this.#isText(id)) return;
    if (target && CONTROL_TAGS.has(target.closest(`[${BLOCK_ID_ATTR}]`)?.tagName.toLowerCase() ?? "")) return;
    // No scroll: the owner sees the place they clicked, and it must not move under the pointer.
    this.#richText.enter(id, this.#doc, { preventScroll: true });
    if (this.#richText.activeBlockId === id) this.#selectPressed(id);
  };

  #selectPressed(id: BlockId): void {
    this.#pressIsInText = true;
    this.#engine.selection.select(id);
  }

  /** A click on a link in the text being edited puts the caret in it, and doesn't follow it. */
  #onClick = (event: MouseEvent): void => {
    const active = this.#richText.activeElement;
    if (active && !followsLinks(event) && this.#linkIn(active, event)) event.preventDefault();
  };

  /** Whether `event` is on a link that is in `active`, or that `active` is in. */
  #linkIn(active: Element, event: MouseEvent): boolean {
    const link = (event.target as Element | null)?.closest("a");
    return !!link && (active.contains(link) || link.contains(active));
  }

  #onDoubleClick = (event: MouseEvent): void => {
    const id = blockIdForElement(event.target as Element | null);
    const block = id === null ? undefined : this.#engine.modelSync.getBlock(id);
    if (block && hasOwnSheet(block)) this.#onEditFormula(block.id);
    else if (block?.textLocked) this.#onLockedText();
  };

  #onKeydown = (event: KeyboardEvent): void => {
    const active = this.#richText.activeElement;
    if (!active || event.defaultPrevented || event.isComposing) return;
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    if (!["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight"].includes(event.key)) return;
    const byLine = event.key === "ArrowUp" || event.key === "ArrowDown";
    // In Arabic or Hebrew, Left goes on in the text and Right goes back.
    const isRightToLeft = this.#doc.defaultView?.getComputedStyle(active).direction === "rtl";
    const back = event.key === "ArrowUp" || event.key === (isRightToLeft ? "ArrowRight" : "ArrowLeft");
    const caret = this.#caret(active);
    if (!caret || !(byLine ? isOnEdgeLine(active, caret, back) : isAtEdge(active, caret, back))) return;

    const next = this.#neighbor(this.#richText.activeBlockElement ?? active, back);
    if (!next) return;
    event.preventDefault();
    const x = byLine ? (lineRect(active, caret, back)?.left ?? null) : null;
    const id = next.getAttribute(BLOCK_ID_ATTR) as BlockId;
    this.#richText.enter(id, this.#doc);
    this.#engine.selection.select(id);
    this.#placeCaret(this.#richText.activeElement ?? next, back, x);
  };

  #caret(active: Element): Range | null {
    const selection = this.#doc.getSelection();
    if (!selection || selection.rangeCount === 0 || !selection.isCollapsed) return null;
    const range = selection.getRangeAt(0);
    return active.contains(range.startContainer) ? range : null;
  }

  #isText(id: BlockId): boolean {
    const block = this.#engine.modelSync.getBlock(id);
    return block?.kind === "text" && !block.textLocked;
  }

  /** The closest text block before or after `active` that shows on the page: not one in a closed
   *  `<details>`, a hidden tab or a collapsed menu. */
  #neighbor(active: Element, back: boolean): HTMLElement | null {
    const texts = Array.from(this.#doc.querySelectorAll<HTMLElement>(`[${BLOCK_ID_ATTR}]`)).filter(
      (el) =>
        el === active ||
        (this.#isText(el.getAttribute(BLOCK_ID_ATTR) ?? "") &&
          !CONTROL_TAGS.has(el.tagName.toLowerCase()) &&
          // jsdom has no layout, and no `checkVisibility`.
          (el.checkVisibility?.({ visibilityProperty: true }) ?? true)),
    );
    return texts[texts.indexOf(active as HTMLElement) + (back ? -1 : 1)] ?? null;
  }

  /** Puts the caret in `el`, which the owner came to from after it (`back`) or from before it: on
   *  the nearest line, at `x` when they moved by line, else at the nearest end of the text. */
  #placeCaret(el: HTMLElement, back: boolean, x: number | null): void {
    const range = this.#doc.createRange();
    range.selectNodeContents(el);
    const lines = clientRects(range);
    const line = back ? lines.at(-1) : lines[0];
    range.collapse(!back);
    const atPoint = x !== null && line ? this.#doc.caretRangeFromPoint?.(x, (line.top + line.bottom) / 2) : null;
    const place = atPoint && el.contains(atPoint.startContainer) ? atPoint : range;
    const selection = this.#doc.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(place);
  }
}

/** The range's boxes, without the empty ones. jsdom has no layout, and no `getClientRects`. */
function clientRects(range: Range): DOMRect[] {
  return Array.from(range.getClientRects?.() ?? []).filter((rect) => rect.height > 0);
}

/** From `caret` to the start (`back`) or the end of `el`. */
function toEdge(el: Element, caret: Range, back: boolean): Range {
  const range = caret.cloneRange();
  if (back) range.setStart(el, 0);
  else range.setEnd(el, el.childNodes.length);
  return range;
}

/** Whether nothing that the reader sees is between `caret` and the start (`back`) or the end of
 *  `el`. The page's source often has a line wrap there, which the page doesn't show. */
export function isAtEdge(el: Element, caret: Range, back: boolean): boolean {
  const rest = toEdge(el, caret, back);
  if (rest.cloneContents().querySelector("br") !== null) return false;
  const text = withoutFiller(rest.toString());
  if (text === "") return rest.cloneContents().querySelector("math") === null;
  const keepsSpaces = /^(pre|break)/.test(el.ownerDocument.defaultView?.getComputedStyle(el).whiteSpace ?? "");
  return !keepsSpaces && /^[ \t\n\r\f]+$/.test(text) && !clientRects(rest).some((rect) => rect.width > 0);
}

/** The box of the line the caret is on. A caret often has no box of its own (in an empty block,
 *  or at the very end of the text), so the text next to it stands in. */
function lineRect(el: Element, caret: Range, back: boolean): DOMRect | undefined {
  const rest = clientRects(toEdge(el, caret, back));
  return clientRects(caret)[0] ?? (back ? rest.at(-1) : rest[0]);
}

function isOnEdgeLine(el: Element, caret: Range, back: boolean): boolean {
  if (isAtEdge(el, caret, back)) return true;
  const line = lineRect(el, caret, back);
  if (!line) return false;
  return !clientRects(toEdge(el, caret, back)).some((rect) => {
    const middle = (rect.top + rect.bottom) / 2;
    return back ? middle < line.top : middle > line.bottom;
  });
}
