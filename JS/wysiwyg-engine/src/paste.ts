import type { BlockTyping } from "./block-typing.js";
import type { RichTextEditor } from "./rich-text.js";
import type { CleanPaste, Lost } from "./paste-cleaner.js";
import { cleanHtml, cleanText } from "./paste-cleaner.js";

/**
 * Paste in a page's text (#2831). Copied paragraphs, headings, lists and quotes become blocks of the
 * page, in one Undo step, and the look that they had elsewhere stays there. A browser's own paste puts
 * all of it in the one text that is being edited, with its styles.
 */
export class PasteHandler {
  #richText: RichTextEditor;
  #typing: BlockTyping;
  #doc: Document;
  #onLost: (lost: ReadonlySet<Lost>) => void;

  /** `onLost` tells the owner what the page can't hold, once per paste. */
  constructor(richText: RichTextEditor, typing: BlockTyping, onLost: (lost: ReadonlySet<Lost>) => void, doc: Document = document) {
    this.#richText = richText;
    this.#typing = typing;
    this.#onLost = onLost;
    this.#doc = doc;
    doc.addEventListener("paste", this.#onPaste, true);
  }

  dispose(): void {
    this.#doc.removeEventListener("paste", this.#onPaste, true);
  }

  /** Edit ▸ Paste and Match Style, which the host reads the text for. */
  pasteText(text: string): void {
    if (this.#richText.activeElement) this.#put(cleanText(text, this.#doc), text);
  }

  #onPaste = (event: ClipboardEvent): void => {
    const el = this.#richText.activeElement;
    if (!el?.contains(event.target as Node | null) || !event.clipboardData) return;
    event.preventDefault();
    event.stopPropagation();
    if (this.#richText.isHoldingForLinkEdit) return;
    const html = event.clipboardData.getData("text/html");
    const text = event.clipboardData.getData("text/plain");
    let clean = cleanHtml(html, this.#doc);
    if (clean.blocks.length === 0 && clean.lost.size === 0) clean = cleanText(text, this.#doc);
    const isPicture = clean.blocks.length === 0 && Array.from(event.clipboardData.files).some((file) => file.type.startsWith("image/"));
    this.#put(isPicture ? { blocks: [], lost: new Set(["pictures"]) } : clean, text);
  };

  #put({ blocks, lost }: CleanPaste, text: string): void {
    const el = this.#richText.activeElement;
    if (blocks.length > 0 && el) {
      const [only] = blocks;
      const isInText = blocks.length === 1 && (only!.localName === "p" || (/^h[1-6]$/.test(only!.localName) && el.textContent?.trim() !== ""));
      // Lines and spaces count in code.
      if (el.closest("pre")) this.#richText.insert([this.#doc.createTextNode(text.replace(/\r\n?/g, "\n"))]);
      else if (isInText) this.#richText.insert(Array.from(only!.childNodes));
      else if (!this.#typing.paste(blocks)) this.#richText.insert(this.#asLines(blocks));
    }
    if (lost.size > 0) this.#onLost(lost);
  }

  /** For a text with no place for a block next to it, such as a button's or a caption's. */
  #asLines(blocks: HTMLElement[]): Node[] {
    const texts = blocks.flatMap((block) => {
      const inside = Array.from(block.querySelectorAll<HTMLElement>("p, li"));
      return inside.length > 0 ? inside : [block];
    });
    return texts.flatMap((text, i) => {
      const nodes = Array.from(text.childNodes).filter((node) => !["UL", "OL"].includes(node.nodeName));
      return i > 0 && nodes.length > 0 ? [this.#doc.createElement("br"), ...nodes] : nodes;
    });
  }
}
