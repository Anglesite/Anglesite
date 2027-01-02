import type { BlockId } from "./types.js";
import type { WysiwygEngine } from "./engine.js";
import type { RichTextEditor } from "./rich-text.js";
import { findBlockElement } from "./selection.js";
import { BLOCK_ID_ATTR, blockIdForElement } from "./hit-test.js";
import { hasOwnSheet } from "./own-sheet.js";

/** Whether the page shows `element`. One with `display: contents` has no box of its own, so it shows
 *  when the element around it does. */
function isShown(element: Element): boolean {
  // jsdom has no layout, and no `checkVisibility`.
  if (!element.checkVisibility || element.checkVisibility({ visibilityProperty: true })) return true;
  const isContents = (el: Element) => getComputedStyle(el).display === "contents";
  if (!isContents(element) || getComputedStyle(element).visibility !== "visible") return false;
  let around = element.parentElement;
  while (around && isContents(around)) around = around.parentElement;
  return around?.checkVisibility() ?? false;
}

/**
 * Keyboard-only editing grammar (design doc §8.6). The blocks of a page are a tree, and the arrows walk
 * it as they walk an outline: Down and Up go to the next and the previous block on the page, in the
 * order in which a reader meets them, Right goes to the first block inside the selected one, and Left
 * to the block around it (the other way round in Arabic and Hebrew). Return enters text editing on the selected block, Escape exits the deepest active context first — text-editing (via
 * `RichTextEditor`'s own Escape handling, which stops propagation once it fires — see rich-text.ts),
 * then block-selected, then none. Tab walks focus into the native inspector's first prop field with
 * a block selected (Shift-Tab into the last field); the actual focus move is native-side (#1616),
 * so this class only requests it via `onFocusInspectorRequested` — `mount.ts` posts that request
 * across the bridge, same as this file's other host-bound signals. The request carries the
 * selected block's id rather than relying on the native side's own `selectedBlockId` mirror
 * already being in sync: that mirror is updated by a *separate* `selection-changed` bridge
 * message, posted and dispatched independently (final review, #1616) — without the id riding
 * along, a fast select-then-Tab could have the inspector focus request land against native's
 * still-stale prior selection.
 *
 * Listens on `document` (default `target`) rather than a specific block element, mirroring
 * `mount.ts`'s own `contextmenu` listener: whichever element already has focus (a block, or
 * nothing) is where these keys should apply, and re-deriving that per-block would just reduce to
 * `document.activeElement` anyway. `target` is overridable for tests and for a future breakpoint
 * frame's own `Document` (matching `findBlockElement`'s existing `root` parameter convention
 * elsewhere in this package — `hitTest` itself names its own equivalent parameter `doc`).
 */
export class KeyboardNavigation {
  #engine: WysiwygEngine;
  #richText: RichTextEditor;
  #target: GlobalEventHandlers;
  #onFocusInspectorRequested: (direction: "forward" | "backward", blockId: BlockId) => void;
  #onLockedText: (blockId: BlockId) => void;
  #onEditFormula: (blockId: BlockId) => void;
  #onKeydown = (event: Event) => this.#handleKeydown(event as KeyboardEvent);

  constructor(
    engine: WysiwygEngine,
    richText: RichTextEditor,
    target: GlobalEventHandlers = document,
    onFocusInspectorRequested: (direction: "forward" | "backward", blockId: BlockId) => void = () => {},
    /** Return on a block whose text can't be edited in place (`BlockNode.textLocked`, #2393):
     *  the host tells the owner why, since nothing else happens. */
    onLockedText: (blockId: BlockId) => void = () => {},
    /** Return on a formula that isn't in a text. */
    onEditFormula: (blockId: BlockId) => void = () => {},
  ) {
    this.#engine = engine;
    this.#richText = richText;
    this.#target = target;
    this.#onFocusInspectorRequested = onFocusInspectorRequested;
    this.#onLockedText = onLockedText;
    this.#onEditFormula = onEditFormula;
    target.addEventListener("keydown", this.#onKeydown);
  }

  dispose(): void {
    this.#target.removeEventListener("keydown", this.#onKeydown);
  }

  #handleKeydown(event: KeyboardEvent): void {
    // A live text-editing session owns arrows/Return/Escape for caret movement and text input.
    if (this.#richText.activeBlockId !== null) return;

    // Never hijack a modified keystroke: VoiceOver's own navigation is Control+Option+arrow, and
    // Cmd/Option-arrow are standard macOS caret/list motions this handler must not repurpose.
    if (event.metaKey || event.ctrlKey || event.altKey) return;

    switch (event.key) {
      case "ArrowDown":
        this.#moveSelection(1);
        event.preventDefault();
        break;
      case "ArrowUp":
        this.#moveSelection(-1);
        event.preventDefault();
        break;
      case "ArrowRight":
      case "ArrowLeft":
        if ((event.key === "ArrowRight") !== this.#isRightToLeft()) this.#selectFirstChild();
        else this.selectParent();
        event.preventDefault();
        break;
      case "Enter":
      case "Return":
        // A held key repeats: the Return that ended an edit must not start it again.
        if (!event.repeat && this.#enterTextEditingIfPossible()) event.preventDefault();
        else this.#keepInPage(event);
        break;
      case " ":
        this.#keepInPage(event);
        break;
      case "Escape":
        if (this.#engine.selection.current !== null) {
          this.#engine.selection.clear();
          event.preventDefault();
        }
        break;
      case "Tab": {
        const selected = this.#engine.selection.current;
        if (selected !== null) {
          this.#onFocusInspectorRequested(event.shiftKey ? "backward" : "forward", selected);
          event.preventDefault();
        }
        break;
      }
    }
  }

  /** Selects the block around the selected one, and ends an edit in its text first. Edit ▸ Select Parent
   *  calls this too. Returns whether there is one: a layout has no element of its own to select. */
  selectParent(): boolean {
    const selected = this.#selectedElement();
    const parent = blockIdForElement(selected?.parentElement ?? null);
    if (parent === null || !this.#isBlock(parent)) return false;
    if (this.#richText.activeBlockId !== null) this.#richText.exit();
    this.#engine.selection.select(parent);
    return true;
  }

  /** The focus is on the selected element, and a link or a button would act on these keys. */
  #keepInPage(event: KeyboardEvent): void {
    const target = event.target instanceof Element ? event.target : null;
    if (target?.matches("a, button, summary, input, select, textarea, video, audio") && target === this.#selectedElement()) {
      event.preventDefault();
    }
  }

  #isRightToLeft(): boolean {
    return getComputedStyle(this.#selectedElement() ?? document.documentElement).direction === "rtl";
  }

  #selectedElement(): Element | null {
    const selected = this.#engine.selection.current;
    return selected === null ? null : findBlockElement(selected);
  }

  #isBlock(id: string | null): id is BlockId {
    return id !== null && this.#engine.modelSync.current.blocks[id] !== undefined;
  }

  /** The blocks that the page shows, in the order of the page. A layout or a false condition renders no
   *  element, so the model alone would stop the arrows at something that nobody sees. */
  #visibleBlocks(root: ParentNode = document): BlockId[] {
    const ids = Array.from(root.querySelectorAll(`[${BLOCK_ID_ATTR}]`))
      .filter(isShown)
      .map((element) => element.getAttribute(BLOCK_ID_ATTR))
      .filter((id) => this.#isBlock(id));
    return [...new Set(ids)];
  }

  #moveSelection(delta: 1 | -1): void {
    const blocks = this.#visibleBlocks();
    const current = this.#engine.selection.current;
    const index = current === null ? -1 : blocks.indexOf(current);
    const next = index === -1 ? blocks.at(delta === 1 ? 0 : -1) : blocks[index + delta];
    if (next !== undefined) this.#engine.selection.select(next);
  }

  #selectFirstChild(): void {
    const selected = this.#selectedElement();
    const first = selected === null ? this.#visibleBlocks()[0] : this.#visibleBlocks(selected)[0];
    if (first !== undefined) this.#engine.selection.select(first);
  }

  #enterTextEditingIfPossible(): boolean {
    const selected = this.#engine.selection.current;
    if (selected === null) return false;
    const node = this.#engine.modelSync.current.blocks[selected];
    if (node && hasOwnSheet(node)) {
      this.#onEditFormula(selected);
      return true;
    }
    if (node?.textLocked) {
      this.#onLockedText(selected);
      return true;
    }
    if (!node || node.kind !== "text") return false;
    if (!findBlockElement(selected)) return false;
    this.#richText.enter(selected);
    return true;
  }
}
