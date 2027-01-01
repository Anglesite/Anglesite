// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { BlockTyping } from "../src/block-typing.js";
import { WysiwygEngine } from "../src/engine.js";
import { BLOCK_ID_ATTR } from "../src/hit-test.js";
import { renameBlockIds } from "../src/host/block-stamping.js";
import { showsInPlace } from "../src/model-ops.js";
import { RichTextEditor } from "../src/rich-text.js";
import { SlashMenu } from "../src/slash-menu.js";
import type { SlashMenuItem, SlashMenuState } from "../src/slash-menu.js";
import type { BlockModel, BlockNode, BlockSpec } from "../src/types.js";
import { NumberingHost } from "./numbering-host.js";

const spec = (componentName: string, extra: Partial<BlockSpec> = {}): BlockSpec => ({
  kind: "text", componentName, props: {}, slots: {}, sourceSpan: [0, 0], ...extra,
});
const items: SlashMenuItem[] = [
  { id: "p", title: "Paragraph", keywords: ["text"], block: spec("p") },
  { id: "h2", title: "Heading", keywords: ["title", "überschrift"], block: spec("h2") },
  { id: "ul", title: "Bulleted List", keywords: [], block: spec("ul", { kind: "element", children: [spec("li")] }) },
  { id: "callout", title: "Callout", keywords: ["tip"], block: spec("Callout", { kind: "astro", manifestName: "Callout" }) },
];
const DEBOUNCE_MS = 400;

let host: NumberingHost;
let engine: WysiwygEngine;
let richText: RichTextEditor;
let typing: BlockTyping;
let menu: SlashMenu;
let shown: SlashMenuState | null;

function setUp(html: string): void {
  document.body.innerHTML = html;
  const els = Array.from(document.body.children);
  const blocks = els.map((el, i): BlockNode => {
    el.setAttribute(BLOCK_ID_ATTR, `n${i + 1}`);
    return {
      id: `n${i + 1}`, kind: "text", componentName: el.tagName.toLowerCase(), props: {}, slots: {}, sourceSpan: [0, 0],
      richText: el.textContent ? [{ kind: "text", text: el.textContent }] : [],
    };
  });
  const model: BlockModel = {
    path: "src/pages/index.astro", version: "v0", rootIds: blocks.map((b) => b.id),
    blocks: Object.fromEntries(blocks.map((b) => [b.id, b])),
  };
  host = new NumberingHost(model);
  engine = new WysiwygEngine(model, host);
  engine.onEvent((event) => {
    if (event.type === "applied" && event.renamed) renameBlockIds(document, event.renamed);
  });
  richText = new RichTextEditor(engine, { debounceMs: DEBOUNCE_MS, onEditingChange: () => menu?.refresh() });
  typing = new BlockTyping(engine, richText);
  shown = null;
  menu = new SlashMenu(richText, typing, items, (state) => (shown = state));
  typing.listen();
}

/** Puts the caret at the end of the `index`-th block and starts the edit. */
function edit(index = 0): void {
  const el = document.body.children[index] as HTMLElement;
  richText.enter(el.getAttribute(BLOCK_ID_ATTR)!);
  if (!el.firstChild) el.append("");
  document.getSelection()!.collapse(el.lastChild, el.lastChild!.textContent!.length);
}

const el0 = (): Element => document.body.children[0]!;

function type(text: string): void {
  for (const letter of text) {
    const { startContainer, startOffset } = document.getSelection()!.getRangeAt(0);
    richText.activeElement!.querySelector("br")?.remove(); // a browser takes the empty line's <br> out
    const node = startContainer.nodeType === 3 ? (startContainer as Text) : startContainer.appendChild(document.createTextNode(""));
    const at = startContainer.nodeType === 3 ? startOffset : 0;
    node.insertData(at, letter);
    document.getSelection()!.collapse(node, at + 1);
    richText.activeElement!.dispatchEvent(new InputEvent("input", { bubbles: true }));
  }
}

function key(name: string, init: KeyboardEventInit = {}): KeyboardEvent {
  const event = new KeyboardEvent("keydown", { key: name, bubbles: true, cancelable: true, ...init });
  richText.activeElement!.dispatchEvent(event);
  return event;
}

beforeEach(() => vi.useFakeTimers());
afterEach(() => {
  menu.dispose();
  typing.dispose();
  richText.dispose();
  vi.useRealTimers();
});

describe("SlashMenu (#2831)", () => {
  it.each([["", "/", true], ["One ", "/", true], ["and", "/or", false], ["https:", "//x", false], ["", "/a b", false]])(
    "after %j, typing %j opens it: %s", (before, typed, opens) => {
      setUp(`<p>${before}</p>`);
      edit();
      type(typed);
      expect(menu.isOpen).toBe(opens);
    });

  it("opens after a line break", () => {
    setUp(`<p>One<br></p>`);
    edit();
    const line = el0().appendChild(document.createTextNode(""));
    document.getSelection()!.collapse(line, 0);
    line.data = "/call";
    document.getSelection()!.collapse(line, 5);
    richText.activeElement!.dispatchEvent(new InputEvent("input", { bubbles: true }));
    expect(shown?.items).toEqual(["callout"]);
  });

  it("narrows by the start of a word in the title or the keywords, without accents, best first", () => {
    setUp(`<p></p>`);
    edit();
    type("/");
    expect(shown?.items).toEqual(["p", "h2", "ul", "callout"]);
    type("t");
    expect(shown?.items).toEqual(["p", "h2", "callout"]);
    type("i");
    expect(shown).toMatchObject({ items: ["h2", "callout"], selected: "h2" });
    type("x");
    expect(shown).toBeNull();
  });

  it.each([["/uber", "h2"], ["/bulletedl", "ul"], ["/LIST", "ul"]])("%s finds %s", (typed, id) => {
    setUp(`<p></p>`);
    edit();
    type(typed);
    expect(shown?.items).toEqual([id]);
  });

  it("stays out of a list, a held key with a modifier, and an old / that the caret comes back to", () => {
    setUp(`<li></li><p>See /he</p>`);
    edit(0);
    type("/");
    expect(menu.isOpen).toBe(false);
    edit(1);
    menu.refresh();
    expect(menu.isOpen).toBe(false);
    type("a");
    expect(menu.isOpen).toBe(true);
    expect(key("ArrowDown", { altKey: true }).defaultPrevented).toBe(false);
  });

  it("holds the command back from the page's source, and sends it when the edit ends", async () => {
    setUp(`<p>One</p>`);
    edit();
    type(" /he");
    await vi.advanceTimersByTimeAsync(5000);
    expect(host.sent).toEqual([]);
    richText.exit();
    expect(shown).toBeNull();
    await vi.advanceTimersByTimeAsync(1);
    expect(host.model.blocks.n1?.richText).toEqual([{ kind: "text", text: "One /he" }]);
  });

  it("Escape closes it for this /, but not for the next one", () => {
    setUp(`<p></p>`);
    edit();
    type("/h");
    expect(key("Escape").defaultPrevented).toBe(true);
    expect(shown).toBeNull();
    type("e");
    expect(shown).toBeNull();
    expect(richText.activeBlockId).toBe("n1");
    type(" /");
    expect(shown).not.toBeNull();
  });

  it("Return makes an empty paragraph the chosen block and goes on in it", async () => {
    setUp(`<h1>Title</h1><p></p><p>End</p>`);
    edit(1);
    type("/list");
    key("Enter");
    expect(shown).toBeNull();
    expect(document.body.children[1]!.outerHTML.replace(/ (data|content|tab|aria)[a-z-]*="[^"]*"/g, "")).toBe("<ul><li><br></li></ul>");
    type("Milk");
    await vi.advanceTimersByTimeAsync(DEBOUNCE_MS);
    expect(host.sent.map((e) => e.op.kind)).toEqual(["replaceBlocks", "editText"]);
    expect(host.model.rootIds.map((id) => host.model.blocks[id]!.componentName)).toEqual(["h1", "ul", "p"]);
    expect(host.model.blocks.n3).toMatchObject({ componentName: "li", richText: [{ kind: "text", text: "Milk" }] });
    expect(document.querySelector("li")?.getAttribute(BLOCK_ID_ATTR)).toBe("n3");
    expect(document.querySelectorAll("p")[0]?.getAttribute(BLOCK_ID_ATTR)).toBe("n4");
  });

  it("takes /equation out of the text, and has the host ask for the formula there", async () => {
    setUp("<p>So </p>");
    let asked = 0;
    richText.dispose();
    richText = new RichTextEditor(engine, { debounceMs: DEBOUNCE_MS, onEditFormula: () => asked++ });
    typing = new BlockTyping(engine, richText);
    menu.dispose();
    menu = new SlashMenu(richText, typing, [{ id: "math", title: "Equation", keywords: [], block: spec("math", { kind: "element" }) }], (state) => (shown = state));
    edit();
    type("/eq");
    menu.choose("math");
    expect(asked).toBe(1);
    expect(shown).toBeNull();
    expect(richText.beginFormulaEdit()).toEqual({ source: null, isAlone: false });
    richText.commitFormulaEdit("<math><mi>x</mi></math>");
    richText.exit();
    await vi.runAllTimersAsync();
    expect(host.model.blocks.n1!.richText).toEqual([{ kind: "text", text: "So " }, { kind: "math", text: "\ufffc", value: "<math><mi>x</mi></math>" }]);
  });

  it("a text block takes over the text that is there, and the caret stays in its place", async () => {
    setUp(`<p class="lead">One two</p>`);
    edit();
    document.getSelection()!.collapse(document.querySelector("p")!.firstChild, 4);
    type("/head");
    key("Tab");
    expect(document.querySelector("h2")?.textContent).toBe("One two");
    expect(document.querySelector("h2")?.className).toBe("");
    expect(document.getSelection()!.anchorOffset).toBe(4);
    await vi.advanceTimersByTimeAsync(1);
    expect(host.model.blocks.n1).toMatchObject({ componentName: "h2", richText: [{ kind: "text", text: "One two" }] });
  });

  it.each([["/head", false], ["/bul", true], ["/call", false]])(
    "%s keeps the place in a component's named slot", async (typed, isList) => {
      setUp(`<p>Hi </p>`);
      engine.modelSync.current.blocks.n1!.props = { slot: "title", class: "big" };
      edit();
      type(typed);
      key("Enter");
      await vi.runAllTimersAsync();
      const op = host.sent[0]!.op;
      if (op.kind !== "replaceBlocks") throw new Error(op.kind);
      const added = op.inserted.at(-1)!;
      expect(added.props).toEqual({ slot: "title" });
      expect(added.children?.[0]?.props).toEqual(isList ? {} : undefined);
    });

  it("leaves a paragraph as it is in the source when a component goes after it", async () => {
    setUp(`<p>One</p>`);
    engine.modelSync.current.blocks.n1!.richText = [{ text: "One", kind: "text" }]; // the host's order
    edit();
    type(" /call");
    key("Enter");
    await vi.runAllTimersAsync();
    const op = host.sent[0]!.op;
    expect(op.kind === "replaceBlocks" && op.inserted.map((b) => [b.id === "n1", b.existing])).toEqual([[true, true], [false, undefined]]);
  });

  it("the block it already is only loses the command", async () => {
    setUp(`<p class="lead">One</p>`);
    edit();
    type(" /para");
    key("Enter");
    await vi.advanceTimersByTimeAsync(DEBOUNCE_MS);
    expect(document.querySelector("p.lead")?.textContent).toBe("One\u00a0"); // a space that the page shows
    expect(host.sent).toEqual([]);
  });

  it.each([["", ["Callout"]], ["One ", ["p", "Callout"]]])("a component goes in place of %j, or after it, and is selected", async (text, tags) => {
    setUp(`<p>${text}</p>`);
    edit();
    type("/call");
    menu.choose("callout"); // a click in the host's list
    await vi.advanceTimersByTimeAsync(1);
    expect(host.model.rootIds.map((id) => host.model.blocks[id]!.componentName)).toEqual(tags);
    expect(engine.selection.current).toBe(host.model.rootIds.at(-1));
    expect(richText.activeBlockId).toBeNull();
    expect(showsInPlace(host.sent[0]!.op)).toBe(false); // the page loads again to show it
  });
});
