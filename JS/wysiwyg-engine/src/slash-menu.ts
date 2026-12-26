import type { BlockTyping } from "./block-typing.js";
import type { RichTextEditor } from "./rich-text.js";
import type { BlockSpec } from "./types.js";

/** One block that the owner can add with `/`. The host has the list, in its own language. */
export interface SlashMenuItem {
  id: string;
  title: string;
  /** Other words that find it. */
  keywords: string[];
  block: BlockSpec;
}

/** What the host's menu shows. The page keeps the keyboard, so the menu itself decides nothing. */
export interface SlashMenuState {
  /** The items that match what was typed after `/`, best first. */
  items: string[];
  selected: string;
  /** Where the `/` is, in the page's viewport. */
  rect: { x: number; y: number; width: number; height: number };
}

/**
 * The `/` menu (#2831): `/` at the start of a line or after a space opens a list of blocks at the
 * caret, and what is typed after it narrows the list. The arrow keys move in it, Return or Tab
 * chooses, and Escape closes it and leaves the text as it is.
 *
 * The host draws the list as a native control. This class only reads the text and the keys, and
 * tells the host what to show.
 */
export class SlashMenu {
  #richText: RichTextEditor;
  #typing: BlockTyping;
  #items: SlashMenuItem[];
  #show: (state: SlashMenuState | null) => void;
  #doc: Document;
  #open: { items: SlashMenuItem[]; selected: number; query: string } | null = null;
  /** The text before the `/` that Escape was pressed on: it stays closed there. */
  #dismissed: string | null = null;

  constructor(
    richText: RichTextEditor,
    typing: BlockTyping,
    items: SlashMenuItem[],
    show: (state: SlashMenuState | null) => void,
    doc: Document = document,
  ) {
    this.#richText = richText;
    this.#typing = typing;
    this.#items = items;
    this.#show = show;
    this.#doc = doc;
    doc.addEventListener("keydown", this.#onKeydown, true);
    doc.addEventListener("input", this.#onInput);
    doc.addEventListener("selectionchange", this.refresh);
    doc.defaultView?.addEventListener("scroll", this.refresh, true);
    doc.defaultView?.addEventListener("resize", this.refresh);
  }

  dispose(): void {
    this.close();
    this.#doc.removeEventListener("keydown", this.#onKeydown, true);
    this.#doc.removeEventListener("input", this.#onInput);
    this.#doc.removeEventListener("selectionchange", this.refresh);
    this.#doc.defaultView?.removeEventListener("scroll", this.refresh, true);
    this.#doc.defaultView?.removeEventListener("resize", this.refresh);
  }

  get isOpen(): boolean {
    return this.#open !== null;
  }

  /** Chooses an item: from the keyboard, or from a click in the host's list. */
  choose(id: string): void {
    const item = this.#open?.items.find((i) => i.id === id);
    const command = this.#command();
    if (!item || !command) return;
    this.close();
    const { startContainer: text, startOffset: at } = command.range;
    command.range.deleteContents();
    // A page doesn't show a space at the end of a block, and a browser drops it when the owner types
    // on. The browser itself puts a non-breaking one there, and makes it plain again.
    const el = this.#richText.activeElement as HTMLElement;
    const rest = this.#doc.createRange();
    rest.setStart(text, at);
    rest.setEnd(el, el.childNodes.length);
    if (rest.toString() === "" && (text as Text).data[at - 1] === " ") (text as Text).replaceData(at - 1, 1, "\u00a0");
    command.range.setStart(text, at);
    command.range.collapse(true);
    const selection = this.#doc.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(command.range);
    this.#typing.put(item.block);
  }

  close(): void {
    if (!this.#open) return;
    this.#open = null;
    this.#richText.holdCommits(false);
    this.#show(null);
  }

  /** The caret or the page moved: the menu goes with the caret's `/`, or closes. */
  refresh = (): void => {
    if (this.#open) this.#update();
  };

  #onInput = (event: Event): void => {
    if (!(event as InputEvent).isComposing) this.#update();
  };

  #onKeydown = (event: KeyboardEvent): void => {
    const open = this.#open;
    if (!open || event.isComposing || event.keyCode === 229) return;
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    switch (event.key) {
      case "ArrowDown":
      case "ArrowUp": {
        const step = event.key === "ArrowDown" ? 1 : -1;
        open.selected = (open.selected + step + open.items.length) % open.items.length;
        this.#update();
        break;
      }
      case "Enter":
      case "Tab":
        this.choose(open.items[open.selected]!.id);
        break;
      case "Escape":
        this.#dismissed = this.#command()?.before ?? null;
        this.close();
        break;
      default:
        return;
    }
    event.preventDefault();
    event.stopImmediatePropagation(); // the text's own keys: `BlockTyping`, `RichTextEditor`
  };

  #update(): void {
    const command = this.#command();
    if (command?.before !== this.#dismissed) this.#dismissed = null;
    const items = command && this.#dismissed === null ? this.#matches(command.query) : [];
    if (!command || items.length === 0) {
      this.close();
      return;
    }
    if (this.#open?.query !== command.query) {
      this.#open = { items, selected: 0, query: command.query };
      this.#richText.holdCommits(true);
    }
    const rect = command.range.getBoundingClientRect?.() ?? { x: 0, y: 0, width: 0, height: 0 };
    this.#show({
      items: items.map((item) => item.id),
      selected: items[this.#open.selected]!.id,
      rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height },
    });
  }

  /** The `/` command that ends at the caret, if there is one. */
  #command(): { query: string; before: string; range: Range } | null {
    const el = this.#richText.activeElement;
    const selection = this.#doc.getSelection();
    if (!el || !selection?.isCollapsed || selection.rangeCount === 0 || !this.#typing.canPut()) return null;
    const caret = selection.getRangeAt(0);
    if (!el.contains(caret.startContainer) || caret.startContainer.nodeType !== 3 /* Node.TEXT_NODE */) return null;
    const toCaret = this.#doc.createRange();
    toCaret.setStart(el, 0);
    toCaret.setEnd(caret.startContainer, caret.startOffset);
    const copy = toCaret.cloneContents();
    for (const lineBreak of Array.from(copy.querySelectorAll("br"))) lineBreak.replaceWith("\n");
    const text = copy.textContent ?? "";
    const match = /(?:^|\s)\/([^\s/]*)$/.exec(text);
    if (!match) return null;
    const query = match[1] as string;
    const start = caret.startOffset - query.length - 1;
    if (start < 0) return null; // the command runs over a change of format
    const range = this.#doc.createRange();
    range.setStart(caret.startContainer, start);
    range.setEnd(caret.startContainer, caret.startOffset);
    return { query, before: text.slice(0, -(query.length + 1)), range };
  }

  /** Titles that start with the query first, then titles and keywords with a word that does. */
  #matches(query: string): SlashMenuItem[] {
    const wanted = plain(query);
    const rank = ({ title, keywords }: SlashMenuItem): number => {
      if (plain(title).startsWith(wanted)) return 0;
      const words = [title, ...keywords].flatMap((text) => [plain(text).replaceAll(" ", ""), ...plain(text).split(" ")]);
      return words.some((word) => word.startsWith(wanted)) ? 1 : 2;
    };
    return this.#items
      .map((item) => ({ item, rank: rank(item) }))
      .filter((match) => match.rank < 2)
      .sort((a, b) => a.rank - b.rank)
      .map((match) => match.item);
  }
}

/** Without capitals and accents, so that `/uber` finds "Überschrift". */
function plain(text: string): string {
  return text.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
}
