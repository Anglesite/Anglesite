import { FORMAT_KINDS, findAncestorTag, hasFormat, toTopLevelViewport, valueElement } from "../rich-text.js";
import type { FormatKind, RichTextEditor, ValueKind, ViewportRect } from "../rich-text.js";
import { FORMULA_TEXT } from "../formula.js";
import { t } from "../strings.js";
import type { HostTransport, WritingHelpReply } from "../types.js";

/** Extends `HostTransport` with the writing-help round trip (#1227 PR 2, Task 3) —
 *  `NativeHostTransport` implements this alongside `HostTransport`/`QualityGateTransport`, the
 *  same "one object, several seams" shape `QualityGateTransport` already established. */
export interface WritingHelpTransport extends HostTransport {
  requestWritingHelp(text: string, instruction: string): Promise<WritingHelpReply>;
}

/** The instruction text for each kind of rewrite (plan Global Constraints: one instruction-taking
 *  API, no action enum on the host side — the action→instruction mapping lives entirely here). */
const tone = (words: string) => `Rewrite this in a ${words} tone, keeping the same meaning and roughly the same length.`;
export const REWRITE_INSTRUCTIONS = {
  rewrite: "Rewrite this to be clearer and more engaging, keeping roughly the same length and meaning.",
  tighten: "Make this noticeably shorter while keeping the essential meaning.",
  friendlier: tone("friendlier"),
  formal: tone("more formal"),
  confident: tone("more confident"),
};

/** What a control in the host's bar does. The host adds a link itself, with its own address field. */
export type TextBarAction = FormatKind | keyof typeof REWRITE_INSTRUCTIONS | "accept" | "discard";

export type TextBarPhase =
  | { kind: "buttons" }
  | { kind: "rewriting" }
  /** `notice` says that the rewrite came from a smaller model than it was made for (#1965). */
  | { kind: "preview"; text: string; notice?: string }
  /** Without a message, the host says that the rewrite didn't work. */
  | { kind: "failed"; message?: string };

/** What the host's bar shows. */
export interface TextBarState {
  /** Where the selected text is, in the page's viewport. */
  rect: ViewportRect;
  /** The formats that all of the selected text has. */
  formats: (FormatKind | ValueKind | "link")[];
  phase: TextBarPhase;
}

/**
 * The bar over selected text (#1227 PR 2, native since #2831): bold, italic, code and link, and the
 * rewrites, whose suggestion the owner accepts or discards.
 *
 * The host draws it as native controls. The page keeps the keyboard and the selection, so this class
 * says what the bar shows, and the host calls `perform` for a click in it.
 */
export class SelectionToolbar {
  #richText: RichTextEditor;
  #transport: WritingHelpTransport;
  #show: (state: TextBarState | null) => void;
  #doc: Document;
  #open: { range: Range; phase: TextBarPhase } | null = null;
  /** While the owner still drags over the text, a bar would be in the way. */
  #isPressed = false;

  constructor(
    richText: RichTextEditor,
    transport: WritingHelpTransport,
    show: (state: TextBarState | null) => void,
    doc: Document = document,
  ) {
    this.#richText = richText;
    this.#transport = transport;
    this.#show = show;
    this.#doc = doc;
    doc.addEventListener("selectionchange", this.refresh);
    doc.addEventListener("keydown", this.#onKeydown, true);
    doc.addEventListener("pointerdown", this.#onPress, true);
    doc.addEventListener("pointerup", this.#onRelease, true);
    doc.addEventListener("pointercancel", this.#onRelease, true);
    doc.addEventListener("contextmenu", this.#onRelease, true);
    doc.defaultView?.addEventListener("scroll", this.refresh, true);
    doc.defaultView?.addEventListener("resize", this.refresh);
  }

  dispose(): void {
    this.#close();
    this.#doc.removeEventListener("selectionchange", this.refresh);
    this.#doc.removeEventListener("keydown", this.#onKeydown, true);
    this.#doc.removeEventListener("pointerdown", this.#onPress, true);
    this.#doc.removeEventListener("pointerup", this.#onRelease, true);
    this.#doc.removeEventListener("pointercancel", this.#onRelease, true);
    this.#doc.removeEventListener("contextmenu", this.#onRelease, true);
    this.#doc.defaultView?.removeEventListener("scroll", this.refresh, true);
    this.#doc.defaultView?.removeEventListener("resize", this.refresh);
  }

  /** Escape takes the suggestion away first. Only the next one ends the edit in the text.
   *
   *  Command-Return is Accept Suggestion. WebKit gives the key to the page before the menu bar, and the
   *  text editor would end the edit with it. */
  #onKeydown = (event: KeyboardEvent): void => {
    if (event.isComposing || !this.#open || this.#open.phase.kind === "buttons") return;
    const isAccept = event.key === "Enter" && (event.metaKey || event.ctrlKey);
    if (event.key !== "Escape" && !isAccept) return;
    event.preventDefault();
    event.stopPropagation();
    if (!isAccept) this.perform("discard");
    else if (this.#open.phase.kind === "preview") this.perform("accept");
  };

  #onPress = (event: PointerEvent): void => {
    // A native menu that opens on a press takes the end of it, so the page would never see that.
    this.#isPressed = event.button === 0 && !event.ctrlKey;
  };

  #onRelease = (): void => {
    this.#isPressed = false;
    this.refresh();
  };

  /** Shows the bar for the text that is selected now, or closes it. */
  refresh = (): void => {
    // Code has no formats, and a rewrite would break it.
    const isInCode = this.#richText.activeElement?.localName === "pre";
    const context = this.#isPressed || isInCode || this.#richText.isHoldingForLinkEdit
      ? null : this.#richText.currentSelectionContext(this.#doc);
    if (!context) {
      this.#close();
      return;
    }
    // A suggestion is for the text it was made from: another selection starts again.
    const isSame = this.#open !== null && sameRange(this.#open.range, context.range);
    this.#update(isSame ? this.#open!.phase : { kind: "buttons" }, context.range);
  };

  perform(action: TextBarAction): void {
    const open = this.#open;
    if (!open) return;
    if (action === "accept") {
      if (open.phase.kind !== "preview") return;
      const { text } = open.phase;
      this.#close();
      this.#richText.applyTextReplacement(open.range, text);
    } else if (action === "discard") {
      this.#update({ kind: "buttons" }, open.range);
    } else if (isFormat(action)) {
      this.#richText.toggleFormat(action);
      this.refresh();
    } else {
      void this.#rewrite(open.range, REWRITE_INSTRUCTIONS[action]);
    }
  }

  async #rewrite(range: Range, instruction: string): Promise<void> {
    const phase: TextBarPhase = { kind: "rewriting" };
    const text = this.#richText.currentSelectionContext(this.#doc)?.text;
    if (text === undefined) return;
    if (text.includes(FORMULA_TEXT)) return this.#update({ kind: "failed", message: t("rewrite.formula") }, range);
    this.#update(phase, range);
    let next: TextBarPhase;
    try {
      const reply = await this.#transport.requestWritingHelp(text, instruction);
      next = reply.status === "unavailable"
        ? { kind: "failed", message: reply.message }
        : { kind: "preview", text: reply.text, ...(reply.notice ? { notice: reply.notice } : {}) };
    } catch {
      next = { kind: "failed" };
    }
    // The owner went on to another text, or asked again: this answer is for nothing on the screen.
    if (this.#open?.phase === phase) this.#update(next, this.#open.range);
  }

  #update(phase: TextBarPhase, range: Range): void {
    this.#open = { range: range.cloneRange(), phase };
    this.#show({ rect: toTopLevelViewport(range.getBoundingClientRect(), this.#doc), formats: this.#formats(range), phase });
  }

  #formats(range: Range): TextBarState["formats"] {
    const root = this.#richText.activeElement;
    if (!root) return [];
    return ([...FORMAT_KINDS, "time", "ruby", "link"] as const).filter((format) => {
      if (format === "link") return findAncestorTag(range.commonAncestorContainer, "a", root) !== null;
      return format === "time" || format === "ruby" ? valueElement(range, format, root) !== null : hasFormat(range, format, root);
    });
  }

  #close(): void {
    if (!this.#open) return;
    this.#open = null;
    this.#show(null);
  }
}

function isFormat(action: TextBarAction): action is FormatKind {
  return (FORMAT_KINDS as readonly string[]).includes(action);
}

function sameRange(a: Range, b: Range): boolean {
  return a.startContainer === b.startContainer && a.startOffset === b.startOffset &&
    a.endContainer === b.endContainer && a.endOffset === b.endOffset;
}
