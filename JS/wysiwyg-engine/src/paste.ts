import type { BlockTyping } from "./block-typing.js";
import { codeLines } from "./rich-text.js";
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
    // A page shows no space at the ends of a block, but one between two words that a paste joins.
    const space = (isThere: boolean): Text[] => (isThere ? [this.#doc.createTextNode(" ")] : []);
    if (el?.closest("pre")) {
      // Each space and line end counts in code.
      const code = text.replace(/\r\n?/g, "\n") || blocks.map((block) => block.textContent).join("\n");
      if (code !== "") this.#richText.insert([this.#doc.createTextNode(code)]);
    } else if (blocks.length === 0 && /^[ \u00a0]+$/.test(text)) {
      this.#richText.insert(space(true));
    } else if (blocks.length > 0 && el) {
      const [only] = blocks;
      const isInText = blocks.length === 1 && (only!.localName === "p" || (/^h[1-6]$/.test(only!.localName) && el.textContent?.trim() !== ""));
      if (isInText) {
        const walker = this.#doc.createTreeWalker(only!, 4 /* NodeFilter.SHOW_TEXT */);
        const texts: Text[] = [];
        while (walker.nextNode()) texts.push(walker.currentNode as Text);
        // The clipboard has a non-breaking space where the copied text had an ordinary one at its end.
        if (texts[0]) texts[0].data = texts[0].data.replace(/^\s+/, "");
        const last = texts.at(-1);
        if (last) last.data = last.data.replace(/\s+$/, "");
        this.#richText.insert([
          ...space(/^[ \u00a0]/.test(text)),
          ...Array.from(only!.childNodes),
          ...space(/[ \u00a0]$/.test(text)),
        ]);
      }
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
      const nodes = text.localName === "pre" ? codeLines(text.textContent ?? "", this.#doc) : Array.from(text.childNodes).filter((node) => !["UL", "OL"].includes(node.nodeName));
      return i > 0 && nodes.length > 0 ? [this.#doc.createElement("br"), ...nodes] : nodes;
    });
  }
}
