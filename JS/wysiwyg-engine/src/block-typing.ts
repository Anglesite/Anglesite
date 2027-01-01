import type { WysiwygEngine } from "./engine.js";
import type { RichTextEditor } from "./rich-text.js";
import type { BlockPlace } from "./model-ops.js";
import type { BlockId, BlockModel, BlockNode, BlockSpec, NewBlock, ParentRef, RichTextRun } from "./types.js";
import { ROOT_PARENT_ID } from "./types.js";
import { BLOCK_ID_ATTR } from "./hit-test.js";
import { placeOf, showsInPlace } from "./model-ops.js";
import { generateBlockId } from "./drag-drop.js";
import { blockRuns, codeLines, codeOf, codeRuns, endsWithBreak, fillCode, isPlainCode, listsIn, plainSpaceBefore, plainText, sameRuns } from "./rich-text.js";
import { findBlockElement } from "./selection.js";
import { isAtEdge } from "./text-navigation.js";

/** What comes after a block when Return is pressed at its end. Return in the middle always makes
 *  two of the same. A block that isn't here (a button, a caption) can't be split or joined. */
const NEXT_TAG: Record<string, string> = {
  p: "p", li: "li", dt: "dd", dd: "dt", h1: "p", h2: "p", h3: "p", h4: "p", h5: "p", h6: "p", address: "p",
};

/** The attributes the editor puts on a block's element, which a new block must not get, and `id`,
 *  which names one element only. */
const OWN_ATTRIBUTES = new Set([
  "id", "contenteditable", "tabindex", "aria-current", "aria-label", BLOCK_ID_ATTR,
  "data-astro-source-file", "data-astro-source-loc",
]);

/** What a new block that isn't a text itself holds. */
const NEW_CHILDREN: Partial<Record<string, string[]>> = { ul: ["li"], ol: ["li"], dl: ["dt", "dd"], blockquote: ["p"] };

/** Attributes of a numbered list that no other list has. */
const NUMBERING = ["start", "reversed", "type"];

/** A new, empty text block: a paragraph, a heading, or a list or quote with its first text. */
export function textBlock(tag: string): BlockSpec {
  const inside = NEW_CHILDREN[tag];
  return {
    kind: inside ? "element" : "text", componentName: tag, props: {}, slots: {}, sourceSpan: [0, 0],
    ...(inside ? { children: inside.map(textBlock) } : {}),
  };
}

/** Only its own kind of block can be in it, or only text (`WYSIWYGBlockPalette.holdsOwnKind`). */
const HOLDS_OWN_KIND = new Set([
  "ul", "ol", "li", "dl", "table", "thead", "tbody", "tfoot", "tr", "menu", "picture", "select", "hgroup",
  "p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "button", "label", "summary", "legend",
]);

/** A part of a list or a table, or the last thing in a figure. A component can be the list: the template's
 *  `Steps` holds `<li>`. */
const LIST_PARTS = new Set(["li", "dt", "dd", "caption", "thead", "tbody", "tfoot", "tr", "th", "td", "figcaption"]);

/** Return in an empty last paragraph goes on after one of these. */
const LEFT_BY_RETURN = new Set(["article", "section", "aside", "header", "footer", "hgroup", "nav", "details"]);

const PARAGRAPH: Omit<BlockSpec, "children"> = { kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0] };

/**
 * Return, Backspace and Tab in a page's text (#2831): Return starts a new paragraph, and in an empty
 * list item it ends the list. Tab puts a list item in a list in the item before it, and Shift-Tab
 * takes it out again. Backspace at the start of a heading, a list item or a quote makes it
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
    if (event.metaKey || event.ctrlKey || event.altKey || (event.shiftKey && event.key !== "Tab")) return;
    if (event.key === "Enter" && this.#richText.hasSelectedFormula) return; // it opens the formula
    let handled = false;
    // A held Return doesn't fill the page with empty paragraphs.
    if (event.key === "Enter") handled = event.repeat ? this.#canSplit() : this.split();
    else if (event.key === "Backspace") handled = this.toParagraph() || this.join("previous");
    else if (event.key === "Delete") handled = this.join("next");
    else if (event.key === "Tab" && this.isInList) {
      // At the edge of the list too: a Tab that sometimes leaves the text would be a surprise.
      if (event.shiftKey) this.unnest();
      else this.nest();
      handled = true;
    }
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
    const range = active && this.#range(active.text);
    if (!active || !range) return false;
    if (this.#goToEmptyNext(active, range)) return true;
    if (!this.#canSplit()) return false;
    const { el, text, block, place } = active;
    if (blockRuns(text).length === 0 && this.#leavesOnReturn(active) &&
      (this.#leave(active) || (this.#endsSection(active) && this.#takeOut(active)))) return true;

    range.deleteContents();
    const rest = this.#doc.createRange();
    rest.setStart(range.startContainer, range.startOffset);
    rest.setEnd(text, text.childNodes.length);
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
    const kept = blockRuns(text);
    keepOpen(text, kept.length === 0);
    keepOpen(newEl, atEnd);
    el.after(newEl);

    // The lists in an item stay after the text that they came after.
    const lists = this.#childrenOf(block);
    if (lists.length > 0) next.children = lists;
    newEl.append(...listsIn(el));
    this.#richText.adoptRuns(kept);
    this.#replace(place, [block], [{ ...block, slots: {}, richText: kept, attrsFrom: block.id }, next]);
    this.#edit(next.id, newEl, 0);
    return true;
  }

  /** Return at the end of a title goes to the empty paragraph that a new section or `<details>` has for
   *  its text. A second one there would stay empty on the page. */
  #goToEmptyNext({ el, text, place }: ActiveBlock, range: Range): boolean {
    if (!/^(h[1-6]|summary)$/.test(el.localName) || !range.collapsed) return false;
    const rest = this.#doc.createRange();
    rest.setStart(range.startContainer, range.startOffset);
    rest.setEnd(text, text.childNodes.length);
    const restEl = this.#doc.createElement("p");
    restEl.append(rest.cloneContents());
    if (blockRuns(restEl).length > 0) return false;
    const next = this.#block(place.siblings[place.index + 1]);
    const nextEl = next && (findBlockElement(next.id, this.#doc) as HTMLElement | null);
    if (!nextEl || next.componentName !== "p" || next.textLocked || next.richText?.length !== 0) return false;
    this.#edit(next.id, nextEl, 0);
    return true;
  }

  /**
   * The text types in the host's Format menu: makes the text block a paragraph, a heading, code, an
   * address, a list or a quote (`tag`), and the edit goes on in it. A list item leaves its list as a
   * paragraph, or its whole list becomes the other kind, bulleted or numbered. A term or a description
   * leaves its list with the rest of its group. A paragraph in a quote leaves the quote.
   * Without `blockId`, the selected block. Returns `false`, and changes nothing, where it can't.
   */
  turnInto(tag: string, blockId: BlockId | null = this.#engine.selection.current): boolean {
    const block = blockId === null ? undefined : this.#engine.modelSync.getBlock(blockId);
    if (blockId === null || block?.kind !== "text" || block.textLocked) return false;
    const isItem = block.componentName === "li";
    const isTerm = block.componentName === "dt" || block.componentName === "dd";
    if ((isItem && !["p", "ul", "ol"].includes(tag)) || (isTerm && tag !== "p")) return false;
    this.#richText.enter(blockId, this.#doc);
    const active = this.#active();
    if (active?.block.id !== blockId) return false;
    this.#richText.flush(); // what was typed is an Undo step of its own
    if (isItem && tag !== "p") return this.#changeList(tag);
    if (isTerm) return this.#takeGroupOut();
    const inQuote = this.#engine.modelSync.current.blocks[active.place.parentId]?.componentName === "blockquote";
    if (isItem || (inQuote && tag === "p" && block.componentName === "p")) return this.#takeOut(active);
    const isCode = active.el.localName === "pre";
    if (!(isCode ? isPlainCode(active.el) : this.canPut()) || (inQuote && tag === "blockquote")) return false;
    this.#put(textBlock(tag), !isCode && tag !== "pre");
    return true;
  }

  /** Makes the list that the item is in a `ul` or an `ol`. The lists in it stay what they are. */
  #changeList(tag: string): boolean {
    const active = this.#savedItem();
    const list = active && this.#block(active.place.parentId);
    const place = list && placeOf(this.#engine.modelSync.current, list.id);
    const listEl = active?.el.parentElement;
    if (!list || !place || !isList(list) || !this.#canRebuild(list) || listEl?.getAttribute(BLOCK_ID_ATTR) !== list.id) return false;
    if (list.componentName === tag) return true;
    let changed: NewBlock = { ...this.#rebuilt(list), componentName: tag };
    if (NUMBERING.some((name) => name in list.props)) {
      // The rest is written again from the model, which must have all of it.
      const props = Object.fromEntries(Object.entries(list.props).filter(([name]) => !NUMBERING.includes(name)));
      if (list.commentInside || Object.values(props).some((value) => typeof value !== "string")) return false;
      const { attrsFrom, ...own } = changed;
      void attrsFrom;
      changed = { ...own, props };
    }
    this.#moveItem(active, () => {
      this.#replace(place, [list], [{ ...changed, children: this.#childrenOf(list) }]);
      const newEl = this.#emptyCopy(listEl, tag, true);
      for (const name of NUMBERING) newEl.removeAttribute(name);
      if (listEl.id) newEl.id = listEl.id;
      newEl.setAttribute(BLOCK_ID_ATTR, list.id);
      newEl.append(...Array.from(listEl.childNodes));
      listEl.replaceWith(newEl);
    });
    return true;
  }

  /**
   * Takes a term and its descriptions out of a description list, as paragraphs. They go together,
   * because a description with no term, or a term with none, isn't a list that a reader can follow. An
   * empty one just goes away, but not the one that is being edited.
   */
  #takeGroupOut(): boolean {
    this.#richText.flush();
    const active = this.#active();
    const model = this.#engine.modelSync.current;
    const list = active && this.#block(active.place.parentId);
    const outerPlace = list && placeOf(model, list.id);
    const listEl = active?.el.parentElement;
    if (!list || !outerPlace || list.componentName !== "dl" || list.commentInside || !takesBlocks(model, outerPlace.parentId)) return false;
    if (listEl?.getAttribute(BLOCK_ID_ATTR) !== list.id || !this.#canRebuild(list)) return false;

    const { siblings, index } = active.place;
    const tagAt = (i: number): string | undefined => this.#block(siblings[i])?.componentName;
    let first = index;
    while (tagAt(first) === "dd" && first > 0) first--;
    while (tagAt(first - 1) === "dt" && tagAt(first) === "dt") first--;
    let end = first;
    while (tagAt(end) === "dt") end++;
    while (tagAt(end) === "dd") end++;
    const group = siblings.slice(first, end).map((id) => ({ block: this.#block(id)!, el: findBlockElement(id, this.#doc) as HTMLElement | null }));
    if (group.some(({ block, el }) => block.kind !== "text" || block.textLocked || !el)) return false;

    const { node, offset } = this.#caretIn(active);
    const kept = group.filter(({ block }) => block.id === active.block.id || (block.richText ?? []).length > 0);
    const paragraphs = kept.map(({ block, el }) => {
      const target = this.#emptyCopy(el!, "p", false);
      const id = generateBlockId();
      const props = { ...slotOnly(list.props), ...idOnly(el!, block) };
      if (props.id) target.id = el!.id;
      target.setAttribute(BLOCK_ID_ATTR, id);
      return { el: target, from: el!, block: { ...PARAGRAPH, id, props, richText: block.richText ?? [] } satisfies NewBlock };
    });
    const before = siblings.slice(0, first);
    const after = siblings.slice(end);
    const tailId = before.length > 0 ? generateBlockId() : list.id;
    const part = (ids: BlockId[], id: BlockId): NewBlock => ({
      ...this.#rebuilt(list), id, ...(id === list.id ? {} : { props: withoutId(list.props) }),
      children: ids.map((child) => ({ ...(model.blocks[child] as BlockNode), existing: true })),
    });
    const current = paragraphs[kept.findIndex(({ block }) => block.id === active.block.id)]!;

    this.#richText.exit(); // moving the element would take the focus from it
    this.#replace(outerPlace, [list], [
      ...(before.length > 0 ? [part(before, list.id)] : []),
      ...paragraphs.map((paragraph) => paragraph.block),
      ...(after.length > 0 ? [part(after, tailId)] : []),
    ]);
    const afterEls = after.map((id) => findBlockElement(id, this.#doc)).filter((el) => el !== null);
    for (const { el, from, block } of paragraphs) {
      el.append(...Array.from(from.childNodes));
      keepOpen(el, block.richText.length === 0);
    }
    for (const { el } of group) el!.remove();
    const shown: Element[] = paragraphs.map((paragraph) => paragraph.el);
    if (after.length > 0 && before.length > 0) {
      const tail = this.#emptyCopy(listEl, "dl");
      tail.setAttribute(BLOCK_ID_ATTR, tailId);
      tail.append(...afterEls);
      shown.push(tail);
    }
    if (before.length > 0) listEl.after(...shown);
    else {
      listEl.before(...shown);
      if (after.length === 0) listEl.remove();
    }
    this.#edit(current.block.id, current.el, 0);
    if (current.block.richText.length > 0) this.#caretAt(node === active.el ? current.el : node, offset);
    return true;
  }

  /** Makes a paragraph of the heading, the list item or the first paragraph of a quote that the caret
   *  is at the start of. Returns `false`, and changes nothing, anywhere else. */
  toParagraph(): boolean {
    const active = this.#active();
    const range = active && this.#range(active.text);
    if (!active || !range?.collapsed || !isAtEdge(active.text, range, true)) return false;
    const { el, place } = active;
    if (/^h[1-6]$/i.test(el.tagName)) {
      if (!this.canPut()) return false;
      this.#put(PARAGRAPH, true);
      return true;
    }
    return (el.tagName === "LI" || place.index === 0) && this.#leave(active);
  }

  /** Backspace in an empty code block makes it a paragraph. Returns `false` in any other text. */
  leaveEmptyCode(): boolean {
    const active = this.#active();
    if (!active || active.el.localName !== "pre" || (active.text.textContent ?? "") !== "") return false;
    const { el, block, place } = active;
    const next: NewBlock = { ...PARAGRAPH, id: generateBlockId(), props: slotOnly(block.props), richText: [] };
    const nextEl = this.#emptyCopy(el, "p");
    nextEl.setAttribute(BLOCK_ID_ATTR, next.id);
    keepOpen(nextEl, true);
    this.#richText.endUndoStep();
    this.#replace(place, [this.#block(block.id) ?? block], [next]);
    el.after(nextEl);
    this.#edit(next.id, nextEl, 0);
    el.remove();
    return true;
  }

  /** A list item in a list item moves out one level. Any other leaves its list, and a paragraph its quote. */
  #leave(active: ActiveBlock): boolean {
    if (active.el.tagName === "DT") return this.#takeGroupOut();
    const inQuote = this.#block(active.place.parentId)?.componentName === "blockquote";
    return this.unnest() || ((active.el.tagName === "LI" || inQuote) && this.#takeOut(active));
  }

  /** Whether the caret is in the text of a list item, where Tab has a meaning. */
  get isInList(): boolean {
    return this.#active()?.el.tagName === "LI";
  }

  /**
   * Increase and Decrease List Level in the host's menu, which do what Tab and Shift-Tab do. Without
   * `blockId`, for the selected block. Returns `false`, and changes nothing, where it can't.
   */
  indent(direction: "in" | "out", blockId: BlockId | null = this.#engine.selection.current): boolean {
    const block = this.#block(blockId ?? undefined);
    if (blockId === null || block?.kind !== "text" || block.componentName !== "li" || block.textLocked) return false;
    this.#richText.enter(blockId, this.#doc);
    return direction === "in" ? this.nest() : this.unnest();
  }

  /** Tab: puts the list item in a list at the end of the item before it. Returns `false`, and changes
   *  nothing, where it can't: the first item of a list has none before it. */
  nest(): boolean {
    const active = this.#savedItem();
    if (!active) return false;
    const { el, block, place } = active;
    const list = this.#block(place.parentId);
    const previous = this.#block(place.siblings[place.index - 1]);
    const previousEl = previous && findBlockElement(previous.id, this.#doc);
    // A comment between the two would be deleted.
    if (!list || !isList(list) || !previous || !previousEl || block.commentBefore || !this.#canRebuild(previous)) return false;
    const children = this.#childrenOf(previous);
    const last = children.at(-1);
    const isNew = !last || !isList(last);
    if (!isNew && !this.#canRebuild(last)) return false;
    const target: NewBlock = isNew
      ? { kind: "element", componentName: list.componentName, props: {}, slots: {}, sourceSpan: [0, 0], id: generateBlockId() }
      : { ...this.#rebuilt(last), children: this.#childrenOf(last) };
    target.children = [...(target.children ?? []), { ...block, existing: true }];
    const targetEl = isNew ? this.#emptyCopy(el, list.componentName) : findBlockElement(last.id, this.#doc);
    if (!targetEl) return false;

    this.#moveItem(active, () => {
      this.#replace(place, [previous, block], [
        { ...this.#rebuilt(previous), children: [...(isNew ? children : children.slice(0, -1)), target] },
      ]);
      targetEl.append(el);
      if (!isNew) return;
      targetEl.setAttribute(BLOCK_ID_ATTR, target.id);
      previousEl.append(targetEl);
    });
    return true;
  }

  /**
   * Shift-Tab: moves a list item out of the list that is in another item, to after that item. The items
   * after it come along, in a list of its own, so nothing changes its place on the page. Returns
   * `false`, and changes nothing, where it can't.
   */
  unnest(): boolean {
    const active = this.#savedItem();
    if (!active) return false;
    const { el, block, place } = active;
    const model = this.#engine.modelSync.current;
    const list = this.#block(place.parentId);
    const outer = this.#block(list && placeOf(model, list.id)?.parentId);
    const outerPlace = outer && placeOf(model, outer.id);
    if (!list || !isList(list) || !outer || !outerPlace || outer.componentName !== "li" || !this.#canRebuild(outer) || !this.#canRebuild(list)) return false;
    const around = this.#childrenOf(outer);
    if (around.at(-1)?.id !== list.id || !takesBlocks(model, outerPlace.parentId)) return false;
    const listEl = el.parentElement;
    const outerEl = listEl?.parentElement;
    if (!outerEl || listEl.getAttribute(BLOCK_ID_ATTR) !== list.id || outerEl.getAttribute(BLOCK_ID_ATTR) !== outer.id) return false;

    const items = this.#childrenOf(list);
    const before = items.slice(0, place.index);
    const after = items.slice(place.index + 1);
    const own = this.#childrenOf(block);
    const last = after.length > 0 ? own.at(-1) : undefined; // the list that the items after it go in
    if ((after.length > 0 && !this.#canRebuild(block)) || (last && !this.#canRebuild(last))) return false;
    // With no list left here, a comment in it would be deleted.
    if (list.commentInside && before.length === 0 && (after.length === 0 || last)) return false;
    const moved: NewBlock = after.length === 0 ? { ...block, existing: true } : this.#rebuilt(block);
    const tailId = before.length > 0 ? generateBlockId() : list.id;
    if (last) {
      moved.children = [...own.slice(0, -1), { ...this.#rebuilt(last), children: [...this.#childrenOf(last), ...after] }];
    } else if (after.length > 0) {
      moved.children = [{ ...this.#rebuilt(list), id: tailId, ...(before.length > 0 ? { props: withoutId(list.props) } : {}), children: after }];
    }
    const left = [...around.slice(0, -1), ...(before.length > 0 ? [{ ...this.#rebuilt(list), children: before }] : [])];
    const following: ChildNode[] = [];
    for (let node = el.nextSibling; node; node = node.nextSibling) following.push(node);
    const lastEl = last && findBlockElement(last.id, this.#doc);
    if (last && !lastEl) return false;

    this.#moveItem(active, () => {
      this.#replace(outerPlace, [outer], [{ ...this.#rebuilt(outer), ...(left.length > 0 ? { children: left } : {}) }, moved]);
      outerEl.after(el);
      if (lastEl) lastEl.append(...following);
      else if (after.length > 0) {
        const tail = before.length > 0 ? this.#emptyCopy(listEl, list.componentName) : listEl;
        tail.setAttribute(BLOCK_ID_ATTR, tailId);
        tail.append(...following);
        el.append(tail);
      }
      if (before.length === 0 && listEl.parentElement === outerEl) listEl.remove();
    });
    return true;
  }

  /** The list item being edited, with what was typed saved, so it can move as it is in the source. */
  #savedItem(): ActiveBlock | null {
    if (!this.isInList) return null;
    this.#richText.flush();
    return this.#active();
  }

  /** Lets `move` change the item's place, and goes on with the edit at the same place in its text. */
  #moveItem(active: ActiveBlock, move: () => void): void {
    const { node, offset } = this.#caretIn(active);
    this.#richText.exit(); // moving the element would take the focus from it
    move();
    this.#edit(active.block.id, active.el, 0);
    this.#caretAt(node, offset);
  }

  #block(id: BlockId | undefined): BlockNode | undefined {
    return id === undefined ? undefined : this.#engine.modelSync.current.blocks[id];
  }

  /** The blocks in `block`, to put back as they are. */
  #childrenOf(block: BlockNode): NewBlock[] {
    return Object.values(block.slots).flat().map((id) => ({ ...(this.#block(id) as BlockNode), existing: true }));
  }

  /** `block` with its own text and attributes, for other children than it has now. */
  #rebuilt(block: BlockNode): NewBlock {
    const { existing, ...own } = block as NewBlock;
    void existing;
    return { ...own, attrsFrom: block.id, slots: {} };
  }

  /** Whether the page model knows all that `block` holds: no live value, and no text next to a block. */
  #canRebuild(block: BlockNode): boolean {
    return !block.textLocked && this.#childrenOf(block).every((child) => child.componentName !== "");
  }

  /** An empty list item, or an empty last paragraph of a quote or a section. */
  #leavesOnReturn({ el, place }: ActiveBlock): boolean {
    return el.tagName === "LI" || place.index === place.siblings.length - 1;
  }

  /** Whether the block is the last one of two or more in a section. A section with nothing else in it
   *  would go away with its last paragraph, and it can be a part of the page's design. */
  #endsSection({ place }: ActiveBlock): boolean {
    return place.index > 0 && place.index === place.siblings.length - 1 &&
      LEFT_BY_RETURN.has(this.#block(place.parentId)?.componentName ?? "");
  }

  /**
   * Takes a list item out of its list, or a paragraph out of its quote or section, as a paragraph between
   * the part before it and the part after it. Lists in the item come after the paragraph. Returns `false`,
   * and changes nothing, where it can't.
   */
  #takeOut(active: ActiveBlock): boolean {
    const { el, text, block, place } = active;
    const model = this.#engine.modelSync.current;
    const isItem = el.tagName === "LI";
    const outer = model.blocks[place.parentId];
    const outerEl = el.parentElement;
    const outerPlace = outer && placeOf(model, outer.id);
    if (!outer || !outerEl || !outerPlace || outerEl.getAttribute(BLOCK_ID_ATTR) !== outer.id) return false;
    const isIn = isItem ? isList(outer) : outer.componentName === "blockquote" || LEFT_BY_RETURN.has(outer.componentName);
    if (!isIn || !takesBlocks(model, outerPlace.parentId)) return false;
    // A list in a list item: a paragraph can't stand next to it without the item's text around it.
    if (model.blocks[outerPlace.parentId]?.componentName === "li") return false;
    // A quote's own place in a component can't go to a paragraph that keeps its own attributes.
    if (!isItem && "slot" in outer.props) return false;

    const oldRuns = block.richText ?? [];
    const runs = blockRuns(text, { keepLastBreak: endsWithBreak(oldRuns) });
    const { node: caretNode, offset: caretOffset } = this.#caretIn(active);
    const lists = isItem ? this.#childrenOf(block) : [];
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
      ...lists,
      ...(after.length > 0 ? [part(after, tailId)] : []),
    ]);

    const following: ChildNode[] = [];
    for (let node = el.nextSibling; node; node = node.nextSibling) following.push(node);
    const listEls = listsIn(el);
    const target = isItem ? this.#emptyCopy(el, "p", false) : el;
    if (isItem) {
      target.setAttribute(BLOCK_ID_ATTR, paragraph.id);
      if (paragraph.props.id) target.id = el.id;
      for (const list of listEls) list.remove();
      target.append(...Array.from(el.childNodes));
      el.remove();
    }
    keepOpen(target, runs.length === 0);
    if (before.length === 0) {
      outerEl.before(target, ...listEls);
      if (after.length === 0) outerEl.remove();
    } else {
      outerEl.after(target, ...listEls);
      if (after.length > 0) {
        const tail = this.#emptyCopy(outerEl, outer.componentName);
        tail.setAttribute(BLOCK_ID_ATTR, tailId);
        tail.append(...following);
        (listEls.at(-1) ?? target).after(tail);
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
    const range = active && this.#range(active.text);
    if (!active || !range?.collapsed || !this.#isTypable(active.el)) return false;
    const back = direction === "previous";
    const isEmpty = blockRuns(active.text).length === 0;
    if (!isEmpty && !isAtEdge(active.text, range, back)) return false;

    const { place } = active;
    // What comes next in the page is in the item's own list, not in the block after it.
    if (listsIn(active.el).length > 0) return true;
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
    const toCode = other.kind === "text" && !other.textLocked && otherEl.localName === "pre";
    if (other.kind !== "text" || other.textLocked || !this.#isTypable(otherEl)) {
      const goOn = (): void => this.#edit(other.id, otherEl, back ? (codeOf(otherEl) ?? otherEl).childNodes.length : 0);
      if (!isEmpty) {
        // Code and other text aren't joined, so the caret only goes there.
        if (toCode) goOn();
        return toCode;
      }
      // Nothing to join, so only the empty block goes, and the owner is at what was next to it.
      this.#richText.abandon();
      this.#replace(place, back ? [other, active.block] : [active.block, other], [{ ...other, existing: true }]);
      active.el.remove();
      if (toCode) goOn();
      else this.#engine.selection.select(other.id);
      return true;
    }

    if (back && listsIn(otherEl).length > 0) return true; // the end of its list comes before this text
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
      const lists = this.#childrenOf(second.block);
      if (blockRuns(second.el).length === 0 && lists.length === 0) {
        this.#replace(place, removed, [{ ...first.block, existing: true }]);
        this.#edit(first.block.id, first.el, first.el.childNodes.length);
      } else {
        const last = first.el.lastChild;
        if (last instanceof this.#view().HTMLBRElement) last.remove(); // it only kept the line open
        const at = first.el.childNodes.length;
        if (lists.length > 0) this.#richText.exit(); // the edit goes on in the text next to them
        first.el.append(...Array.from(second.el.childNodes));
        plainSpaceBefore(first.el, first.el.childNodes[at]);
        const runs = blockRuns(first.el, { keepLastBreak: endsWithBreak(second.block.richText ?? []) });
        this.#richText.adoptRuns(back ? [] : runs);
        this.#replace(place, removed, [{
          ...first.block, richText: runs, attrsFrom: first.block.id, ...(lists.length > 0 ? { slots: {}, children: lists } : {}),
        }]);
        this.#edit(first.block.id, first.el, at);
      }
      second.el.remove();
    }
    return true;
  }

  /**
   * Puts the block the owner chose where the caret is. A text block or a list takes over the text
   * that is there, and the edit goes on in it. Any other block, such as a component or a table, takes
   * the place of an empty paragraph, or goes after one with text. The edit goes on in a new table, any
   * other block is selected, and after a line the edit goes on in a new paragraph.
   *
   * The block that takes over the text keeps its `id`, for the links to it.
   */
  put(spec: BlockSpec): void {
    if (this.canAdd()) this.#put(spec, false);
  }

  /** `put` for the text types of the menu too, which also change code. With `keepsAttributes`, another
   *  paragraph or heading also keeps the class and the rest. */
  #put(spec: BlockSpec, keepsAttributes: boolean): void {
    const active = this.#active();
    if (!active) return;
    const { el, block, place } = active;
    const oldRuns = block.richText ?? [];
    const isCode = el.localName === "pre";
    const content = isCode ? linesOf(el) : null;
    const runs = content ? blockRuns(content) : blockRuns(el, { keepLastBreak: endsWithBreak(oldRuns) });
    const leaf = firstLeaf(spec);
    const props = { ...spec.props, ...slotOnly(block.props), ...(leaf.kind === "text" ? idOnly(el, block) : {}) };
    const id = generateBlockId();
    if (leaf === spec && spec.kind === "text" && spec.componentName === el.tagName.toLowerCase()) return;
    const isComponent = spec.kind === "astro" || spec.kind === "custom-element";
    if (leaf.kind === "text" && !isComponent && spec.componentName !== "table") {
      // Read now: a live range loses its place when its nodes move.
      const { startContainer: caretNode, startOffset: caretOffset } = this.#range(el) ?? { startContainer: el, startOffset: 0 };
      const code = leaf.componentName === "pre"
        ? plainText(runs).replaceAll("\u00a0", " ") // a browser writes some typed spaces that way
        : null;
      // With no text to take over, the block has the words that it comes with.
      const startRuns = runs.length === 0 ? (leaf.richText ?? []) : [];
      const newRuns = startRuns.length > 0 ? startRuns : code === null ? runs : codeRuns(code);
      let leafEl: HTMLElement | null = null;
      const keepsAll = keepsAttributes && leaf === spec;
      const build = (part: BlockSpec, partId: BlockId): { block: NewBlock; el: HTMLElement } => {
        const partEl = this.#emptyCopy(el, part.componentName, keepsAll);
        partEl.setAttribute(BLOCK_ID_ATTR, partId);
        if (!keepsAll) setProps(partEl, part.props);
        if (part === spec && (keepsAll ? el.id : props.id)) partEl.id = el.id;
        const { children, ...own }: BlockSpec & { attrsFrom?: BlockId } = part !== spec ? part
          : keepsAll ? { ...part, props: block.props, attrsFrom: block.id }
          : { ...part, props };
        if (part === leaf) {
          leafEl = partEl;
          return { block: { ...own, id: partId, richText: newRuns }, el: partEl };
        }
        if (part.kind === "text") {
          showRuns(partEl, part.richText); // such as the description of a new term
          return { block: { ...own, id: partId, richText: part.richText ?? [] }, el: partEl };
        }
        const inside = (children ?? []).map((child) => build(child, generateBlockId()));
        partEl.append(...inside.map((child) => child.el));
        return { block: { ...own, id: partId, children: inside.map((child) => child.block) }, el: partEl };
      };
      const built = build(spec, id);
      const target = leafEl as unknown as HTMLElement;
      if (startRuns.length > 0) {
        showRuns(target, startRuns);
      } else if (code === null) {
        target.append(...Array.from((content ?? el).childNodes));
        keepOpen(target, runs.length === 0);
      } else {
        fillCode(target, code);
      }
      this.#richText.adoptRuns(newRuns);
      this.#replace(place, [block], [built.block]);
      el.after(built.el);
      this.#edit(target.getAttribute(BLOCK_ID_ATTR) as BlockId, target, 0);
      if (startRuns.length > 0) this.#selectText();
      else if (code) this.#caretAt(codeOf(target)!, 1);
      else if (runs.length > 0 && !content) this.#caretAt(caretNode === el ? target : caretNode, caretOffset);
      el.remove();
      return;
    }
    const built = this.#build(spec, id, el);
    const added: NewBlock = { ...built.block, props };
    this.#richText.adoptRuns(runs);
    this.#richText.exit();
    // Text that is already saved stays byte for byte what it is in the source.
    const kept: NewBlock = sameRuns(runs, oldRuns) ? { ...block, existing: true } : { ...block, richText: runs, attrsFrom: block.id };
    const inserted = runs.length === 0 ? [added] : [kept, added];
    if (spec.componentName !== "hr") {
      this.#replace(place, [block], inserted);
      if (this.#showsInPlace(added)) {
        el.after(built.el);
        if (runs.length === 0) el.remove();
      }
      this.#goTo(built);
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

  /**
   * Adds the block that the owner chose in a menu of the app. It takes the place of an empty text, and
   * goes after one with words. A list and a table can't hold every block, so there it goes after them.
   * Returns `false`, and changes nothing, where no block can go.
   */
  insert(spec: BlockSpec): boolean {
    const active = this.#active();
    if (!active) return false;
    // Only the choice of `/` makes something else of the words that are there.
    if (this.canAdd() && (blockRuns(active.el).length === 0 || firstLeaf(spec).kind !== "text")) {
      this.put(spec);
      return true;
    }
    const model = this.#engine.modelSync.current;
    let { block, place } = active;
    for (;;) {
      const parent = model.blocks[place.parentId];
      if (!parent || !(HOLDS_OWN_KIND.has(parent.componentName) || LIST_PARTS.has(block.componentName))) break;
      const outer = placeOf(model, parent.id);
      if (!outer) return false;
      [block, place] = [parent, outer];
    }
    const near = findBlockElement(block.id, this.#doc);
    if (!near || !takesBlocks(model, place.parentId)) return false;
    this.#richText.exit();
    const built = this.#build({ ...spec, props: { ...spec.props, ...slotOnly(block.props) } }, generateBlockId(), near);
    this.#replace(place, [this.#block(block.id) ?? block], [{ ...block, existing: true }, built.block]);
    if (this.#showsInPlace(built.block)) near.after(built.el);
    this.#goTo(built);
    return true;
  }

  /**
   * `insert` for the host, which adds the block itself where this can't. That change is made to the
   * model that the host has, so what was typed is saved first.
   */
  async insertOrSave(spec: BlockSpec): Promise<boolean> {
    if (this.insert(spec)) return true;
    await this.save();
    return false;
  }

  /** Ends the edit, and waits until all that was typed is in the page's file. */
  async save(): Promise<void> {
    this.#richText.exit();
    for (let waits = 0; this.#engine.opQueue.isWaiting && waits < 150; waits++) await new Promise((done) => setTimeout(done, 20));
  }

  /** The edit goes on in the first text of a new block, with the words that it came with selected, so that
   *  typing takes their place. One that isn't on the page yet is selected, or the picture in it. */
  #goTo({ block, el }: { block: NewBlock; el: HTMLElement }): void {
    let leaf: { block: NewBlock; el: Element } = { block, el };
    while (leaf.block.children?.[0] && leaf.el.firstElementChild) leaf = { block: leaf.block.children[0], el: leaf.el.firstElementChild };
    if (el.isConnected && leaf.block.kind === "text") {
      this.#edit(leaf.block.id, leaf.el as HTMLElement, 0);
      if ((leaf.block.richText ?? []).length > 0) this.#selectText();
    } else {
      this.#engine.selection.select((leaf.block.componentName === "img" ? leaf : { block }).block.id);
    }
  }

  /** A new block with the new blocks inside it, and the element that shows it, when the page can. */
  #build(spec: BlockSpec, id: BlockId, near: Element): { block: NewBlock; el: HTMLElement } {
    const { children, ...own } = spec;
    const el = this.#emptyCopy(near, spec.componentName, false);
    el.setAttribute(BLOCK_ID_ATTR, id);
    setProps(el, spec.props);
    const inside = (children ?? []).map((child) => this.#build(child, generateBlockId(), near));
    el.append(...inside.map((child) => child.el));
    if (own.kind === "text") showRuns(el, own.richText);
    return {
      block: {
        ...own, id, ...(own.kind === "text" ? { richText: own.richText ?? [] } : {}),
        ...(inside.length > 0 ? { children: inside.map((child) => child.block) } : {}),
      },
      el,
    };
  }

  #showsInPlace(block: NewBlock): boolean {
    return showsInPlace({ kind: "replaceBlocks", parentId: ROOT_PARENT_ID, slot: "", removed: [], inserted: [block] });
  }

  /**
   * Puts `pieces` at the caret, over the selected text: clean blocks from a paste, which are not on the
   * page yet. The text before the caret stays in its block, and the text after it goes on after the last
   * piece. In a list, the pieces become items. Returns `false`, and changes nothing, in a text that
   * can't have a block next to it.
   */
  paste(pieces: HTMLElement[]): boolean {
    const active = this.#active();
    const range = active && this.#range(active.text);
    if (!active || !range || pieces.length === 0) return false;
    const { el, text, block, place } = active;
    const isItem = el.localName === "li";
    if (!isItem && !this.canPut()) return false;
    const parts = isItem ? itemsOf(pieces) : [...pieces];
    if (parts.length === 0) return false;
    this.#richText.endUndoStep();
    const saved = this.#block(block.id) ?? block; // with what was typed
    range.deleteContents();
    const rest = this.#doc.createRange();
    rest.setStart(range.startContainer, range.startOffset);
    rest.setEnd(text, text.childNodes.length);
    const tail = rest.extractContents();
    const hasTail = tail.textContent?.trim() !== "";
    const isEmpty = blockRuns(text).length === 0;
    this.#richText.exit();
    const lists = listsIn(el); // they go on after the text that they came after
    for (const list of lists) list.remove();

    // The first piece goes on in the text that is there, when it is of the same kind.
    const joins = isItem || (parts[0]!.localName === "p" && (!isEmpty || el.localName === "p"));
    if (isEmpty) el.replaceChildren();
    if (joins) {
      const added = Array.from(parts.shift()!.childNodes);
      el.append(...added);
      plainSpaceBefore(el, added[0]);
    }
    if (joins || !isEmpty) parts.unshift(el);
    const last = parts.at(-1)!;
    let copy: HTMLElement | null = null;
    if (hasTail && !parts.includes(el)) {
      // All of the text is after the caret, so its block is the last one, with all that it has.
      if (last.localName === "p" && el.localName === "p") el.append(...Array.from(parts.pop()!.childNodes));
      parts.push(el);
    } else if (last.localName === "hr" || (hasTail && last !== el && !["p", "li"].includes(last.localName))) {
      // There is no place for a caret after a line, and the text after the caret isn't part of a quote.
      copy = this.#emptyCopy(el, hasTail ? el.localName : "p");
      parts.push(copy);
    }
    const target = lastText(parts.at(-1)!);
    const at = target.childNodes.length;
    target.append(tail);
    if (blockRuns(target).length === 0) keepOpen(target, true);
    target.append(...lists);

    const inserted = parts.map((part): NewBlock => {
      const { props, children, ...shown } = this.#fromPage(part, el);
      const inside = children ? { children } : {};
      if (part === el) return { ...saved, slots: {}, richText: shown.richText ?? [], attrsFrom: saved.id, ...inside };
      if (part === copy && hasTail) return { ...shown, props: withoutId(saved.props), attrsFrom: saved.id, ...inside };
      return { ...shown, props: { ...props, ...slotOnly(saved.props) }, ...inside };
    });
    this.#replace(place, [saved], inserted);
    const own = parts.indexOf(el);
    el.after(...parts.slice(own + 1));
    if (own === -1) el.remove();
    else el.before(...parts.slice(0, own));
    this.#edit(target.getAttribute(BLOCK_ID_ATTR) as BlockId, target, at);
    return true;
  }

  /** The block that `el` shows, as it is when the page has it already. Gives a new `el`, and all that is
   *  new in it, their ids, and what the page's styles need to reach them. */
  #fromPage(el: HTMLElement, neighbor: Element): NewBlock {
    const known = this.#block(el.getAttribute(BLOCK_ID_ATTR) ?? undefined);
    if (known && el !== neighbor) return { ...known, existing: true };
    const id = known?.id ?? generateBlockId();
    if (!known) {
      el.setAttribute(BLOCK_ID_ATTR, id);
      for (const { name, value } of Array.from(neighbor.attributes)) if (name.startsWith("data-astro-cid-")) el.setAttribute(name, value);
    }
    const isText = !["ul", "ol", "blockquote", "hr"].includes(el.localName);
    const children = (isText ? listsIn(el) : (Array.from(el.children) as HTMLElement[])).map((child) => this.#fromPage(child, neighbor));
    return {
      id, kind: isText ? "text" : "element", componentName: el.localName, props: {}, slots: {}, sourceSpan: [0, 0],
      ...(isText ? { richText: blockRuns(el) } : {}),
      ...(children.length > 0 ? { children } : {}),
    };
  }

  /** Not in a list: a heading or a picture can't stand between list items. */
  canPut(): boolean {
    const active = this.#active();
    return active !== null && /^(p|h[1-6]|address)$/i.test(active.el.tagName);
  }

  /** Whether any block can go where the caret is. A heading group holds only its heading and paragraphs. */
  canAdd(): boolean {
    return this.canPut() && !HOLDS_OWN_KIND.has(this.#block(this.#active()!.place.parentId)?.componentName ?? "");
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
    const blockEl = this.#richText.activeBlockElement;
    return block && place && blockEl && takesBlocks(model, place.parentId) ? { el: blockEl, text: el, block, place } : null;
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

  /** The caret's place in the item's text, which stays right when the edit ends. */
  #caretIn({ el, text }: ActiveBlock): { node: Node; offset: number } {
    const range = this.#range(text);
    if (!range) return { node: el, offset: 0 };
    return { node: range.startContainer === text ? el : range.startContainer, offset: range.startOffset };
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
    const active = this.#richText.activeElement ?? el;
    const text = active.localName === "pre" ? codeOf(active) ?? active : active;
    const before = text.childNodes[offset - 1];
    const range = this.#doc.createRange();
    if (before?.nodeType === 3 /* Node.TEXT_NODE */) range.setStart(before, before.textContent?.length ?? 0);
    else range.setStart(text, offset);
    range.collapse(true);
    this.#select(range);
  }

  #caretAt(node: Node, offset: number): void {
    const range = this.#doc.createRange();
    const text = this.#richText.activeElement;
    range.setStart(text && node === this.#richText.activeBlockElement ? text : node, offset);
    range.collapse(true);
    this.#select(range);
  }

  #selectText(): void {
    const range = this.#doc.createRange();
    range.selectNodeContents(this.#richText.activeElement!);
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

/** The text at the end of `el`: itself, or the last item or paragraph in it. */
function lastText(el: HTMLElement): HTMLElement {
  const inside = ["ul", "ol", "blockquote"].includes(el.localName) ? el.lastElementChild : listsIn(el).at(-1);
  return inside ? lastText(inside as HTMLElement) : el;
}

/** Pasted blocks as items of a list: a list gives its items, and each other text is one. */
function itemsOf(pieces: HTMLElement[]): HTMLElement[] {
  return pieces.flatMap((piece) => {
    if (piece.localName === "hr") return [];
    if (piece.localName === "ul" || piece.localName === "ol") return Array.from(piece.children) as HTMLElement[];
    if (piece.localName === "blockquote") return itemsOf(Array.from(piece.children) as HTMLElement[]);
    const item = piece.ownerDocument.createElement("li");
    item.append(...(piece.localName === "pre" ? codeLines(piece.textContent ?? "", piece.ownerDocument) : Array.from(piece.childNodes)));
    return [item];
  });
}

/** The text of a code block as the content of another text, with a line break for each line. Its spaces
 *  show there too, and are still there when that text becomes code again. Only the indent that all of the
 *  lines have goes: a text in the page's file can't start with a space. */
function linesOf(pre: HTMLElement): HTMLElement {
  const holder = pre.ownerDocument.createElement("p");
  const lines = blockRuns(pre).map((run) => run.text).join("").replaceAll("\t", "  ").split("\n").map((line) => line.trimEnd());
  const indent = Math.min(...lines.filter((line) => line !== "").map((line) => line.search(/[^ ]/)));
  lines.forEach((line, i) => {
    if (i > 0) holder.append(pre.ownerDocument.createElement("br"));
    const text = i === 0 ? line.trimStart() : line.slice(indent);
    // The last space in a line of text stays one that the line can wrap at.
    const shown = text.replace(/^ +/, (spaces) => "\u00a0".repeat(spaces.length)).replace(/ {2,}/g, (spaces) => "\u00a0".repeat(spaces.length - 1) + " ");
    if (shown !== "") holder.append(shown);
  });
  return holder;
}

/** The first block inside `spec` that has nothing inside it. */
function firstLeaf(spec: BlockSpec): BlockSpec {
  const child = spec.children?.[0];
  return child ? firstLeaf(child) : spec;
}

interface ActiveBlock {
  el: HTMLElement;
  /** What is editable: `el`, or the text of a list item that has lists in it. */
  text: HTMLElement;
  block: BlockNode;
  place: BlockPlace;
}

/** Two blocks can't stand where a value is worked out (`{open && <p>…</p>}`), and such a parent has
 *  no tag of its own. */
function takesBlocks(model: BlockModel, parentId: ParentRef): boolean {
  const parent = parentId === ROOT_PARENT_ID ? undefined : model.blocks[parentId];
  return !parent || parent.kind === "fragment" || parent.componentName !== "";
}

function isList(block: BlockNode): boolean {
  return block.componentName === "ul" || block.componentName === "ol";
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

/** Puts the attributes of a new block on its element, for the page's styles and for a label's `for`. */
function setProps(el: HTMLElement, props: BlockNode["props"]): void {
  for (const [name, value] of Object.entries(props)) if (typeof value === "string" && name !== "slot") el.setAttribute(name, value);
}

/** Shows the words that a new text comes with. */
function showRuns(el: HTMLElement, runs: RichTextRun[] = []): void {
  if (runs.length === 0) keepOpen(el, true);
  else el.replaceChildren(plainText(runs));
}

/** Gives an empty block the `<br>` that keeps its line open, so the caret has a place to be. */
function keepOpen(el: HTMLElement, isEmpty: boolean): void {
  if (!isEmpty) return;
  if (el.localName === "pre") fillCode(el, "");
  else el.replaceChildren(el.ownerDocument.createElement("br"));
}
