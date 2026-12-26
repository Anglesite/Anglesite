import type { WysiwygEngine } from "./engine.js";
import type { RichTextEditor } from "./rich-text.js";
import type { BlockPlace } from "./model-ops.js";
import type { BlockId, BlockModel, BlockNode, BlockSpec, NewBlock, ParentRef } from "./types.js";
import { ROOT_PARENT_ID } from "./types.js";
import { BLOCK_ID_ATTR } from "./hit-test.js";
import { placeOf } from "./model-ops.js";
import { generateBlockId } from "./drag-drop.js";
import { blockRuns, endsWithBreak, plainSpaceBefore, sameRuns } from "./rich-text.js";
import { findBlockElement } from "./selection.js";
import { isAtEdge } from "./text-navigation.js";

/** What comes after a block when Return is pressed at its end. Return in the middle always makes
 *  two of the same. A block that isn't here (a button, a caption) can't be split or joined. */
const NEXT_TAG: Record<string, string> = {
  p: "p", li: "li", dt: "dd", dd: "dt", h1: "p", h2: "p", h3: "p", h4: "p", h5: "p", h6: "p",
};

/** The attributes the editor puts on a block's element, which a new block must not get, and `id`,
 *  which names one element only. */
const OWN_ATTRIBUTES = new Set([
  "id", "contenteditable", "tabindex", "aria-current", "aria-label", BLOCK_ID_ATTR,
  "data-astro-source-file", "data-astro-source-loc",
]);

/** What a block that isn't a text itself holds first. */
const FIRST_CHILD: Partial<Record<string, string>> = { ul: "li", ol: "li", blockquote: "p" };

/** A new, empty text block: a paragraph, a heading, or a list or quote with its first text. */
export function textBlock(tag: string): BlockSpec {
  const inside = FIRST_CHILD[tag];
  return {
    kind: inside ? "element" : "text", componentName: tag, props: {}, slots: {}, sourceSpan: [0, 0],
    ...(inside ? { children: [textBlock(inside)] } : {}),
  };
}

const PARAGRAPH: Omit<BlockSpec, "children"> = { kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0] };

/**
 * Return and Backspace in a page's text (#2831): Return starts a new paragraph, and in an empty
 * list item it ends the list. Backspace at the start of a heading, a list item or a quote makes it
 * a paragraph; at the start of a paragraph it joins it to the block before. Delete at the end joins
 * the block after.
 *
 * Each gesture changes the page's own elements first and moves the caret, then sends one
 * `replaceBlocks` op, so typing goes on without a wait and without a reload. When a gesture doesn't
 * apply, the key is left to the browser and to `RichTextEditor`.
 */
export class BlockTyping {
  #engine: WysiwygEngine;
  #richText: RichTextEditor;
  #doc: Document;

  constructor(engine: WysiwygEngine, richText: RichTextEditor, doc: Document = document) {
    this.#engine = engine;
    this.#richText = richText;
    this.#doc = doc;
  }

  /** Starts to take the keys. In the capture phase, so before `RichTextEditor`'s own listeners on the
   *  element, and after any listener on the document from before this call (`SlashMenu`). */
  listen(): this {
    this.#doc.addEventListener("keydown", this.#onKeydown, true);
    this.#doc.addEventListener("beforeinput", this.#onBeforeInput, true);
    return this;
  }

  dispose(): void {
    this.#doc.removeEventListener("keydown", this.#onKeydown, true);
    this.#doc.removeEventListener("beforeinput", this.#onBeforeInput, true);
  }

  #onKeydown = (event: KeyboardEvent): void => {
    if (event.isComposing || event.keyCode === 229) return;
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    let handled = false;
    // A held Return doesn't fill the page with empty paragraphs.
    if (event.key === "Enter") handled = event.repeat ? this.#canSplit() : this.split();
    else if (event.key === "Backspace") handled = this.toParagraph() || this.join("previous");
    else if (event.key === "Delete") handled = this.join("next");
    if (!handled) return;
    event.preventDefault();
    event.stopPropagation();
  };

  /** A new paragraph from another source than the Return key, such as dictation. */
  #onBeforeInput = (event: InputEvent): void => {
    if (event.inputType === "insertParagraph" && this.split()) event.preventDefault();
  };

  /** Splits the block at the caret. Returns `false`, and changes nothing, where it can't. */
  split(): boolean {
    const active = this.#active();
    const range = active && this.#range(active.el);
    if (!active || !range || !this.#canSplit()) return false;
    const { el, block, place } = active;
    if (blockRuns(el).length === 0 && this.#leavesOnReturn(active) && this.#takeOut(active)) return true;

    range.deleteContents();
    const rest = this.#doc.createRange();
    rest.setStart(range.startContainer, range.startOffset);
    rest.setEnd(el, el.childNodes.length);
    const tag = el.tagName.toLowerCase();
    let newEl = this.#emptyCopy(el, tag);
    newEl.append(rest.extractContents());
    const atEnd = blockRuns(newEl).length === 0;
    const runs = atEnd ? [] : blockRuns(newEl, { keepLastBreak: endsWithBreak(block.richText ?? []) });
    const nextTag = atEnd ? (NEXT_TAG[tag] as string) : tag;
    if (nextTag !== tag) newEl = this.#emptyCopy(el, nextTag);

    const next: NewBlock = {
      id: generateBlockId(), kind: "text", componentName: nextTag, slots: {}, sourceSpan: [0, 0], richText: runs,
      ...(nextTag === tag ? { props: withoutId(block.props), attrsFrom: block.id } : { props: slotOnly(block.props) }),
    };
    newEl.setAttribute(BLOCK_ID_ATTR, next.id);
    const kept = blockRuns(el);
    keepOpen(el, kept.length === 0);
    keepOpen(newEl, atEnd);
    el.after(newEl);

    this.#richText.adoptRuns(kept);
    this.#replace(place, [block], [{ ...block, richText: kept, attrsFrom: block.id }, next]);
    this.#edit(next.id, newEl, 0);
    return true;
  }

  /**
   * Turn Into in the host's menus: makes the text block a paragraph, a heading, a list or a quote
   * (`tag`), and the edit goes on in it. A list item can only leave its list, as a paragraph, and a
   * paragraph in a quote leaves the quote.
   * Without `blockId`, the selected block. Returns `false`, and changes nothing, where it can't.
   */
  turnInto(tag: string, blockId: BlockId | null = this.#engine.selection.current): boolean {
    const block = blockId === null ? undefined : this.#engine.modelSync.getBlock(blockId);
    if (blockId === null || block?.kind !== "text" || block.textLocked) return false;
    const isItem = block.componentName === "li";
    if (isItem && tag !== "p") return false;
    this.#richText.enter(blockId, this.#doc);
    const active = this.#active();
    if (active?.block.id !== blockId) return false;
    this.#richText.flush(); // what was typed is an Undo step of its own
    const inQuote = this.#engine.modelSync.current.blocks[active.place.parentId]?.componentName === "blockquote";
    if (isItem || (inQuote && tag === "p" && block.componentName === "p")) return this.#takeOut(active);
    if (!this.canPut() || (inQuote && tag === "blockquote")) return false;
    this.put(textBlock(tag), { keepsAttributes: true });
    return true;
  }

  /** Makes a paragraph of the heading, the list item or the first paragraph of a quote that the caret
   *  is at the start of. Returns `false`, and changes nothing, anywhere else. */
  toParagraph(): boolean {
    const active = this.#active();
    const range = active && this.#range(active.el);
    if (!active || !range?.collapsed || !isAtEdge(active.el, range, true)) return false;
    const { el, place } = active;
    if (/^h[1-6]$/i.test(el.tagName)) {
      if (!this.canPut()) return false;
      this.put(PARAGRAPH, { keepsAttributes: true });
      return true;
    }
    return (el.tagName === "LI" || place.index === 0) && this.#takeOut(active);
  }

  /** An empty list item, or an empty last paragraph of a quote. */
  #leavesOnReturn({ el, place }: ActiveBlock): boolean {
    return el.tagName === "LI" || place.index === place.siblings.length - 1;
  }

  /**
   * Takes a list item out of its list, or a paragraph out of its quote, as a paragraph between the
   * part before it and the part after it. Returns `false`, and changes nothing, where it can't.
   */
  #takeOut({ el, block, place }: ActiveBlock): boolean {
    const model = this.#engine.modelSync.current;
    const isItem = el.tagName === "LI";
    const outer = model.blocks[place.parentId];
    const outerEl = el.parentElement;
    const outerPlace = outer && placeOf(model, outer.id);
    if (!outer || !outerEl || !outerPlace || outerEl.getAttribute(BLOCK_ID_ATTR) !== outer.id) return false;
    if (!(isItem ? ["ul", "ol"] : ["blockquote"]).includes(outer.componentName) || !takesBlocks(model, outerPlace.parentId)) return false;
    // A list in a list item: a paragraph can't stand next to it without the item's text around it.
    if (model.blocks[outerPlace.parentId]?.componentName === "li") return false;
    // A quote's own place in a component can't go to a paragraph that keeps its own attributes.
    if (!isItem && "slot" in outer.props) return false;

    const oldRuns = block.richText ?? [];
    const runs = blockRuns(el, { keepLastBreak: endsWithBreak(oldRuns) });
    const { startContainer: caretNode, startOffset: caretOffset } = this.#range(el) ?? { startContainer: el, startOffset: 0 };
    const before = place.siblings.slice(0, place.index);
    const after = place.siblings.slice(place.index + 1);
    const part = (ids: BlockId[], id: BlockId): NewBlock => ({
      ...outer, id, attrsFrom: outer.id, slots: {}, ...(id === outer.id ? {} : { props: withoutId(outer.props) }),
      children: ids.map((child) => ({ ...(model.blocks[child] as BlockNode), existing: true })),
    });
    if (before.length + after.length === 0 && outer.commentInside) return false;
    const tailId = before.length > 0 ? generateBlockId() : outer.id;
    let paragraph: NewBlock;
    if (isItem) paragraph = { ...PARAGRAPH, id: generateBlockId(), props: { ...slotOnly(outer.props), ...idOnly(el, block) }, richText: runs };
    else if (sameRuns(runs, oldRuns)) paragraph = { ...block, existing: true };
    else paragraph = { ...block, richText: runs, attrsFrom: block.id };

    this.#richText.adoptRuns(runs);
    this.#richText.exit(); // moving the element would take the focus from it
    this.#replace(outerPlace, [outer], [
      ...(before.length > 0 ? [part(before, outer.id)] : []),
      paragraph,
      ...(after.length > 0 ? [part(after, tailId)] : []),
    ]);

    const following: ChildNode[] = [];
    for (let node = el.nextSibling; node; node = node.nextSibling) following.push(node);
    const target = isItem ? this.#emptyCopy(el, "p", false) : el;
    if (isItem) {
      target.setAttribute(BLOCK_ID_ATTR, paragraph.id);
      if (paragraph.props.id) target.id = el.id;
      target.append(...Array.from(el.childNodes));
      el.remove();
    }
    keepOpen(target, runs.length === 0);
    if (before.length === 0) {
      outerEl.before(target);
      if (after.length === 0) outerEl.remove();
    } else {
      outerEl.after(target);
      if (after.length > 0) {
        const tail = this.#emptyCopy(outerEl, outer.componentName);
        tail.setAttribute(BLOCK_ID_ATTR, tailId);
        tail.append(...following);
        target.after(tail);
      }
    }
    this.#edit(paragraph.id, target, 0);
    if (runs.length > 0) this.#caretAt(caretNode === el ? target : caretNode, caretOffset);
    return true;
  }

  /** Joins the block with the one before or after it, when the caret is at that edge. An empty
   *  block just goes away. Returns `false`, and changes nothing, where it can't. */
  join(direction: "previous" | "next"): boolean {
    const active = this.#active();
    const range = active && this.#range(active.el);
    if (!active || !range?.collapsed || !this.#isTypable(active.el)) return false;
    const back = direction === "previous";
    const isEmpty = blockRuns(active.el).length === 0;
    if (!isEmpty && !isAtEdge(active.el, range, back)) return false;

    const { place } = active;
    const otherId = place.siblings[place.index + (back ? -1 : 1)];
    const other = otherId === undefined ? undefined : this.#engine.modelSync.getBlock(otherId);
    const otherEl = other && (findBlockElement(other.id, this.#doc) as HTMLElement | null);
    if (!other || !otherEl) return false;
    if ((back ? active.block : other).commentBefore) {
      // The source has a comment here, which the page doesn't show. It stays, so the caret only goes on.
      if (other.kind === "text" && !other.textLocked && this.#isTypable(otherEl)) {
        this.#edit(other.id, otherEl, back ? otherEl.childNodes.length : 0);
      }
      return true;
    }
    if (other.kind !== "text" || other.textLocked || !this.#isTypable(otherEl)) {
      if (!isEmpty) return false;
      // Nothing to join, so only the empty block goes, and the owner is at what was next to it.
      this.#richText.abandon();
      this.#replace(place, back ? [other, active.block] : [active.block, other], [{ ...other, existing: true }]);
      active.el.remove();
      this.#engine.selection.select(other.id);
      return true;
    }

    this.#richText.flush(); // the op copies one of the blocks from the page's source as it is
    const block = this.#engine.modelSync.getBlock(active.block.id) ?? active.block;
    const current = { block, el: active.el };
    const [first, second] = back ? [{ block: other, el: otherEl }, current] : [current, { block: other, el: otherEl }];
    const removed = [first.block, second.block];
    if (blockRuns(first.el).length === 0) {
      this.#replace(place, removed, [{ ...second.block, existing: true }]);
      this.#edit(second.block.id, second.el, 0);
      first.el.remove();
    } else {
      if (blockRuns(second.el).length === 0) {
        this.#replace(place, removed, [{ ...first.block, existing: true }]);
        this.#edit(first.block.id, first.el, first.el.childNodes.length);
      } else {
        const last = first.el.lastChild;
        if (last instanceof this.#view().HTMLBRElement) last.remove(); // it only kept the line open
        const at = first.el.childNodes.length;
        first.el.append(...Array.from(second.el.childNodes));
        plainSpaceBefore(first.el, at);
        const runs = blockRuns(first.el, { keepLastBreak: endsWithBreak(second.block.richText ?? []) });
        this.#richText.adoptRuns(back ? [] : runs);
        this.#replace(place, removed, [{ ...first.block, richText: runs, attrsFrom: first.block.id }]);
        this.#edit(first.block.id, first.el, at);
      }
      second.el.remove();
    }
    return true;
  }

  /**
   * Puts the block the owner chose where the caret is. A text block or a list takes over the text
   * that is there, and the edit goes on in it. Any other block takes the place of an empty
   * paragraph, or goes after one with text, and is selected. After a line, the edit goes on in a new
   * paragraph.
   *
   * The block that takes over the text keeps its `id`, for the links to it. With `keepsAttributes`,
   * another paragraph or heading also keeps the class and the rest.
   */
  put(spec: BlockSpec, { keepsAttributes = false } = {}): void {
    const active = this.#active();
    if (!active || !this.canPut()) return;
    const { el, block, place } = active;
    const oldRuns = block.richText ?? [];
    const runs = blockRuns(el, { keepLastBreak: endsWithBreak(oldRuns) });
    const leaf = firstLeaf(spec);
    const props = { ...spec.props, ...slotOnly(block.props), ...(leaf.kind === "text" ? idOnly(el, block) : {}) };
    const id = generateBlockId();
    if (leaf === spec && spec.kind === "text" && spec.componentName === el.tagName.toLowerCase()) return;
    if (leaf.kind === "text") {
      // Read now: a live range loses its place when its nodes move.
      const { startContainer: caretNode, startOffset: caretOffset } = this.#range(el) ?? { startContainer: el, startOffset: 0 };
      let leafEl: HTMLElement | null = null;
      const keepsAll = keepsAttributes && leaf === spec;
      const build = (part: BlockSpec, partId: BlockId): { block: NewBlock; el: HTMLElement } => {
        const partEl = this.#emptyCopy(el, part.componentName, keepsAll);
        partEl.setAttribute(BLOCK_ID_ATTR, partId);
        if (part === spec && (keepsAll ? el.id : props.id)) partEl.id = el.id;
        const { children, ...own }: BlockSpec & { attrsFrom?: BlockId } = part !== spec ? part
          : keepsAll ? { ...part, props: block.props, attrsFrom: block.id }
          : { ...part, props };
        if (part === leaf) {
          leafEl = partEl;
          return { block: { ...own, id: partId, richText: runs }, el: partEl };
        }
        const inside = (children ?? []).map((child) => build(child, generateBlockId()));
        partEl.append(...inside.map((child) => child.el));
        return { block: { ...own, id: partId, children: inside.map((child) => child.block) }, el: partEl };
      };
      const built = build(spec, id);
      const target = leafEl as unknown as HTMLElement;
      target.append(...Array.from(el.childNodes));
      keepOpen(target, runs.length === 0);
      this.#richText.adoptRuns(runs);
      this.#replace(place, [block], [built.block]);
      el.after(built.el);
      this.#edit(target.getAttribute(BLOCK_ID_ATTR) as BlockId, target, 0);
      if (runs.length > 0) this.#caretAt(caretNode === el ? target : caretNode, caretOffset);
      el.remove();
      return;
    }
    const added: NewBlock = { ...spec, props, id, children: undefined };
    delete added.children;
    this.#richText.adoptRuns(runs);
    this.#richText.exit();
    // Text that is already saved stays byte for byte what it is in the source.
    const kept: NewBlock = sameRuns(runs, oldRuns) ? { ...block, existing: true } : { ...block, richText: runs, attrsFrom: block.id };
    const inserted = runs.length === 0 ? [added] : [kept, added];
    if (spec.componentName !== "hr") {
      this.#replace(place, [block], inserted);
      this.#engine.selection.select(id);
      return;
    }
    const next: NewBlock = { ...PARAGRAPH, id: generateBlockId(), props: slotOnly(block.props), richText: [] };
    this.#replace(place, [block], [...inserted, next]);
    const [line, nextEl] = [added, next].map((part) => {
      const partEl = this.#emptyCopy(el, part.componentName, false);
      partEl.setAttribute(BLOCK_ID_ATTR, part.id);
      return partEl;
    }) as [HTMLElement, HTMLElement];
    keepOpen(nextEl, true);
    el.after(line, nextEl);
    if (runs.length === 0) el.remove();
    this.#edit(next.id, nextEl, 0);
  }

  /** Not in a list: a heading or a picture can't stand between list items. */
  canPut(): boolean {
    const active = this.#active();
    return active !== null && /^(p|h[1-6])$/i.test(active.el.tagName);
  }

  #replace(place: BlockPlace, removed: BlockNode[], inserted: NewBlock[]): void {
    void this.#engine.submit({ kind: "replaceBlocks", parentId: place.parentId, slot: place.slot, removed, inserted });
  }

  #active(): ActiveBlock | null {
    const el = this.#richText.activeElement;
    const id = this.#richText.activeBlockId;
    if (!el || id === null || el.ownerDocument !== this.#doc || this.#richText.isHoldingForLinkEdit) return null;
    const model = this.#engine.modelSync.current;
    const block = model.blocks[id];
    const place = placeOf(model, id);
    return block && place && takesBlocks(model, place.parentId) ? { el, block, place } : null;
  }

  #canSplit(): boolean {
    const active = this.#active();
    return active !== null && this.#isTypable(active.el);
  }

  #isTypable(el: Element): boolean {
    return Object.hasOwn(NEXT_TAG, el.tagName.toLowerCase());
  }

  #range(el: Element): Range | null {
    const selection = this.#doc.getSelection();
    if (!selection || selection.rangeCount === 0) return null;
    const range = selection.getRangeAt(0);
    return el.contains(range.startContainer) && el.contains(range.endContainer) ? range : null;
  }

  /** A new, empty `<tag>` next to `el`: with its look when it is the same tag, else only with what
   *  Astro needs for the page's own styles to reach it. */
  #emptyCopy(el: Element, tag: string, same = tag === el.tagName.toLowerCase()): HTMLElement {
    const copy = this.#doc.createElement(tag);
    for (const { name, value } of Array.from(el.attributes)) {
      if (same ? !OWN_ATTRIBUTES.has(name) : name.startsWith("data-astro-cid-")) copy.setAttribute(name, value);
    }
    return copy;
  }

  /** Goes on with the edit in `el`, with the caret before its child at `offset`. */
  #edit(id: BlockId, el: HTMLElement, offset: number): void {
    this.#richText.enter(id, this.#doc);
    this.#engine.selection.select(id);
    const before = el.childNodes[offset - 1];
    const range = this.#doc.createRange();
    if (before?.nodeType === 3 /* Node.TEXT_NODE */) range.setStart(before, before.textContent?.length ?? 0);
    else range.setStart(el, offset);
    range.collapse(true);
    this.#select(range);
  }

  #caretAt(node: Node, offset: number): void {
    const range = this.#doc.createRange();
    range.setStart(node, offset);
    range.collapse(true);
    this.#select(range);
  }

  #select(range: Range): void {
    const selection = this.#doc.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(range);
  }

  #view(): Window & typeof globalThis {
    return this.#doc.defaultView as Window & typeof globalThis;
  }
}

/** The first block inside `spec` that has nothing inside it. */
function firstLeaf(spec: BlockSpec): BlockSpec {
  const child = spec.children?.[0];
  return child ? firstLeaf(child) : spec;
}

interface ActiveBlock {
  el: HTMLElement;
  block: BlockNode;
  place: BlockPlace;
}

/** Two blocks can't stand where a value is worked out (`{open && <p>…</p>}`), and such a parent has
 *  no tag of its own. */
function takesBlocks(model: BlockModel, parentId: ParentRef): boolean {
  const parent = parentId === ROOT_PARENT_ID ? undefined : model.blocks[parentId];
  return !parent || parent.kind === "fragment" || parent.componentName !== "";
}

function withoutId(props: BlockNode["props"]): BlockNode["props"] {
  const { id, ...rest } = props;
  void id;
  return rest;
}

/** What a block of another kind keeps: the place that its component shows it in (`slot="title"`). */
/** The block's `id`, for links to it. The model doesn't say when the source works one out
 *  (`id={slug}`), but then the page has another one. */
function idOnly(el: Element, { props }: BlockNode): BlockNode["props"] {
  return el.id !== "" && props.id === el.id ? { id: el.id } : {};
}

function slotOnly(props: BlockNode["props"]): BlockNode["props"] {
  return typeof props.slot === "string" ? { slot: props.slot } : {};
}

/** Gives an empty block the `<br>` that keeps its line open, so the caret has a place to be. */
function keepOpen(el: HTMLElement, isEmpty: boolean): void {
  if (isEmpty) el.replaceChildren(el.ownerDocument.createElement("br"));
}
