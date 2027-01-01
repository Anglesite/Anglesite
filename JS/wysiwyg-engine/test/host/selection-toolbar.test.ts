// @vitest-environment jsdom
import { describe, it, expect, vi, afterEach, beforeEach } from "vitest";
import { REWRITE_INSTRUCTIONS, SelectionToolbar } from "../../src/host/selection-toolbar.js";
import type { TextBarState, WritingHelpTransport } from "../../src/host/selection-toolbar.js";
import { RichTextEditor } from "../../src/rich-text.js";
import { WysiwygEngine } from "../../src/engine.js";
import { FixtureHost } from "../../src/testing/fixture-host.js";
import type { BlockModel, OpResult, WritingHelpReply } from "../../src/types.js";

// jsdom has no layout: it leaves this one out for a Range.
Range.prototype.getBoundingClientRect ??= () => ({ left: 0, top: 0, width: 0, height: 0 }) as DOMRect;

function makeModel(): BlockModel {
  return {
    path: "src/pages/index.astro",
    version: "v1",
    rootIds: ["t1"],
    blocks: {
      t1: {
        id: "t1",
        kind: "text",
        componentName: "paragraph",
        props: {},
        slots: {},
        sourceSpan: [0, 5],
        richText: [{ kind: "text", text: "Range A Range B" }],
      },
    },
  };
}

function makeRichTextEditor(): RichTextEditor {
  const model = makeModel();
  const engine = new WysiwygEngine(model, new FixtureHost(model));
  return new RichTextEditor(engine);
}

/** Detached from any block element on purpose: these tests drive `SelectionToolbar` entirely
 *  through a `currentSelectionContext()` spy (real `RichTextEditor.currentSelectionContext`'s own
 *  DOM/Selection wiring is already covered in `test/rich-text.test.ts`), so the range's content
 *  only needs to be distinguishable text, not a real editable block. */
function makeRange(text: string): Range {
  const node = document.createTextNode(text);
  document.body.appendChild(node);
  const range = document.createRange();
  range.selectNodeContents(node);
  return range;
}

/** Controllable `WritingHelpTransport` fake: `requestWritingHelp()` doesn't settle until the test
 *  calls back the resolver/rejecter it hands out, so a request/selection-change interleaving (or a
 *  transport failure) can be driven deterministically instead of racing real async timing. */
class FakeWritingHelpTransport implements WritingHelpTransport {
  #pending: Array<{ resolve: (reply: WritingHelpReply) => void; reject: (err: unknown) => void }> = [];

  sendOp(): Promise<OpResult> {
    return Promise.resolve({ status: "applied", model: makeModel() });
  }

  onModelUpdate(): () => void {
    return () => {};
  }

  readonly asked: string[][] = [];

  requestWritingHelp(text: string, instruction: string): Promise<WritingHelpReply> {
    this.asked.push([text, instruction]);
    return new Promise((resolve, reject) => {
      this.#pending.push({ resolve, reject });
    });
  }

  resolveOldest(reply: WritingHelpReply): void {
    const next = this.#pending.shift();
    if (!next) throw new Error("no pending requestWritingHelp() call to resolve");
    next.resolve(reply);
  }

  rejectOldest(err: unknown): void {
    const next = this.#pending.shift();
    if (!next) throw new Error("no pending requestWritingHelp() call to reject");
    next.reject(err);
  }
}

describe("SelectionToolbar", () => {
  let shown: (TextBarState | null)[];
  let editor: RichTextEditor;
  let transport: FakeWritingHelpTransport;
  let toolbar: SelectionToolbar;
  let selected: Range | null;
  const latest = () => shown.at(-1);
  const answered = async () => {
    await Promise.resolve();
    await Promise.resolve();
  };
  const select = (range: Range | null) => {
    selected = range;
    document.dispatchEvent(new Event("selectionchange"));
  };

  beforeEach(() => {
    shown = [];
    selected = null;
    editor = makeRichTextEditor();
    vi.spyOn(editor, "currentSelectionContext").mockImplementation(
      () => selected && { blockId: "t1", range: selected, text: selected.toString() });
    transport = new FakeWritingHelpTransport();
    toolbar = new SelectionToolbar(editor, transport, (state) => shown.push(state), document);
  });

  afterEach(() => {
    toolbar.dispose();
    document.body.innerHTML = "";
  });

  it("shows the buttons where the selected text is, and closes with the selection", () => {
    select(null);
    expect(shown).toEqual([]);
    select(makeRange("Range A"));
    expect(shown).toEqual([{ rect: { x: 0, y: 0, width: 0, height: 0 }, formats: [], phase: { kind: "buttons" } }]);
    select(null);
    expect(latest()).toBeNull();
    toolbar.perform("rewrite");
    expect(transport.asked).toEqual([]);
  });

  it("waits until the owner stops dragging over the text", () => {
    document.dispatchEvent(new PointerEvent("pointerdown", { button: 0 }));
    select(makeRange("Range A"));
    expect(shown).toEqual([]);
    document.dispatchEvent(new Event("pointerup"));
    expect(shown).toHaveLength(1);
  });

  it("doesn't wait for the end of a press that a native menu takes", () => {
    document.dispatchEvent(new PointerEvent("pointerdown", { button: 2 }));
    select(makeRange("Range A"));
    document.dispatchEvent(new PointerEvent("pointerdown", { button: 0, ctrlKey: true }));
    toolbar.refresh();
    expect(shown).toHaveLength(2);
    expect(shown).not.toContain(null);
  });

  it("closes while the host's link field is open", () => {
    select(makeRange("Range A"));
    vi.spyOn(editor, "isHoldingForLinkEdit", "get").mockReturnValue(true);
    toolbar.refresh();
    expect(latest()).toBeNull();
  });

  it("asks for a rewrite, shows it, and applies only the text of it", async () => {
    const applied = vi.spyOn(editor, "applyTextReplacement").mockImplementation(() => {});
    const range = makeRange("Range A");
    select(range);
    toolbar.perform("tighten");
    expect(transport.asked).toEqual([["Range A", REWRITE_INSTRUCTIONS.tighten]]);
    expect(latest()?.phase).toEqual({ kind: "rewriting" });
    document.dispatchEvent(new Event("selectionchange")); // the same text: nothing starts again
    transport.resolveOldest({ status: "rewritten", text: "A", notice: "May be shorter." });
    await answered();
    expect(latest()?.phase).toEqual({ kind: "preview", text: "A", notice: "May be shorter." });
    toolbar.perform("accept");
    expect(applied.mock.calls.map(([where, text]) => [where.toString(), text])).toEqual([["Range A", "A"]]);
    expect(latest()).toBeNull();
  });

  it("goes back to the buttons when a rewrite is discarded", async () => {
    select(makeRange("Range A"));
    toolbar.perform("formal");
    transport.resolveOldest({ status: "rewritten", text: "A" });
    await answered();
    toolbar.perform("discard");
    expect(latest()?.phase).toEqual({ kind: "buttons" });
    toolbar.perform("accept");
    expect(latest()?.phase).toEqual({ kind: "buttons" });
  });

  it("Escape discards the suggestion, and only then reaches the text", async () => {
    const reached = vi.fn();
    document.body.addEventListener("keydown", reached);
    const escape = () => document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }));
    select(makeRange("Range A"));
    toolbar.perform("formal");
    transport.resolveOldest({ status: "rewritten", text: "A" });
    await answered();
    escape();
    expect(latest()?.phase).toEqual({ kind: "buttons" });
    expect(reached).not.toHaveBeenCalled();
    escape();
    expect(reached).toHaveBeenCalledOnce();
    document.body.removeEventListener("keydown", reached);
  });

  it("Command-Return accepts the suggestion, and doesn't reach the text, which would end the edit", async () => {
    const reached = vi.fn();
    const perform = vi.spyOn(toolbar, "perform");
    document.body.addEventListener("keydown", reached);
    const commandReturn = () => document.body.dispatchEvent(
      new KeyboardEvent("keydown", { key: "Enter", metaKey: true, bubbles: true, cancelable: true }));
    select(makeRange("Range A"));
    toolbar.perform("formal");
    perform.mockClear();
    expect(commandReturn()).toBe(false);
    expect(perform).not.toHaveBeenCalled(); // no suggestion yet
    transport.resolveOldest({ status: "rewritten", text: "A" });
    await answered();
    expect(commandReturn()).toBe(false);
    expect(perform.mock.calls).toEqual([["accept"]]);
    expect(reached).not.toHaveBeenCalled();
    document.body.removeEventListener("keydown", reached);
  });

  it("drops an answer for a text that is no longer the selected one", async () => {
    select(makeRange("Range A"));
    toolbar.perform("rewrite");
    select(makeRange("Range B"));
    transport.resolveOldest({ status: "rewritten", text: "Stale rewrite of A" });
    await answered();
    expect(latest()?.phase).toEqual({ kind: "buttons" });
  });

  it("says that a rewrite failed, with the host's words where it has some", async () => {
    select(makeRange("Range A"));
    toolbar.perform("rewrite");
    transport.rejectOldest(new Error("network fell over"));
    await answered();
    expect(latest()?.phase).toEqual({ kind: "failed" });
    toolbar.perform("rewrite");
    transport.resolveOldest({ status: "unavailable", message: "Turn on Apple Intelligence." });
    await answered();
    expect(latest()?.phase).toEqual({ kind: "failed", message: "Turn on Apple Intelligence." });
  });

  it("doesn't ask for a rewrite of a text with a formula in it, which would be lost", () => {
    select(makeRange("Range \ufffc"));
    toolbar.perform("rewrite");
    expect(latest()?.phase).toMatchObject({ kind: "failed", message: expect.stringContaining("formula") });
    expect(transport.asked).toEqual([]);
  });
});

describe("the formats in the bar (#2831)", () => {
  it("doesn't open in a code block", () => {
    document.body.innerHTML = `<pre data-anglesite-block-id="t1"><code>Range A</code></pre>`;
    const editor = makeRichTextEditor();
    editor.enter("t1");
    let state: TextBarState | null = null;
    const toolbar = new SelectionToolbar(editor, new FakeWritingHelpTransport(), (next) => (state = next));
    const text = document.querySelector("code")!.firstChild!;
    document.getSelection()!.setBaseAndExtent(text, 0, text, 5);
    toolbar.refresh();
    expect(state).toBeNull();
    toolbar.dispose();
  });

  it("shows which ones the text has, and keeps the text selected when one goes on or off", () => {
    document.body.innerHTML = `<p data-anglesite-block-id="t1">Range A Range B</p>`;
    const editor = makeRichTextEditor();
    editor.enter("t1");
    let state: TextBarState | null = null;
    const toolbar = new SelectionToolbar(editor, new FakeWritingHelpTransport(), (next) => (state = next));
    const text = document.querySelector("p")!.firstChild!;
    document.getSelection()!.setBaseAndExtent(text, 6, text, 13);
    toolbar.refresh();
    const step = (format: "strong" | "em") => {
      toolbar.perform(format);
      return [document.querySelector("p")!.innerHTML, state?.formats, document.getSelection()!.toString()];
    };
    expect(step("strong")).toEqual(["Range <strong>A Range</strong> B", ["strong"], "A Range"]);
    expect(step("em")).toEqual(["Range <strong><em>A Range</em></strong> B", ["strong", "em"], "A Range"]);
    expect(step("strong")).toEqual(["Range <em>A Range</em> B", ["em"], "A Range"]);
    expect(step("em")).toEqual(["Range A Range B", [], "A Range"]);
    toolbar.dispose();
    editor.dispose();
    document.body.innerHTML = "";
  });

  it.each([
    // The selection starts at the end of the text before the bold word, as after a drag.
    [`One <strong>two</strong> three`, "", "two", "One two three"],
    // A `<b>` isn't bold that says something. It looks the same, so one takes the place of the other.
    [`One <b>two</b> three`, "", "two", "One <strong>two</strong> three"],
    // Only the selected part of a format goes.
    [`<strong>One two three</strong>`, "One ", "two", "<strong>One </strong>two<strong> three</strong>"],
    [`<strong>One <em>two three</em></strong>`, "One ", "two", "<strong>One </strong><em>two</em><strong><em> three</em></strong>"],
    // Text that is bold in part is all bold after a click, in one piece.
    [`One <strong>two</strong> three`, "One ", "two three", "One <strong>two three</strong>"],
    [`<b>One</b> two`, "", "One two", "<strong>One two</strong>"],
  ])("bold on %s, selected from after '%s'", (html, before, words, expected) => {
    document.body.innerHTML = `<p data-anglesite-block-id="t1">${html}</p>`;
    const editor = makeRichTextEditor();
    editor.enter("t1");
    const p = document.querySelector("p")!;
    const texts: Text[] = [];
    const walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) texts.push(walker.currentNode as Text);
    // The latest place for the start, and the earliest for the end, that still has the words.
    const place = (offset: number): [Text, number] => {
      let left = offset;
      for (const text of texts) {
        if (left <= text.length) return [text, left];
        left -= text.length;
      }
      throw new Error("outside of the text");
    };
    const from = before === "" ? p.textContent!.indexOf(words) : before.length;
    document.getSelection()!.setBaseAndExtent(...place(from), ...place(from + words.length));
    editor.toggleFormat("strong");
    expect(p.innerHTML).toBe(expected);
    expect(document.getSelection()!.toString()).toBe(words);
    editor.dispose();
    document.body.innerHTML = "";
  });

  it.each([
    [`H<sub>2</sub>O`, "2", "sup", `H<sup>2</sup>O`],
    [`x<sup>10</sup>`, "x10", "sub", `<sub>x10</sub>`],
    [`<del>one two</del>`, "one", "ins", `<ins>one</ins><del> two</del>`],
    [`<strong>m<sup>2</sup></strong>`, "2", "sup", `<strong>m2</strong>`],
    [`Press Esc`, "Esc", "kbd", `Press <kbd>Esc</kbd>`],
  ] as const)("%s, with '%s' selected, and then %s (#2831)", (html, words, kind, expected) => {
    document.body.innerHTML = `<p data-anglesite-block-id="t1">${html}</p>`;
    const editor = makeRichTextEditor();
    editor.enter("t1");
    let state: TextBarState | null = null;
    const toolbar = new SelectionToolbar(editor, new FakeWritingHelpTransport(), (next) => (state = next));
    const p = document.querySelector("p")!;
    const walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
    const texts: Text[] = [];
    while (walker.nextNode()) texts.push(walker.currentNode as Text);
    const first = texts.find((text) => words.startsWith(text.data) || text.data.includes(words))!;
    const last = [...texts].reverse().find((text) => words.endsWith(text.data) || text.data.includes(words))!;
    const start = Math.max(first.data.indexOf(words), 0);
    document.getSelection()!.setBaseAndExtent(first, start, last, last === first ? start + words.length : last.length);
    editor.applyFormat(kind);
    toolbar.refresh();
    expect(p.innerHTML).toBe(expected);
    expect(document.getSelection()!.toString()).toBe(words);
    expect((state as TextBarState | null)?.formats.includes(kind)).toBe(expected.includes(`<${kind}>`));
    toolbar.dispose();
    editor.dispose();
    document.body.innerHTML = "";
  });

  it("saves bold that goes on and off again, each as an Undo step of its own", async () => {
    document.body.innerHTML = `<p data-anglesite-block-id="t1">Range A Range B</p>`;
    const model = makeModel();
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    const saved: unknown[] = [];
    engine.onEvent((event) => {
      if (event.type === "applied" && event.op.kind === "editText") saved.push([event.op.previousRuns, event.op.runs]);
    });
    const editor = new RichTextEditor(engine);
    editor.enter("t1");
    const text = document.querySelector("p")!.firstChild!;
    document.getSelection()!.setBaseAndExtent(text, 0, text, 15);
    editor.toggleFormat("strong");
    editor.toggleFormat("strong");
    await new Promise((resolve) => setTimeout(resolve, 0));
    const plain = [{ kind: "text", text: "Range A Range B" }];
    const bold = [{ kind: "strong", text: "Range A Range B" }];
    expect(saved).toEqual([[plain, bold], [bold, plain]]);
    editor.dispose();
    document.body.innerHTML = "";
  });
});
