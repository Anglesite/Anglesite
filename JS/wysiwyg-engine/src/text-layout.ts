import type { WysiwygEngine } from "./engine.js";
import type { RichTextEditor } from "./rich-text.js";
import type { BlockId, BlockNode, FormatKind, Op } from "./types.js";
import { findBlockElement } from "./selection.js";

export type TextAlign = "left" | "center" | "right" | "justify";
export type TextDirection = "ltr" | "rtl";

/** How a text looks on the page now, for the check marks in Format ▸ Text. */
export interface TextLayoutState {
  blockId: BlockId;
  align: TextAlign;
  direction: TextDirection;
}

/** What Format ▸ Font ▸ Copy Style copies. */
export interface CopiedStyle {
  formats: FormatKind[];
  /** Not there when the style is that of a post, which has no alignment. */
  align?: TextAlign;
}

/** The classes for alignment. The site's `global.css` has their rules (`TextAlignmentRules` in the app).
 *  The names are also those of Tailwind and Bootstrap, so a page from elsewhere can have them already. */
const ALIGN_CLASSES = ["text-start", "text-center", "text-end", "text-justify"] as const;
type AlignClass = (typeof ALIGN_CLASSES)[number];

/** The texts that can have an alignment and a direction of their own. Code goes from left to right. */
const LAYOUT_TAGS = new Set([
  "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "dt", "dd", "address", "blockquote", "figcaption", "caption", "th", "td", "div",
]);

/**
 * Alignment, writing direction and Copy Style for the host's Format menu. Alignment is a class on the
 * text, and direction its `dir`. Each is on the page only where the text would look different without it,
 * so a text that goes back to how it was has no attribute left over.
 *
 * The menu says left and right, as the owner sees them, and the class says start and end. So a text that
 * gets the other direction, or a translated copy of the page, has its alignment on the correct side.
 */
export class TextLayout {
  #engine: WysiwygEngine;
  #richText: RichTextEditor;
  #report: (state: TextLayoutState | null) => void;
  #doc: Document;
  #unsubscribe: () => void;
  #last = "";

  constructor(
    engine: WysiwygEngine,
    richText: RichTextEditor,
    report: (state: TextLayoutState | null) => void = () => {},
    doc: Document = document,
  ) {
    this.#engine = engine;
    this.#richText = richText;
    this.#report = report;
    this.#doc = doc;
    this.#unsubscribe = engine.onEvent(() => this.refresh());
  }

  dispose(): void {
    this.#unsubscribe();
  }

  /** Tells the host how the selected text looks now, if that changed. */
  refresh(): void {
    const state = this.state();
    const key = JSON.stringify(state);
    if (key === this.#last) return;
    this.#last = key;
    this.#report(state);
  }

  /** `null` with no text selected that can have a layout. */
  state(blockId: BlockId | null = this.#engine.selection.current): TextLayoutState | null {
    const found = this.#find(blockId);
    if (!found) return null;
    return { blockId: found.block.id, align: alignOf(found.el), direction: directionOf(found.el) };
  }

  /** Saves what was typed, and waits until the host has it. Its next read of the page's file is then
   *  of the page that the owner sees. */
  async settle(): Promise<void> {
    this.#richText.endUndoStep();
    for (let waits = 0; this.#engine.opQueue.isWaiting && waits < 150; waits++) await new Promise((done) => setTimeout(done, 20));
  }

  /** Aligns the text. `false` where it can't, or when the change wasn't saved. */
  async align(align: TextAlign, blockId: BlockId | null = this.#engine.selection.current): Promise<boolean> {
    const found = this.#find(blockId);
    if (!found) return false;
    const { el, block } = found;
    const current = block.props.class ?? null;
    if (current !== null && typeof current !== "string") return false;
    const before = ALIGN_CLASSES.filter((name) => el.classList.contains(name));
    el.classList.remove(...ALIGN_CLASSES);
    const own = alignOf(el) === align ? null : classFor(align, directionOf(el));
    if (own) el.classList.add(own);
    // The other classes stay as the page's file has them.
    const others = (current ?? "").replace(/(^|\s+)text-(?:start|center|end|justify)(?=\s|$)/g, "");
    const value = own ? `${others} ${own}`.trim() : others === current ? current : others.trim();
    if (el.classList.length === 0) el.removeAttribute("class");
    return this.#submit(block, "class", value === "" && current !== "" ? null : value, current, () => {
      el.classList.remove(...ALIGN_CLASSES);
      if (before.length > 0) el.classList.add(...before);
    });
  }

  /** Gives the text a direction. `false` where it can't, or when the change wasn't saved. */
  async direct(direction: TextDirection, blockId: BlockId | null = this.#engine.selection.current): Promise<boolean> {
    const found = this.#find(blockId);
    if (!found) return false;
    const { el, block } = found;
    const current = block.props.dir ?? null;
    const before = el.getAttribute("dir");
    el.removeAttribute("dir");
    const value = directionOf(el) === direction ? null : direction;
    if (value) el.setAttribute("dir", value);
    return this.#submit(block, "dir", value, current, () => {
      if (before === null) el.removeAttribute("dir");
      else el.setAttribute("dir", before);
    });
  }

  /** The style at the start of the selected text, or of the selected block. */
  copyStyle(): CopiedStyle | null {
    const state = this.state();
    const formats = state && this.#edited(state.blockId, () => this.#richText.styleAtSelection());
    return state && formats ? { formats, align: state.align } : null;
  }

  /**
   * Gives the selected text the formats of `style`, and takes the others in the Font menu off it. With no
   * text selected, all of the block gets it, and the alignment too, as in Pages.
   */
  async pasteStyle(style: CopiedStyle): Promise<boolean> {
    const state = this.state();
    if (!state) return false;
    const pasted = this.#edited(state.blockId, () => this.#richText.applyStyle(style.formats));
    if (pasted === null) return false;
    return pasted === "part" || !style.align ? true : this.align(style.align, this.#engine.selection.current);
  }

  /** What `read` gives while the block is being edited. A block that is only selected stays so. */
  #edited<T>(blockId: BlockId, read: () => T): T | null {
    const isEditing = this.#richText.activeBlockId === blockId;
    if (!isEditing) {
      if (this.#engine.modelSync.getBlock(blockId)?.textLocked) return null;
      this.#richText.enter(blockId, this.#doc, { preventScroll: true });
      if (this.#richText.activeBlockId !== blockId) return null;
      this.#doc.getSelection()?.removeAllRanges();
    }
    const result = read();
    if (!isEditing) this.#richText.exit();
    return result;
  }

  #find(blockId: BlockId | null): { el: HTMLElement; block: BlockNode } | null {
    const block = blockId === null ? undefined : this.#engine.modelSync.getBlock(blockId);
    if (!block || block.kind !== "text" || !LAYOUT_TAGS.has(block.componentName)) return null;
    const el = findBlockElement(block.id, this.#doc) as HTMLElement | null;
    return el ? { el, block } : null;
  }

  async #submit(
    block: BlockNode, propName: string, value: string | null, previousValue: Extract<Op, { kind: "setProp" }>["previousValue"],
    putBack: () => void,
  ): Promise<boolean> {
    if (value === previousValue) {
      this.refresh();
      return true;
    }
    this.#richText.endUndoStep();
    const answer = this.#engine.submit({ kind: "setProp", blockId: block.id, propName, value, previousValue });
    this.refresh();
    const result = await answer.catch(() => null);
    if (result?.status === "applied") return true;
    putBack();
    this.refresh();
    return false;
  }
}

function classFor(align: TextAlign, direction: TextDirection): AlignClass {
  if (align === "center") return "text-center";
  if (align === "justify") return "text-justify";
  return (align === "left") === (direction === "ltr") ? "text-start" : "text-end";
}

/** The text's own class says it first: a narrow page shows a justified text like any other. */
function alignOf(el: HTMLElement): TextAlign {
  const own = ALIGN_CLASSES.find((name) => el.classList.contains(name));
  const isRTL = directionOf(el) === "rtl";
  const value = own?.slice("text-".length) ?? el.ownerDocument.defaultView?.getComputedStyle(el).textAlign.replace(/^-(webkit|moz)-/, "") ?? "";
  switch (value) {
    case "center":
    case "justify":
    case "left":
    case "right":
      return value;
    case "end":
      return isRTL ? "left" : "right";
    default:
      return isRTL ? "right" : "left";
  }
}

function directionOf(el: HTMLElement): TextDirection {
  return el.ownerDocument.defaultView?.getComputedStyle(el).direction === "rtl" ? "rtl" : "ltr";
}
