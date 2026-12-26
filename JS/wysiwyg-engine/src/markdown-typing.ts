import type { BlockTyping } from "./block-typing.js";
import type { RichTextEditor } from "./rich-text.js";
import type { BlockModel, BlockSpec } from "./types.js";

const block = (componentName: string, inside?: string): BlockSpec => ({
  kind: inside ? "element" : "text", componentName, props: {}, slots: {}, sourceSpan: [0, 0],
  ...(inside ? { children: [block(inside)] } : {}),
});
const LINE: BlockSpec = { ...block("hr"), kind: "element" };

/** The marks around text, longest first, because `**` starts with `*`. */
const INLINE: [mark: string, tag: string][] = [["**", "strong"], ["*", "em"], ["`", "code"]];

/**
 * Markdown as the owner types it (#2831). At the start of a paragraph, `##` and a space make a
 * heading, `-` or `1.` a list, and `>` a quote; `---` makes a line. In text, `**bold**`, `*italic*`
 * and `` `code` `` lose their marks and get the format.
 *
 * What was typed is saved first, so that one Undo gives the characters back.
 */
export class MarkdownTyping {
  #richText: RichTextEditor;
  #typing: BlockTyping;
  #model: () => BlockModel;
  #doc: Document;
  /** The format that was just made. What is typed at its end goes after it, not in it. */
  #closed: HTMLElement | null = null;

  constructor(richText: RichTextEditor, typing: BlockTyping, model: () => BlockModel, doc: Document = document) {
    this.#richText = richText;
    this.#typing = typing;
    this.#model = model;
    this.#doc = doc;
    doc.addEventListener("input", this.#onInput);
    doc.addEventListener("beforeinput", this.#onBeforeInput, true);
    doc.addEventListener("keydown", this.#onKeydown, true);
    doc.addEventListener("mousedown", this.#forget, true);
  }

  dispose(): void {
    this.#doc.removeEventListener("input", this.#onInput);
    this.#doc.removeEventListener("beforeinput", this.#onBeforeInput, true);
    this.#doc.removeEventListener("keydown", this.#onKeydown, true);
    this.#doc.removeEventListener("mousedown", this.#forget, true);
  }

  #onInput = (event: Event): void => {
    const { inputType, data, isComposing } = event as InputEvent;
    if (inputType !== "insertText" || isComposing || !data) return;
    const caret = this.#caret();
    if (!caret) return;
    if (data === " " || data === "-") this.#makeBlock(caret);
    else if (data === "*" || data === "`") this.#makeFormat(caret);
  };

  /** The caret in a text node of the block being edited. */
  #caret(): { el: HTMLElement; text: Text; offset: number } | null {
    const el = this.#richText.activeElement;
    const selection = this.#doc.getSelection();
    if (!el || !selection?.isCollapsed || selection.rangeCount === 0) return null;
    const { startContainer, startOffset } = selection.getRangeAt(0);
    if (!el.contains(startContainer) || startContainer.nodeType !== 3 /* Node.TEXT_NODE */) return null;
    return { el, text: startContainer as Text, offset: startOffset };
  }

  #makeBlock({ el, text, offset }: { el: HTMLElement; text: Text; offset: number }): void {
    if (el.tagName !== "P" || !this.#typing.canPut()) return;
    const toCaret = this.#doc.createRange();
    toCaret.setStart(el, 0);
    toCaret.setEnd(text, offset);
    const typed = toCaret.toString();
    const spec = this.#blockFor(typed, el);
    if (!spec) return;
    this.#richText.flush();
    toCaret.deleteContents();
    this.#typing.put(spec);
  }

  #blockFor(typed: string, el: HTMLElement): BlockSpec | null {
    // macOS can make a dash of the first two hyphens.
    if (/^(--|[–—])-$/.test(typed)) return el.textContent === typed ? LINE : null;
    const [, mark] = /^(\S{1,6})[ \u00a0]$/.exec(typed) ?? [];
    if (mark === undefined) return null;
    if (/^#+$/.test(mark)) {
      // A page has one title. In a page that has it, `#` is the largest heading below it.
      const hasTitle = Object.values(this.#model().blocks).some((b) => b.componentName === "h1");
      return block(mark.length === 1 && hasTitle ? "h2" : `h${mark.length}`);
    }
    if (["-", "*", "+"].includes(mark)) return block("ul", "li");
    if (mark === "1." || mark === "1)") return block("ol", "li");
    return mark === ">" ? block("blockquote", "p") : null;
  }

  #makeFormat({ el, text, offset }: { el: HTMLElement; text: Text; offset: number }): void {
    if (text.parentElement?.closest("code, pre")) return;
    const before = text.data.slice(0, offset);
    for (const [mark, tag] of INLINE) {
      if (!before.endsWith(mark)) continue;
      const end = before.length - mark.length;
      const start = before.lastIndexOf(mark, end - 1);
      if (start === -1) return;
      const words = before.slice(start + mark.length, end);
      const previous = before[start - 1] ?? " ";
      // Not in `2*3*4`, and not at the first closing `*` of `**bold**`.
      const opens = !/[\w*`]/.test(previous);
      if (!opens || words.trim() === "" || words !== words.trim() || words.includes(mark[0]!)) return;
      if (text.parentElement?.closest(tag)) return;
      this.#richText.flush();
      const range = this.#doc.createRange();
      range.setStart(text, start);
      range.setEnd(text, offset);
      range.deleteContents();
      const format = this.#doc.createElement(tag);
      format.textContent = words;
      range.insertNode(format);
      this.#closed = format;
      const selection = this.#doc.getSelection();
      selection?.collapse(format.parentNode, Array.from(format.parentNode!.childNodes).indexOf(format) + 1);
      this.#changed(el, null);
      return;
    }
  }

  /** A browser types on in the format that the caret is at the end of, also when it is after it. */
  #onBeforeInput = (event: InputEvent): void => {
    const closed = this.#closed;
    const el = this.#richText.activeElement;
    if (!closed || event.inputType !== "insertText" || event.isComposing || !event.data) return;
    this.#closed = null;
    const selection = this.#doc.getSelection();
    if (!el?.contains(closed) || !selection?.isCollapsed || !this.#isAtEndOf(closed, selection.getRangeAt(0))) return;
    event.preventDefault();
    const next = closed.nextSibling;
    // A plain space at the end of a block doesn't show; see `SlashMenu.choose`.
    const typed = event.data === " " && !next?.textContent ? "\u00a0" : event.data;
    let text: Text;
    if (next?.nodeType === 3 /* Node.TEXT_NODE */) {
      text = next as Text;
      text.insertData(0, typed);
    } else {
      text = this.#doc.createTextNode(typed);
      closed.after(text);
    }
    selection.collapse(text, typed.length);
    this.#changed(el, event.data);
  };

  #isAtEndOf(format: HTMLElement, caret: Range): boolean {
    const end = this.#doc.createRange();
    end.selectNodeContents(format);
    end.collapse(false);
    const isAfter = end.compareBoundaryPoints(0 /* Range.START_TO_START */, caret) <= 0;
    if (isAfter) end.setEnd(caret.startContainer, caret.startOffset);
    else end.setStart(caret.startContainer, caret.startOffset);
    return end.toString() === "";
  }

  /** The browser sends no event for a change that a script makes. */
  #changed(el: HTMLElement, data: string | null): void {
    el.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: data === null ? "formatBold" : "insertText", data }));
  }

  /** An arrow key or a click can put the caret in the format on purpose. */
  #onKeydown = (event: KeyboardEvent): void => {
    if (event.key.length > 1 && event.key !== "Shift") this.#closed = null;
  };

  #forget = (): void => {
    this.#closed = null;
  };
}
