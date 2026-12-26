import { textBlock } from "./block-typing.js";
import type { BlockTyping } from "./block-typing.js";
import { codeOf, fillCode, visibleText } from "./rich-text.js";
import type { RichTextEditor } from "./rich-text.js";

/**
 * Typing in a code block (#2831), where a line of the text is a line of the source. Return adds a line
 * with the indent of the one before it, and on an empty last line it goes on in a paragraph after the
 * code. Tab adds two spaces; Escape, Shift-Tab and the arrow keys still leave the block. Backspace in an
 * empty block makes it a paragraph.
 */
export class CodeTyping {
  #richText: RichTextEditor;
  #typing: BlockTyping;
  #doc: Document;
  #hadCode = new WeakSet<HTMLElement>();

  constructor(richText: RichTextEditor, typing: BlockTyping, doc: Document = document) {
    this.#richText = richText;
    this.#typing = typing;
    this.#doc = doc;
    doc.addEventListener("keydown", this.#onKeydown, true);
    doc.addEventListener("beforeinput", this.#onBeforeInput, true);
    doc.addEventListener("input", this.#onInput, true);
  }

  dispose(): void {
    this.#doc.removeEventListener("keydown", this.#onKeydown, true);
    this.#doc.removeEventListener("beforeinput", this.#onBeforeInput, true);
    this.#doc.removeEventListener("input", this.#onInput, true);
  }

  /** The `<pre>` whose text is being edited. */
  get #pre(): HTMLElement | null {
    const el = this.#richText.activeElement;
    return el?.localName === "pre" ? el : null;
  }

  #range(pre: HTMLElement): Range | null {
    const selection = this.#doc.getSelection();
    const range = selection?.rangeCount ? selection.getRangeAt(0) : null;
    return range && pre.contains(range.commonAncestorContainer) ? range : null;
  }

  #onKeydown = (event: KeyboardEvent): void => {
    const pre = this.#pre;
    if (!pre || event.isComposing || event.keyCode === 229 || event.metaKey || event.ctrlKey || event.altKey) return;
    let handled = false;
    if (event.key === "Enter") handled = this.#newLine(pre, !event.shiftKey && !event.repeat);
    else if (event.key === "Tab" && !event.shiftKey) handled = this.#indentLines(pre) || this.#add(pre, "  ");
    else if (event.key === "Backspace" && !event.shiftKey) handled = this.#typing.leaveEmptyCode();
    if (!handled) return;
    event.preventDefault();
    event.stopImmediatePropagation();
  };

  /** A new line that isn't from the Return key, such as a dictated one. */
  #onBeforeInput = (event: InputEvent): void => {
    const pre = this.#pre;
    if (!pre) return;
    if (["insertParagraph", "insertLineBreak"].includes(event.inputType) && this.#newLine(pre, false)) {
      event.preventDefault();
      event.stopImmediatePropagation();
      return;
    }
    // A `<pre>` with nothing in it, not even `<code>`, gets one to type in.
    if (pre.textContent === "" && !codeOf(pre)) {
      fillCode(pre, "");
      this.#caretAt(codeOf(pre) as HTMLElement, 0);
    }
    if (codeOf(pre)) this.#hadCode.add(pre);
    else this.#hadCode.delete(pre);
  };

  /** A browser deletes `<code>` with the last character in it, or types beside it. */
  #onInput = (): void => {
    const pre = this.#pre;
    if (!pre || !this.#hadCode.has(pre) || !isPlain(pre)) return;
    const code = pre.querySelector("code");
    const isOutside = Array.from(pre.childNodes).some((node) => node !== code);
    if (code && !isOutside) return;
    const range = this.#range(pre);
    const caret = range && { node: range.startContainer, offset: range.startOffset };
    const parts = Array.from(pre.childNodes).flatMap((node) => (node === code ? Array.from(node.childNodes) : [node]));
    const whole = code ?? this.#doc.createElement("code");
    whole.replaceChildren(...parts);
    if (whole.textContent === "") whole.replaceChildren(this.#doc.createElement("br"));
    pre.replaceChildren(whole);
    if (!caret) return;
    if (caret.node.nodeType === 3 /* Node.TEXT_NODE */ && pre.contains(caret.node)) this.#caretAt(caret.node, caret.offset);
    else this.#caretAt(whole, whole.textContent === "" ? 0 : whole.childNodes.length);
  };

  #newLine(pre: HTMLElement, canLeave: boolean): boolean {
    const range = this.#range(pre);
    if (!range) return false;
    const before = this.#doc.createRange();
    before.setStart(pre, 0);
    before.setEnd(range.startContainer, range.startOffset);
    const after = this.#doc.createRange();
    after.setStart(range.endContainer, range.endOffset);
    after.setEnd(pre, pre.childNodes.length);
    const lines = visibleText(before.cloneContents()).split("\n");
    const line = lines.at(-1) as string;
    const isLast = visibleText(after.cloneContents()).trim() === "";
    if (canLeave && range.collapsed && isLast && line.trim() === "" && lines.length > 1) {
      const wasPlain = isPlain(pre);
      if (this.#typing.insert(textBlock("p"))) {
        // The empty lines that led out of the code aren't saved, so they must not stay on the page.
        if (wasPlain && codeOf(pre)) fillCode(pre, lines.join("\n").trimEnd());
        return true;
      }
    }
    return this.#add(pre, `\n${/^[ \t]*/.exec(line)![0]}`);
  }

  #add(pre: HTMLElement, text: string): boolean {
    if (!this.#range(pre)) return false;
    this.#richText.insert([this.#doc.createTextNode(text)]);
    return true;
  }

  /** Two spaces before each selected line that has text. The lines stay selected. */
  #indentLines(pre: HTMLElement): boolean {
    const range = this.#range(pre);
    if (!range || range.collapsed) return false;
    const lineAt = (node: Node, offset: number): number => {
      const before = this.#doc.createRange();
      before.setStart(pre, 0);
      before.setEnd(node, offset);
      return visibleText(before.cloneContents()).split("\n").length - 1;
    };
    const first = lineAt(range.startContainer, range.startOffset);
    let last = lineAt(range.endContainer, range.endOffset);
    // A selection that ends before the first character of a line doesn't have that line in it.
    if (last > first && visibleText(range.cloneContents()).endsWith("\n")) last--;
    const starts: { text: Text; offset: number }[] = [];
    const walker = this.#doc.createTreeWalker(pre, 5 /* NodeFilter.SHOW_ELEMENT | SHOW_TEXT */);
    let line = 0;
    let isAtStart = true;
    while (walker.nextNode()) {
      const node = walker.currentNode;
      const data = node.nodeType === 3 /* Node.TEXT_NODE */ ? (node as Text).data : node.nodeName === "BR" ? "\n" : "";
      for (let offset = 0; offset < data.length; offset++) {
        const isEnd = data[offset] === "\n";
        if (isAtStart && !isEnd && line >= first && line <= last) starts.push({ text: node as Text, offset });
        isAtStart = isEnd;
        if (isEnd) line++;
      }
    }
    this.#richText.change(() => {
      for (const { text, offset } of starts.reverse()) text.insertData(offset, "  ");
    });
    return true;
  }

  #caretAt(node: Node, offset: number): void {
    this.#doc.getSelection()?.collapse(node, offset);
  }
}

/** Whether the code block holds only text, with no links or formats in it. */
function isPlain(pre: Element): boolean {
  return !pre.querySelector(":not(code, br)") && pre.querySelectorAll("code").length <= 1;
}
