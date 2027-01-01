// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { BlockTyping } from "../src/block-typing.js";
import { WysiwygEngine } from "../src/engine.js";
import { BLOCK_ID_ATTR } from "../src/hit-test.js";
import { renameBlockIds } from "../src/host/block-stamping.js";
import { __testables } from "../src/host/mount.js";
import { PasteHandler } from "../src/paste.js";
import { RichTextEditor, blockRuns, listsIn, runsFromElement } from "../src/rich-text.js";
import { showsInPlace } from "../src/model-ops.js";
import type { BlockModel, BlockNode, BlockSpec } from "../src/types.js";
import { NumberingHost, numbered } from "./numbering-host.js";

const TEXT = "p:not(:has(label)), h1, h2, h3, li, dt, dd, figcaption, button, address, pre, label, summary";
let cleanUp: (() => void)[] = [];
afterEach(() => {
  for (const clean of cleanUp.splice(0)) clean();
});

/** The page `html`, the model a host would have for it, and an editor on both. */
function setUp(html: string) {
  document.body.innerHTML = html;
  const blocks: Record<string, BlockNode> = {};
  let count = 0;
  const read = (el: Element): string => {
    count += 1;
    const id = `n${count}`;
    el.setAttribute(BLOCK_ID_ATTR, id);
    const isText = el.matches(TEXT) && !el.querySelector("img");
    const block: BlockNode = {
      id, kind: isText ? "text" : "element", componentName: el.matches("x-value") ? "" : el.tagName.toLowerCase(),
      props: Object.fromEntries(Array.from(el.attributes).filter((a) => a.name !== BLOCK_ID_ATTR).map((a) => [a.name, a.value])),
      slots: {}, sourceSpan: [0, 0],
      ...(isText ? { richText: (listsIn(el).length > 0 || el.matches("pre") ? blockRuns : runsFromElement)(el, { keepLastBreak: true }) } : {}),
    };
    blocks[id] = block;
    const inside = isText ? listsIn(el) : Array.from(el.children);
    if (inside.length > 0) block.slots.default = inside.map(read);
    return id;
  };
  const rootIds = Array.from(document.body.children).map(read);
  const model = numbered({ path: "src/pages/index.astro", rootIds, blocks }, "v0");
  const host = new NumberingHost(model);
  const engine = new WysiwygEngine(model, host);
  engine.onEvent((event) => {
    if (event.type === "applied" && event.renamed) renameBlockIds(document, event.renamed);
  });
  const richText = new RichTextEditor(engine);
  const typing = new BlockTyping(engine, richText).listen();
  cleanUp.push(() => typing.dispose(), () => richText.dispose());
  return { host, engine, richText, typing };
}

/** Starts the edit in the `index`-th element matching `selector`, `offset` characters in. */
function caretIn(richText: RichTextEditor, selector: string, offset: number, index = 0): HTMLElement {
  const el = document.querySelectorAll<HTMLElement>(selector)[index]!;
  richText.enter(el.getAttribute(BLOCK_ID_ATTR)!);
  const walker = document.createTreeWalker(richText.activeElement!, NodeFilter.SHOW_TEXT);
  let left = offset;
  for (let text = walker.nextNode(); text; text = walker.nextNode()) {
    const length = text.textContent!.length;
    if (left <= length) {
      document.getSelection()!.collapse(text, left);
      return el;
    }
    left -= length;
  }
  document.getSelection()!.collapse(richText.activeElement, 0);
  return el;
}

function key(richText: RichTextEditor, name: string, init: KeyboardEventInit = {}): KeyboardEvent {
  const event = new KeyboardEvent("keydown", { key: name, bubbles: true, cancelable: true, ...init });
  richText.activeElement!.dispatchEvent(event);
  return event;
}

function type(richText: RichTextEditor, text: string): void {
  const range = document.getSelection()!.getRangeAt(0);
  const node = document.createTextNode(text);
  range.insertNode(node);
  document.getSelection()!.collapse(node, text.length);
  richText.activeElement!.dispatchEvent(new Event("input", { bubbles: true }));
}

/** The page's text blocks, as the reader sees them: `tag:text`. */
const shown = (): string[] =>
  Array.from(document.querySelectorAll(TEXT)).map((el) => `${el.tagName.toLowerCase()}:${ownText(el)}`);
/** An element's text, without that of the lists in it. */
const ownText = (el: Element): string => {
  const copy = el.cloneNode(true) as Element;
  for (const list of copy.querySelectorAll("ul, ol")) list.remove();
  return copy.textContent ?? "";
};
/** The same, as the host has them. */
const saved = (model: BlockModel): string[] => {
  const list = (ids: string[]): string[] => ids.flatMap((id) => {
    const block = model.blocks[id]!;
    if (block.kind !== "text") return Object.values(block.slots).flatMap(list);
    return [`${block.componentName}:${(block.richText ?? []).map((r) => r.text).join("")}`, ...Object.values(block.slots).flatMap(list)];
  });
  return list(model.rootIds);
};
/** The page's markup, without what the editor adds. */
const outline = (): string => {
  const copy = document.body.cloneNode(true) as HTMLElement;
  for (const el of copy.querySelectorAll("anglesite-text")) el.replaceWith(...el.childNodes);
  for (const el of copy.querySelectorAll("br")) el.remove();
  return copy.innerHTML.replace(/ (data|content|tab|aria)[a-z-]*="[^"]*"/g, "");
};
const settled = () => new Promise((resolve) => setTimeout(resolve, 0));

/** Every block of the host's model has its element on the page, under the host's id. */
function expectInStep(host: NumberingHost): void {
  const trimmed = (texts: string[]): string[] => texts.map((text) => text.trimEnd());
  expect(trimmed(shown())).toEqual(trimmed(saved(host.model))); // the source has no space at the end
  const onPage = Array.from(document.querySelectorAll(`[${BLOCK_ID_ATTR}]`)).map((el) => el.getAttribute(BLOCK_ID_ATTR));
  expect(onPage).toEqual(onPage.map((_, i) => `n${i + 1}`));
}

describe("Return (#2831)", () => {
  it("splits a paragraph at the caret, keeps its class, and goes on in the second half", async () => {
    const { host, engine, richText } = setUp(`<section><p id="intro" class="lead">Hello <strong>big</strong> world</p></section><h2>Next</h2>`);
    caretIn(richText, "p", 8);
    expect(key(richText, "Enter").defaultPrevented).toBe(true);
    expect(document.querySelector("section")!.innerHTML.replace(/ (data|content|tab|aria)[a-z-]*="[^"]*"/g, "")).toBe(
      `<p id="intro" class="lead">Hello <strong>bi</strong></p><p class="lead"><strong>g</strong> world</p>`,
    );
    const second = document.querySelectorAll("p")[1];
    expect(richText.activeElement).toBe(second);
    expect(second?.contains(document.getSelection()!.anchorNode)).toBe(true);
    await settled();
    expectInStep(host);
    expect(richText.activeBlockId).toBe("n3");
    expect(engine.selection.current).toBe("n3");
    expect(engine.modelSync.current).toEqual(host.model);
    expect(host.sent.map((e) => e.op.kind)).toEqual(["replaceBlocks"]);
    const op = host.sent[0]!.op;
    expect(op.kind === "replaceBlocks" && op.inserted.map((b) => b.attrsFrom)).toEqual(["n2", "n2"]);
  });

  it.each([["p", "p"], ["h2", "p"], ["li", "li"], ["dt", "dd"], ["dd", "dt"]])("at the end of a %s starts a %s", async (tag, next) => {
    const { host, richText } = setUp(`<div><${tag} class="big" data-astro-cid-abc="">Hello</${tag}></div>`);
    caretIn(richText, tag, 5);
    key(richText, "Enter");
    const el = richText.activeElement!;
    expect(el.tagName.toLowerCase()).toBe(next);
    expect(el.innerHTML).toBe("<br>"); // keeps the empty line open
    expect(el.hasAttribute("data-astro-cid-abc")).toBe(true); // the page's own styles reach it
    expect(el.className).toBe(tag === next ? "big" : "");
    type(richText, "More");
    richText.exit();
    await settled();
    expect(saved(host.model)).toEqual([`${tag}:Hello`, `${next}:More`]);
    expectInStep(host);
  });

  it("keeps the paragraph after a heading in the heading's named slot, and nothing else of it", async () => {
    const { host, richText } = setUp(`<h2 slot="title" class="big">Hello</h2>`);
    caretIn(richText, "h2", 5);
    key(richText, "Enter");
    await settled();
    const op = host.sent[0]!.op;
    expect(op.kind === "replaceBlocks" && op.inserted[1]!.props).toEqual({ slot: "title" });
  });

  it("keeps a line break that the page had at the end of the text", async () => {
    const { host, richText } = setUp(`<p>Hello<br></p>`);
    caretIn(richText, "p", 2);
    key(richText, "Enter");
    await settled();
    expect(saved(host.model)).toEqual(["p:He", "p:llo\n"]);
    caretIn(richText, "p", 0, 1);
    key(richText, "Backspace");
    await settled();
    expect(saved(host.model)).toEqual(["p:Hello\n"]);
  });

  it("in the middle of a heading makes two headings, and at its start an empty one before it", async () => {
    const { host, richText } = setUp(`<h2>Hello</h2>`);
    caretIn(richText, "h2", 2);
    key(richText, "Enter");
    caretIn(richText, "h2", 0);
    key(richText, "Enter");
    await settled();
    expect(shown()).toEqual(["h2:", "h2:He", "h2:llo"]);
    expectInStep(host);
  });

  it("leaves the spaces at the split out of the source, as the host does, but keeps them on the page", async () => {
    const { host, richText } = setUp(`<p>Hello big world</p>`);
    caretIn(richText, "p", 5);
    key(richText, "Enter");
    await settled();
    expect(saved(host.model)).toEqual(["p:Hello", "p:big world"]);
    type(richText, "x");
    richText.flush();
    // Undo of the typing must put back exactly what the split wrote.
    const typed = host.sent.at(-1)!.op;
    expect(typed.kind === "editText" && typed.previousRuns).toEqual([{ kind: "text", text: "big world" }]);
  });

  it("an edit started before the last one is answered starts from the new text", () => {
    const { host, engine, richText } = setUp(`<p>One</p><p>Two</p>`);
    host.hold();
    caretIn(richText, "p", 3);
    type(richText, "!");
    richText.exit();
    expect(engine.modelSync.current.blocks.n1?.richText).toEqual([{ kind: "text", text: "One!" }]);
    expect(engine.modelSync.confirmed.blocks.n1?.richText).toEqual([{ kind: "text", text: "One" }]);
    host.release();
  });

  it("replaces the selected text", async () => {
    const { host, richText } = setUp(`<p>Hello world</p>`);
    const el = caretIn(richText, "p", 0);
    document.getSelection()!.setBaseAndExtent(el.firstChild!, 2, el.firstChild!, 8);
    key(richText, "Enter");
    await settled();
    expect(saved(host.model)).toEqual(["p:He", "p:rld"]);
  });

  it("sends what was typed just before it in the same edit", async () => {
    const { host, richText } = setUp(`<p>Hello</p>`);
    caretIn(richText, "p", 5);
    type(richText, " there");
    key(richText, "Enter");
    await settled();
    expect(saved(host.model)).toEqual(["p:Hello there", "p:"]);
    expect(host.sent).toHaveLength(1);
  });

  it("keeps up with typing that is faster than the host", async () => {
    const { host, engine, richText } = setUp(`<h1>Title</h1><p>One</p><p>Last</p>`);
    host.hold();
    caretIn(richText, "h1", 5);
    for (const word of ["a", "b", "c"]) {
      key(richText, "Enter");
      type(richText, word);
    }
    richText.exit();
    expect(host.sent).toHaveLength(1);
    host.release();
    await vi.waitFor(() => expect(host.sent).toHaveLength(4));
    await settled();
    expect(saved(host.model)).toEqual(["h1:Title", "p:a", "p:b", "p:c", "p:One", "p:Last"]);
    expectInStep(host);
    expect(engine.modelSync.current).toEqual(host.model);
  });

  it("does nothing new when held down, with a modifier, or where a paragraph can't go", async () => {
    const { host, richText } = setUp(
      `<p>Hello</p><button>Buy</button><figure><img><figcaption>A cat</figcaption></figure><x-value><p>Maybe</p></x-value>`);
    caretIn(richText, "p", 2);
    expect(key(richText, "Enter", { repeat: true }).defaultPrevented).toBe(true);
    expect(key(richText, "Enter", { shiftKey: true }).defaultPrevented).toBe(false);
    for (const [selector, index] of [["button", 0], ["figcaption", 0], ["p", 1]] as const) {
      caretIn(richText, selector, 2, index);
      key(richText, "Enter");
      expect(richText.activeBlockId).toBeNull(); // Return ends the edit there
    }
    await settled();
    expect(host.sent).toEqual([]);
  });

  it("also comes from dictation", () => {
    const { richText } = setUp(`<p>Hello</p>`);
    const el = caretIn(richText, "p", 5);
    const event = new InputEvent("beforeinput", { inputType: "insertParagraph", bubbles: true, cancelable: true });
    el.dispatchEvent(event);
    expect(event.defaultPrevented).toBe(true);
    expect(shown()).toEqual(["p:Hello", "p:"]);
  });
});

describe("Return in an empty item (#2831)", () => {
  it("ends the list, and the paragraph goes between what is before and after it", async () => {
    const { host, richText } = setUp(`<ol><li>a</li><li>b</li></ol>`);
    caretIn(richText, "li", 1);
    key(richText, "Enter");
    expect(shown()).toEqual(["li:a", "li:", "li:b"]);
    key(richText, "Enter");
    type(richText, "New");
    richText.exit();
    await settled();
    expect(shown()).toEqual(["li:a", "p:New", "li:b"]);
    expect(document.querySelectorAll("ol")).toHaveLength(2);
    expectInStep(host);
  });

  it("ends a quote at its last paragraph only", async () => {
    const { host, richText } = setUp(`<blockquote><p>a</p><p>b</p></blockquote>`);
    caretIn(richText, "p", 1, 1);
    key(richText, "Enter");
    key(richText, "Enter");
    expect(document.body.lastElementChild).toBe(richText.activeElement);
    caretIn(richText, "p", 1, 0);
    key(richText, "Enter");
    key(richText, "Enter");
    await settled();
    expect(document.querySelectorAll("blockquote p")).toHaveLength(4);
    expectInStep(host);
  });
});

describe("a comment between two blocks (#2831)", () => {
  it.each([["Backspace", 1, 0, "One"], ["Delete", 0, 3, "Two"]] as const)("%s goes on to the next text and joins nothing", async (name, index, at, text) => {
    const { host, engine, richText } = setUp(`<p>One</p><p>Two</p>`);
    engine.modelSync.getBlock("n2")!.commentBefore = true;
    caretIn(richText, "p", at, index);
    expect(key(richText, name).defaultPrevented).toBe(true);
    expect(shown()).toEqual(["p:One", "p:Two"]);
    expect(richText.activeElement!.textContent).toBe(text);
    await settled();
    expect(host.sent).toEqual([]);
  });
});

describe("a comment in a list (#2831)", () => {
  it("keeps the list when its last item would leave it", async () => {
    const { host, engine, richText } = setUp(`<ul><li></li></ul>`);
    engine.modelSync.current.blocks[engine.modelSync.current.rootIds[0]!]!.commentInside = true;
    caretIn(richText, "li", 0);
    key(richText, "Backspace");
    expect(shown()).toEqual(["li:"]);
    await settled();
    expect(host.sent).toEqual([]);
  });
});

describe("lists in lists (#2831)", () => {
  const LIST = `<ul class="x"><li>a</li><li>b</li><li>c</li></ul>`;

  it("Tab puts an item in a list in the item before it, then in that list, with the caret where it was", async () => {
    const { host, richText } = setUp(LIST);
    caretIn(richText, "li", 1, 1);
    expect(key(richText, "Tab").defaultPrevented).toBe(true);
    type(richText, "!");
    richText.flush();
    expect(outline()).toBe(`<ul class="x"><li>a<ul><li>b!</li></ul></li><li>c</li></ul>`);
    await settled();
    expectInStep(host);
    caretIn(richText, "li", 0, 2);
    key(richText, "Tab");
    await settled();
    expect(outline()).toBe(`<ul class="x"><li>a<ul><li>b!</li><li>c</li></ul></li></ul>`);
    expectInStep(host);
    expect(host.sent.filter((e) => e.op.kind === "replaceBlocks")).toHaveLength(2);
  });

  it("Tab on the first item does nothing, and doesn't leave the text", async () => {
    const { host, richText } = setUp(LIST);
    const el = caretIn(richText, "li", 0);
    expect(key(richText, "Tab").defaultPrevented).toBe(true);
    expect(key(richText, "Tab", { shiftKey: true }).defaultPrevented).toBe(true);
    expect(richText.activeElement).toBe(el);
    await settled();
    expect(host.sent).toEqual([]);
  });

  it("the menu's indent commands do the same for the selected item", async () => {
    const { host, engine, typing } = setUp(`${LIST}<p>d</p>`);
    engine.selection.select("n3");
    expect(typing.indent("in")).toBe(true);
    expect(outline()).toBe(`<ul class="x"><li>a<ul><li>b</li></ul></li><li>c</li></ul><p>d</p>`);
    expect(typing.indent("in")).toBe(false);
    await settled();
    expect(typing.indent("out")).toBe(true);
    await settled();
    expect(outline()).toBe(`${LIST}<p>d</p>`);
    expectInStep(host);
    expect(typing.indent("in", "n5")).toBe(false);
  });

  it("Tab and Shift-Tab change nothing in a list that a component draws", async () => {
    const { host, richText } = setUp(`<my-steps><li>a</li><li>b</li></my-steps>`);
    caretIn(richText, "li", 0, 1);
    key(richText, "Tab");
    key(richText, "Tab", { shiftKey: true });
    await settled();
    expect(outline()).toBe(`<my-steps><li>a</li><li>b</li></my-steps>`);
    expect(host.sent).toEqual([]);
  });

  it("Tab in a paragraph is left to the browser", () => {
    const { richText } = setUp(`<p>a</p>`);
    caretIn(richText, "p", 0);
    expect(key(richText, "Tab").defaultPrevented).toBe(false);
  });

  it("Shift-Tab moves an item out, and the items after it go with it", async () => {
    const { host, richText } = setUp(`<ol><li>a<ul id="u" class="y"><li>b</li><li>c</li><li>d</li></ul></li><li>e</li></ol>`);
    caretIn(richText, "li", 1, 2);
    key(richText, "Tab", { shiftKey: true });
    type(richText, "!");
    richText.flush();
    await settled();
    expect(outline()).toBe(`<ol><li>a<ul id="u" class="y"><li>b</li></ul></li><li>c!<ul class="y"><li>d</li></ul></li><li>e</li></ol>`);
    expectInStep(host);
    caretIn(richText, "li", 0, 1);
    key(richText, "Tab", { shiftKey: true });
    await settled();
    expect(outline()).toBe(`<ol><li>a</li><li>b</li><li>c!<ul class="y"><li>d</li></ul></li><li>e</li></ol>`);
    expectInStep(host);
  });

  it("Shift-Tab puts the items after it at the end of the list that the item has", async () => {
    const { host, richText } = setUp(`<ul><li>a<ul><li>b<ol><li>c</li></ol></li><li>d</li></ul></li></ul>`);
    caretIn(richText, "li", 0, 1);
    key(richText, "Tab", { shiftKey: true });
    await settled();
    expect(outline()).toBe(`<ul><li>a</li><li>b<ol><li>c</li><li>d</li></ol></li></ul>`);
    expectInStep(host);
  });

  it("Return in an empty item moves it out one level, then ends the list", async () => {
    const { host, richText } = setUp(`<ul><li>a<ul><li>b</li><li></li></ul></li></ul>`);
    caretIn(richText, "li", 0, 2);
    key(richText, "Enter");
    expect(outline()).toBe(`<ul><li>a<ul><li>b</li></ul></li><li></li></ul>`);
    key(richText, "Enter");
    await settled();
    expect(outline()).toBe(`<ul><li>a<ul><li>b</li></ul></li></ul><p></p>`);
    expectInStep(host);
  });

  it("Return in an item with a list splits its text, and the list stays after it", async () => {
    const { host, richText } = setUp(`<ul><li>ab<ul><li>c</li></ul></li></ul>`);
    caretIn(richText, "li", 1);
    key(richText, "Enter");
    await settled();
    expect(outline()).toBe(`<ul><li>a</li><li>b<ul><li>c</li></ul></li></ul>`);
    expectInStep(host);
  });

  it("Backspace takes an item with a list out as a paragraph, with its list after it", async () => {
    const { host, richText } = setUp(`<ul class="x"><li>a</li><li>b<ol><li>c</li></ol></li><li>d</li></ul>`);
    caretIn(richText, "li", 0, 1);
    key(richText, "Backspace");
    await settled();
    expect(outline()).toBe(`<ul class="x"><li>a</li></ul><p>b</p><ol><li>c</li></ol><ul class="x"><li>d</li></ul>`);
    expectInStep(host);
  });

  it("Delete joins the next item with its list, and does nothing before the item's own list", async () => {
    const { host, richText } = setUp(`<ul><li>a</li><li>b<ul><li>c</li></ul></li></ul>`);
    caretIn(richText, "li", 1);
    key(richText, "Delete");
    type(richText, "!");
    richText.flush();
    await settled();
    expect(outline()).toBe(`<ul><li>a!b<ul><li>c</li></ul></li></ul>`);
    expectInStep(host);
    caretIn(richText, "li", 3);
    expect(key(richText, "Delete").defaultPrevented).toBe(true);
    expect(outline()).toBe(`<ul><li>a!b<ul><li>c</li></ul></li></ul>`);
  });

  it("only the item's own text is editable, and the page has nothing more in it after", async () => {
    const { host, richText } = setUp(`<ul><li>One <b>two</b><ul><li>c</li></ul></li></ul>`);
    caretIn(richText, "li", 1);
    expect(richText.activeElement!.textContent).toBe("One two");
    expect(document.querySelector("ul ul")!.closest("[contenteditable=true]")).toBeNull();
    type(richText, "!");
    richText.exit();
    await settled();
    expect(document.querySelector("li")!.innerHTML).not.toContain("anglesite-text");
    expect(saved(host.model)).toEqual(["li:O!ne two", "li:c"]);
    expect(host.sent.map((e) => e.op.kind)).toEqual(["editText"]);
  });

  it.each([
    ["a comment before the item", (blocks: BlockNode[]) => { blocks[2]!.commentBefore = true; }],
    ["a live value in the item before it", (blocks: BlockNode[]) => { blocks[1]!.textLocked = true; }],
  ])("Tab changes nothing with %s", async (_, change) => {
    const { host, engine, richText } = setUp(LIST);
    change(["n1", "n2", "n3"].map((id) => engine.modelSync.getBlock(id)!));
    caretIn(richText, "li", 0, 1);
    expect(key(richText, "Tab").defaultPrevented).toBe(true);
    await settled();
    expect(outline()).toBe(LIST);
    expect(host.sent).toEqual([]);
  });
});

describe("paste (#2831)", () => {
  function pasting(html: string) {
    const page = setUp(html);
    const lost: string[] = [];
    const handler = new PasteHandler(page.richText, page.typing, (kinds) => lost.push(...kinds));
    cleanUp.push(() => handler.dispose());
    const paste = (source: string, text = "", files: { type: string }[] = []) => {
      const event = Object.assign(new Event("paste", { bubbles: true, cancelable: true }), {
        clipboardData: { files, getData: (type: string) => (type === "text/html" ? source : text) },
      });
      page.richText.activeElement!.dispatchEvent(event);
      return event;
    };
    return { ...page, handler, paste, lost };
  }

  it("one paragraph goes in the text at the caret, over the selection, as one step", async () => {
    const { host, richText, paste } = pasting(`<p>One two</p>`);
    caretIn(richText, "p", 3);
    document.getSelection()!.extend(document.querySelector("p")!.firstChild!, 7);
    expect(paste(`<p style="color:red">, <b>big</b></p>`).defaultPrevented).toBe(true);
    type(richText, "!");
    richText.exit();
    await settled();
    expect(outline()).toBe(`<p>One, <strong>big</strong>!</p>`);
    expect(host.sent.map((e) => e.op.kind)).toEqual(["editText", "editText"]);
    expectInStep(host);
  });

  it("code keeps its lines and their spaces in a list item", async () => {
    const { host, richText, paste } = pasting(`<ul><li>One</li></ul>`);
    caretIn(richText, "li", 3);
    paste(`<p>two</p><pre><code>a\n  b</code></pre>`);
    richText.exit();
    await settled();
    expect(document.querySelectorAll("li")[1]!.innerHTML).toBe("<code>a</code><br><code>&nbsp;&nbsp;b</code>");
    expect(saved(host.model)).toEqual(["li:Onetwo", "li:a\n\u00a0\u00a0b"]);
  });

  it("several blocks split the text: the first goes on in it, and the rest of it goes on in the last", async () => {
    const { host, richText, paste } = pasting(`<section><p id="i" class="lead" data-astro-cid-a="">Before after</p></section>`);
    caretIn(richText, "p", 7);
    paste(`<p>A</p><h2>B</h2><ul><li>c</li></ul><p>D </p>`);
    type(richText, "!");
    richText.flush();
    await settled();
    expect(document.querySelector("h2")!.hasAttribute("data-astro-cid-a")).toBe(true); // the page's styles reach it
    expect(outline().replaceAll(' data-astro-cid-a=""', "")).toBe(
      `<section><p id="i" class="lead">Before A</p><h2>B</h2><ul><li>c</li></ul><p>D!after</p></section>`);
    expect(host.sent.map((e) => e.op.kind)).toEqual(["replaceBlocks", "editText"]);
    expectInStep(host);
  });

  it("takes the place of an empty paragraph, and a line gets a paragraph after it", async () => {
    const { host, richText, paste } = pasting(`<p>x</p><p></p>`);
    caretIn(richText, "p", 0, 1);
    paste(`<h2>B</h2><blockquote>q</blockquote><hr>`);
    type(richText, "z");
    richText.flush();
    await settled();
    expect(outline()).toBe(`<p>x</p><h2>B</h2><blockquote><p>q</p></blockquote><hr><p>z</p>`);
    expectInStep(host);
  });

  it("keeps the text after the caret out of a pasted heading", async () => {
    const { host, richText, paste } = pasting(`<p class="lead">ab</p>`);
    caretIn(richText, "p", 1);
    paste(`<p>1</p><h2>2</h2>`);
    await settled();
    expect(outline()).toBe(`<p class="lead">a1</p><h2>2</h2><p class="lead">b</p>`);
    const op = host.sent[0]!.op;
    expect(op.kind === "replaceBlocks" && op.inserted.map((b) => b.attrsFrom)).toEqual(["n1", undefined, "n1"]);
    expect(document.getSelection()!.anchorNode!.textContent).toBe("b");
    expectInStep(host);
  });

  it("keeps the block of the text, with all that it has, when the paste goes before it", async () => {
    const { host, richText, paste } = pasting(`<p id="i" class="lead">a</p><h3 id="j">b</h3>`);
    caretIn(richText, "p", 0);
    paste(`<h2>1</h2><p>2</p>`);
    await settled();
    caretIn(richText, "h3", 0);
    paste(`<ul><li>3</li></ul><p>4</p>`);
    await settled();
    expect(outline()).toBe(`<h2>1</h2><p id="i" class="lead">2a</p><ul><li>3</li></ul><p>4</p><h3 id="j">b</h3>`);
    expectInStep(host);
  });

  it("keeps a space at the ends of words that go in a text", async () => {
    const { host, richText, paste } = pasting(`<p>ab</p>`);
    caretIn(richText, "p", 1);
    paste(`<span>&nbsp;one&nbsp;</span>`, " one ");
    caretIn(richText, "p", 0);
    paste("", " ");
    paste("", " \n");
    caretIn(richText, "p", 6);
    paste("", "two ");
    await settled();
    expect(saved(host.model)).toEqual(["p:a one two b"]);
    caretIn(richText, "p", 11);
    paste("", "\u00a0");
    type(richText, "c");
    richText.flush();
    paste("", " ");
    paste("", "d");
    await settled();
    expect(saved(host.model)[0]!).toBe("p:a one two b c d");
  });

  it("lets the line wrap at a space that was typed just before the paste", async () => {
    const { host, richText, paste } = pasting(`<p>a and\u00a0</p><p><em>b\u00a0</em></p>`);
    caretIn(richText, "p", 6);
    paste("", "world");
    richText.flush();
    await settled();
    caretIn(richText, "p", 2, 1);
    paste(`<p>1</p><p>2</p>`);
    await settled();
    expect(saved(host.model)).toEqual(["p:a and world", "p:b 1", "p:2"]);
  });

  it("makes items in a list, and the item's own list stays after its text", async () => {
    const { host, richText, paste } = pasting(`<ul><li>ab<ol><li>x</li></ol></li><li>c</li></ul>`);
    caretIn(richText, "li", 1);
    paste(`<p>1</p><ul><li>2<ul><li>3</li></ul></li><li>4</li></ul>`);
    await settled();
    expect(outline()).toBe(`<ul><li>a1</li><li>2<ul><li>3</li></ul></li><li>4b<ol><li>x</li></ol></li><li>c</li></ul>`);
    expectInStep(host);
    paste(`<li>5<ul><li>6</li></ul></li>`);
    await settled();
    expect(outline()).toBe(
      `<ul><li>a1</li><li>2<ul><li>3</li></ul></li><li>45<ul><li>6b<ol><li>x</li></ol></li></ul></li><li>c</li></ul>`);
    expectInStep(host);
  });

  it("is lines in a text that has no place for a block beside it", async () => {
    const { host, richText, paste } = pasting(`<figure><figcaption>a</figcaption></figure>`);
    caretIn(richText, "figcaption", 1);
    paste(`<h2>1</h2><ul><li>2</li></ul>`);
    await settled();
    expect(document.querySelector("figcaption")!.innerHTML).toBe("a1<br>2");
    expect(saved(host.model)).toEqual(["figcaption:a1\n2"]);
  });

  it("uses the plain text when there is nothing else, and for Paste and Match Style", async () => {
    const { host, richText, paste, handler } = pasting(`<p></p>`);
    caretIn(richText, "p", 0);
    paste("", "One\nTwo");
    handler.pasteText("!\n\n<b>");
    await settled();
    expect(outline()).toBe(`<p>One</p><p>Two!</p><p>&lt;b&gt;</p>`);
    expectInStep(host);
  });

  it("says what it leaves out, and leaves other pastes alone", async () => {
    const { host, richText, paste, lost } = pasting(`<p>a</p>`);
    caretIn(richText, "p", 1);
    paste("", "", [{ type: "image/png" }]);
    paste(`<p>b<img src="x"></p>`);
    expect(lost).toEqual(["pictures", "pictures"]);
    const outside = new Event("paste", { bubbles: true, cancelable: true });
    document.body.dispatchEvent(outside);
    expect(outside.defaultPrevented).toBe(false);
    await settled();
    expect(outline()).toBe("<p>ab</p>");
    expectInStep(host);
  });
});

describe("a block from the app's menus (#2831)", () => {
  const text = (componentName: string, children?: BlockSpec[]): BlockSpec => ({
    kind: children ? "element" : "text", componentName, props: {}, slots: {}, sourceSpan: [0, 0], ...(children ? { children } : {}),
  });
  const table = text("table", [text("thead", [text("tr", [text("th")])]), text("tbody", [text("tr", [text("td")])])]);

  it("goes where the caret is, and after a list or a table that the caret is in", async () => {
    const { host, engine, richText, typing } = setUp(`<ul><li>One<ul><li>Two</li></ul></li></ul><p>Three</p>`);
    caretIn(richText, "p", 5);
    expect(typing.insert(table)).toBe(true);
    await settled();
    expect(outline()).toBe(
      `<ul><li>One<ul><li>Two</li></ul></li></ul><p>Three</p><table><thead><tr><th></th></tr></thead><tbody><tr><td></td></tr></tbody></table>`);
    expect(richText.activeElement).toBe(document.querySelector("th"));
    expect(engine.modelSync.current.blocks[engine.selection.current!]?.componentName).toBe("th");

    caretIn(richText, "ul ul li", 3);
    type(richText, "!");
    expect(typing.insert(text("h2"))).toBe(true);
    await settled();
    expect(outline()).toContain(`<ul><li>One<ul><li>Two!</li></ul></li></ul><h2></h2><p>Three</p>`);
    expect(engine.modelSync.current).toEqual(host.model);

    caretIn(richText, "td", 0);
    expect(typing.insert(text("blockquote", [text("p")]))).toBe(true);
    await settled();
    expect(outline()).toMatch(/<\/table><blockquote><p><\/p><\/blockquote>$/);
  });

  it("a component with text in it goes after the owner's text, and only a reload can show it", async () => {
    const { host, richText, typing } = setUp(`<p>One</p>`);
    caretIn(richText, "p", 3);
    typing.insert({ ...text("Callout", [text("p")]), kind: "astro", manifestName: "Callout" });
    await settled();
    expect(outline()).toBe(`<p>One</p>`);
    const op = host.sent[0]!.op;
    expect(showsInPlace(op)).toBe(false);
    expect(saved(host.model)).toEqual(["p:One", "p:"]);
  });

  it("takes the place of an empty paragraph, and goes after words, which stay what they are", async () => {
    const { host, richText, typing } = setUp(`<p>One</p>`);
    caretIn(richText, "p", 1);
    typing.insert(text("h2"));
    await settled();
    expect(outline()).toBe(`<p>One</p><h2></h2>`);
    expect(richText.activeElement).toBe(document.querySelector("h2"));
    typing.insert(text("ul", [text("li")]));
    await settled();
    expect(outline()).toBe(`<p>One</p><ul><li></li></ul>`);
    expect(richText.activeElement).toBe(document.querySelector("li"));
    expect(saved(host.model)).toEqual(["p:One", "li:"]);
  });

  it("goes after a component that holds list items, and in the same named slot", async () => {
    const { host, richText, typing } = setUp(`<x-steps><li>One</li><li>Two</li></x-steps><p slot="aside">Three</p>`);
    caretIn(richText, "li", 1);
    typing.insert(text("h2"));
    await settled();
    expect(outline()).toBe(`<x-steps><li>One</li><li>Two</li></x-steps><h2></h2><p slot="aside">Three</p>`);
    caretIn(richText, "p", 1);
    typing.insert(text("h2"));
    await settled();
    const op = host.sent.at(-1)!.op;
    expect(op.kind === "replaceBlocks" && op.inserted[1]!.props).toEqual({ slot: "aside" });
  });

  it("saves what was typed before the host adds the block itself", async () => {
    const { host, richText, typing } = setUp(`<x-value><p>One</p></x-value>`);
    caretIn(richText, "p", 3);
    type(richText, "!");
    expect(await typing.insertOrSave(text("h2"))).toBe(false);
    expect(saved(host.model)).toEqual(["p:One!"]);
    expect(host.sent.map((e) => e.op.kind)).toEqual(["editText"]);
  });

  it("changes nothing with no caret in a text", () => {
    const { host, typing } = setUp(`<p>One</p>`);
    expect(typing.insert(text("h2"))).toBe(false);
    expect(host.sent).toEqual([]);
  });
});

describe("the elements of the Insert menu (#2831)", () => {
  const element = (componentName: string, props: Record<string, string> = {}, ...children: BlockSpec[]): BlockSpec =>
    ({ kind: "element", componentName, props, slots: {}, sourceSpan: [0, 0], ...(children.length > 0 ? { children } : {}) });
  const words = (componentName: string, text = "", props: Record<string, string> = {}): BlockSpec =>
    ({ kind: "text", componentName, props, slots: {}, sourceSpan: [0, 0], ...(text ? { richText: [{ kind: "text", text }] } : {}) });
  const details = element("details", {}, words("summary", "Details"), words("p"));
  const progress = element("p", {}, words("label", "Progress", { for: "ang-1" }), element("progress", { id: "ang-1", value: "50", max: "100" }));

  it.each(["", "One"])("the words that a block comes with are selected, after %j", async (before) => {
    const { host, richText, typing } = setUp(`<p id="top">${before}</p>`);
    caretIn(richText, "p", before.length);
    typing.insert(details);
    expect(document.getSelection()!.toString()).toBe("Details");
    expect(richText.activeElement).toBe(document.querySelector("summary"));
    await settled();
    expect(saved(host.model)).toEqual([...(before ? ["p:One"] : []), "summary:Details", "p:"]);
    expectInStep(host);
  });

  it("a bar shows at once, with its attributes and its label", async () => {
    const { host, richText, typing } = setUp(`<p>One</p>`);
    caretIn(richText, "p", 3);
    typing.insert(progress);
    expect(showsInPlace(host.sent.at(-1)!.op)).toBe(true);
    expect(outline()).toContain(`<p><label for="ang-1">Progress</label><progress id="ang-1" value="50" max="100"></progress></p>`);
    expect(document.getSelection()!.toString()).toBe("Progress");
    await settled();
    // The next block doesn't go into the paragraph that holds the bar.
    typing.insert(words("h2"));
    await settled();
    expect(document.body.lastElementChild!.localName).toBe("h2");
    expectInStep(host);
  });

  it("the picture of a new figure is selected, for its file", async () => {
    const { host, engine, richText, typing } = setUp(`<p>One</p>`);
    caretIn(richText, "p", 3);
    typing.insert(element("figure", {}, element("img"), words("figcaption")));
    await settled();
    expect(host.model.blocks[engine.selection.current!]?.componentName).toBe("img");
  });

  it.each(["article", "section", "aside", "details", "footer"])("Return in an empty last paragraph goes on after the %s", async (tag) => {
    const { host, richText } = setUp(`<${tag}><h2>Head</h2><p>One</p></${tag}><p>Two</p>`);
    caretIn(richText, "p", 3);
    key(richText, "Enter");
    key(richText, "Enter");
    type(richText, "New");
    richText.exit();
    await settled();
    expect(outline()).toBe(`<${tag}><h2>Head</h2><p>One</p></${tag}><p>New</p><p>Two</p>`);
    expectInStep(host);
  });

  it("a section stays when its only paragraph is empty, and Backspace takes nothing out of it", async () => {
    const { host, richText } = setUp(`<p>Before</p><section><p></p></section>`);
    caretIn(richText, "section p", 0);
    key(richText, "Backspace");
    expect(document.querySelectorAll("section > p")).toHaveLength(1);
    key(richText, "Enter");
    expect(document.querySelectorAll("section > p")).toHaveLength(2);
    await settled();
    expectInStep(host);
  });

  it.each(["section", "hgroup"])("Return after the title of a new %s goes to its empty paragraph", async (tag) => {
    const { host, richText, typing } = setUp(`<p>One</p>`);
    caretIn(richText, "p", 3);
    typing.insert(element(tag, {}, words("h2"), words("p")));
    type(richText, "Title");
    key(richText, "Enter");
    type(richText, "Text");
    richText.exit();
    await settled();
    expect(outline()).toBe(`<p>One</p><${tag}><h2>Title</h2><p>Text</p></${tag}>`);
    expectInStep(host);
  });

  it("a heading group gets only headings and paragraphs, so another block goes after it", async () => {
    const { host, richText, typing } = setUp(`<hgroup><h2>Head</h2><p></p></hgroup>`);
    caretIn(richText, "p", 0);
    typing.insert(element("ul", {}, words("li")));
    await settled();
    expect(outline()).toBe(`<hgroup><h2>Head</h2><p></p></hgroup><ul><li></li></ul>`);
    expectInStep(host);
  });
});

describe("The text types in the Format menu (#2831)", () => {
  it.each([
    ["h2", `<h2 class="x" id="a">One <em>two</em></h2>`],
    ["h4", `<h4 class="x" id="a">One <em>two</em></h4>`],
    ["ul", `<ul id="a"><li>One <em>two</em></li></ul>`],
    ["blockquote", `<blockquote id="a"><p>One <em>two</em></p></blockquote>`],
    ["address", `<address class="x" id="a">One <em>two</em></address>`],
    ["dl", `<dl id="a"><dt>One <em>two</em></dt><dd><br></dd></dl>`],
    ["pre", `<pre id="a"><code>One two</code></pre>`],
  ])("makes a %s, and keeps what still fits", async (tag, html) => {
    const { host, engine, richText, typing } = setUp(`<p id="a" class="x">One <em>two</em></p><p>End</p>`);
    engine.selection.select(document.querySelector("p")!.getAttribute(BLOCK_ID_ATTR)!);
    expect(typing.turnInto(tag)).toBe(true);
    expect(document.body.innerHTML.replace(/ (data-|content|tab|aria)[a-z-]*="[^"]*"/g, "")).toBe(`${html}<p>End</p>`);
    expect(richText.activeElement?.textContent).toBe("One two");
    await settled();
    expect(host.sent).toHaveLength(1);
    const op = host.sent[0]!.op;
    const made = op.kind === "replaceBlocks" ? op.inserted[0]! : undefined;
    const keepsAll = tag.startsWith("h") || tag === "address";
    expect(keepsAll ? made?.attrsFrom : made?.props).toEqual(keepsAll ? "n1" : { id: "a" });
    if (tag !== "h4") expectInStep(host); // the helper doesn't know an h4
  });

  it("saves what was typed as an Undo step of its own first", async () => {
    const { host, engine, richText, typing } = setUp(`<p>One</p>`);
    caretIn(richText, "p", 1);
    engine.selection.select(richText.activeBlockId);
    type(richText, " more");
    typing.turnInto("h2");
    await settled();
    expect(host.sent.map((e) => e.op.kind)).toEqual(["editText", "replaceBlocks"]);
  });

  it("takes a paragraph out of its quote, and doesn't put a quote in a quote", async () => {
    const { host, typing } = setUp(`<blockquote><p>a</p><p>b</p></blockquote>`);
    const id = document.querySelectorAll("p")[1]!.getAttribute(BLOCK_ID_ATTR)!;
    expect(typing.turnInto("blockquote", id)).toBe(false);
    expect(typing.turnInto("p", id)).toBe(true);
    expect(document.querySelector("blockquote")!.textContent).toBe("a");
    await settled();
    expectInStep(host);
  });

  it.each([
    ["p", `<p>a<br>&nbsp;&nbsp;b</p>`],
    ["h2", `<h2>a<br>&nbsp;&nbsp;b</h2>`],
    ["ul", `<ul><li>a<br>&nbsp;&nbsp;b</li></ul>`],
  ])("makes a %s of code, with its lines", async (tag, html) => {
    const { host, richText, typing } = setUp(`<pre class="x"><code>a\n  b\n</code></pre>`);
    expect(typing.turnInto(tag, "n1")).toBe(true);
    expect(document.body.innerHTML.replace(/ (data-|content|tab|aria)[a-z-]*="[^"]*"/g, "")).toBe(html);
    const made = tag === "ul" ? "li" : tag;
    expect(richText.activeElement?.localName).toBe(made);
    await settled();
    expect(saved(host.model)).toEqual([`${made}:a\n\u00a0\u00a0b`]);
  });

  it.each([
    ["  a\n    b", "p:a\n\u00a0\u00a0b", "pre:a\n  b"],
    ["a    = 1\nbb   = 2", "p:a\u00a0\u00a0\u00a0 = 1\nbb\u00a0\u00a0 = 2", "pre:a    = 1\nbb   = 2"],
    ["\tif x\n\t\ty\n\n\tz", "p:if x\n\u00a0\u00a0y\n\nz", "pre:if x\n  y\n\nz"],
    ["    a\n  b", "p:a\nb", "pre:a\nb"],
  ])("keeps the spaces of code that becomes text, and then code again: %j", async (code, asText, again) => {
    const { host, typing } = setUp(`<pre><code>${code}</code></pre>`);
    expect(typing.turnInto("p", "n1")).toBe(true);
    await settled();
    expect(saved(host.model)).toEqual([asText]);
    expect(blockRuns(document.querySelector("p")!).map((run) => run.text).join("")).toBe(asText.slice(2)); // the page has the same
    expect(typing.turnInto("pre")).toBe(true);
    await settled();
    expect(saved(host.model)).toEqual([again]);
  });

  it("leaves code with a link in it alone", async () => {
    const { host, typing } = setUp(`<pre><code>a <a href="/x">b</a></code></pre>`);
    expect(typing.turnInto("p", "n1")).toBe(false);
    await settled();
    expect(host.sent).toEqual([]);
  });

  it("makes the other kind of list of the list that the item is in, with its lists", async () => {
    const { host, richText, typing } = setUp(`<ul class="x" id="l"><li>a</li><li>b<ul><li>c</li></ul></li></ul>`);
    const item = caretIn(richText, "li", 1, 1);
    expect(typing.turnInto("ol", item.getAttribute(BLOCK_ID_ATTR))).toBe(true);
    expect(outline()).toBe(`<ol class="x" id="l"><li>a</li><li>b<ul><li>c</li></ul></li></ol>`);
    type(richText, "!");
    expect(ownText(item)).toBe("b!");
    richText.exit();
    await settled();
    expect(host.sent[0]!.op.kind).toBe("replaceBlocks");
    expectInStep(host);
    expect(typing.turnInto("ul", document.querySelector("ul li")!.getAttribute(BLOCK_ID_ATTR))).toBe(true);
  });

  it("changes only the inner list for an item of that", async () => {
    const { host, typing } = setUp(`<ul><li>a<ul><li>b</li></ul></li></ul>`);
    expect(typing.turnInto("ol", document.querySelector("ul ul li")!.getAttribute(BLOCK_ID_ATTR))).toBe(true);
    expect(outline()).toBe(`<ul><li>a<ol><li>b</li></ol></li></ul>`);
    await settled();
    expectInStep(host);
  });

  it("takes the numbering off a list that gets bullets", async () => {
    const { host, typing } = setUp(`<ol start="3" class="x"><li>a</li></ol>`);
    expect(typing.turnInto("ul", "n2")).toBe(true);
    expect(outline()).toBe(`<ul class="x"><li>a</li></ul>`);
    await settled();
    const op = host.sent[0]!.op;
    expect(op.kind === "replaceBlocks" && op.inserted[0]).toMatchObject({ componentName: "ul", props: { class: "x" } });
    expect(op.kind === "replaceBlocks" && op.inserted[0]!.attrsFrom).toBeUndefined();
    expectInStep(host);
  });

  const TERMS = `<dl class="x" id="l"><dt>A</dt><dd>a</dd><dt>B</dt><dd>b1</dd><dd>b2</dd><dt>C</dt><dd>c</dd></dl>`;
  it.each([
    ["dt", 0, ["p:A", "p:a", "dt:B", "dd:b1", "dd:b2", "dt:C", "dd:c"], 1],
    ["dd", 2, ["dt:A", "dd:a", "p:B", "p:b1", "p:b2", "dt:C", "dd:c"], 2],
    ["dt", 2, ["dt:A", "dd:a", "dt:B", "dd:b1", "dd:b2", "p:C", "p:c"], 1],
  ])("takes a %s out of its list with its group (%i)", async (selector, index, texts, lists) => {
    const { host, richText, typing } = setUp(TERMS);
    const el = caretIn(richText, selector, document.querySelectorAll(selector)[index]!.textContent!.length, index);
    const was = el.textContent;
    expect(typing.turnInto("p", el.getAttribute(BLOCK_ID_ATTR))).toBe(true);
    expect(shown()).toEqual(texts);
    expect(document.querySelectorAll("dl")).toHaveLength(lists);
    expect(document.querySelectorAll("dl.x")).toHaveLength(lists);
    expect(document.querySelectorAll("#l")).toHaveLength(1);
    type(richText, "!");
    expect(richText.activeElement?.textContent).toBe(`${was}!`);
    richText.exit();
    await settled();
    expect(saved(host.model)).toEqual(shown());
    expectInStep(host);
  });

  it("drops an empty description with the last term of a list", async () => {
    const { host, typing } = setUp(`<p>x</p><dl><dt>A</dt><dd></dd></dl>`);
    expect(typing.turnInto("p", document.querySelector("dt")!.getAttribute(BLOCK_ID_ATTR))).toBe(true);
    expect(outline()).toBe(`<p>x</p><p>A</p>`);
    await settled();
    expectInStep(host);
  });

  it("does nothing else with a term, and leaves one that isn't directly in the list alone", async () => {
    const { host, typing } = setUp(`<dl><dt>A</dt><dd>a</dd></dl><dl><div><dt>B</dt><dd>b</dd></div></dl>`);
    const [first, second] = Array.from(document.querySelectorAll("dt"), (el) => el.getAttribute(BLOCK_ID_ATTR));
    expect(typing.turnInto("ul", first)).toBe(false);
    expect(typing.turnInto("p", second)).toBe(false);
    await settled();
    expect(host.sent).toEqual([]);
  });

  it("ends a description list with Return in an empty last term", async () => {
    const { host, richText } = setUp(`<dl><dt>A</dt><dd>a</dd></dl>`);
    caretIn(richText, "dd", 1);
    key(richText, "Enter");
    expect(shown()).toEqual(["dt:A", "dd:a", "dt:"]);
    key(richText, "Enter");
    expect(shown()).toEqual(["dt:A", "dd:a", "p:"]);
    type(richText, "x");
    richText.exit();
    await settled();
    expect(saved(host.model)).toEqual(["dt:A", "dd:a", "p:x"]);
    expectInStep(host);
  });

  it("takes a list item out of its list, and does nothing else with it", async () => {
    const { host, typing } = setUp(`<ul><li>a</li><li>b</li></ul>`);
    const id = document.querySelectorAll("li")[1]!.getAttribute(BLOCK_ID_ATTR)!;
    expect(typing.turnInto("h2", id)).toBe(false);
    expect(typing.turnInto("p", id)).toBe(true);
    expect(shown()).toEqual(["li:a", "p:b"]);
    await settled();
    expectInStep(host);
  });

  it("leaves a picture, and a page with nothing selected, alone", async () => {
    const { host, engine, typing } = setUp(`<img><p>a</p>`);
    expect(typing.turnInto("h2")).toBe(false);
    engine.selection.select(document.querySelector("img")!.getAttribute(BLOCK_ID_ATTR));
    expect(typing.turnInto("h2")).toBe(false);
    await settled();
    expect(host.sent).toEqual([]);
  });
});

describe("Backspace and Delete (#2831)", () => {
  it.each([["Backspace", 1, 0], ["Delete", 0, 3]])("%s joins two blocks, with the caret between their texts", async (name, index, offset) => {
    const { host, engine, richText } = setUp(`<h2>One</h2><p><em>two</em> three</p><p>End</p>`);
    caretIn(richText, "h2, p", offset, index);
    expect(key(richText, name).defaultPrevented).toBe(true);
    type(richText, "-");
    richText.exit();
    await settled();
    expect(saved(host.model)).toEqual(["h2:One-two three", "p:End"]);
    expect(document.querySelector("h2 em")?.textContent).toBe("two");
    expectInStep(host);
    expect(engine.selection.current).toBe(document.querySelector("h2")!.getAttribute(BLOCK_ID_ATTR));
  });

  it("an empty paragraph goes away, and the other block stays what it is", async () => {
    const { host, richText } = setUp(`<p>One</p><p></p><h2>Two</h2>`);
    caretIn(richText, "p", 0, 1);
    key(richText, "Delete");
    expect(shown()).toEqual(["p:One", "h2:Two"]);
    expect(richText.activeElement?.tagName).toBe("H2");
    await settled();
    expectInStep(host);
    key(richText, "Enter");
    caretIn(richText, "h2", 0, 0);
    key(richText, "Delete");
    await settled();
    expect(shown()).toEqual(["p:One", "h2:Two"]);
    expectInStep(host);
  });

  it("lets the line wrap at the space between two joined texts", async () => {
    const { host, richText } = setUp(`<p>one <strong>and\u00a0</strong></p><p>two</p>`);
    caretIn(richText, "p", 0, 1);
    key(richText, "Backspace");
    await settled();
    expect(host.model.blocks[host.model.rootIds[0]!]!.richText!.map((run) => run.text).join("")).toBe("one and two");
  });

  it("makes a heading a paragraph first, and joins it the next time", async () => {
    const { host, richText } = setUp(`<p>One</p><h2 class="big">two</h2>`);
    caretIn(richText, "h2", 0);
    key(richText, "Backspace");
    expect(shown()).toEqual(["p:One", "p:two"]);
    key(richText, "Backspace");
    expect(shown()).toEqual(["p:Onetwo"]);
    await settled();
    expectInStep(host);
  });

  it.each([
    [0, `<p>a</p><ul class="x"><li>b</li><li>c</li></ul>`],
    [1, `<ul class="x"><li>a</li></ul><p>b</p><ul class="x"><li>c</li></ul>`],
    [2, `<ul class="x"><li>a</li><li>b</li></ul><p>c</p>`],
  ])("takes list item %i out of its list", async (index, html) => {
    const { host, engine, richText } = setUp(`<ul id="l" class="x"><li>a</li><li>b</li><li>c</li></ul><p>End</p>`);
    caretIn(richText, "li", 0, index);
    expect(key(richText, "Backspace").defaultPrevented).toBe(true);
    expect(document.body.innerHTML.replace(/ (id|data-|content|tab|aria)[a-z-]*="[^"]*"/g, "")).toBe(`${html}<p>End</p>`);
    expect(document.querySelectorAll("#l")).toHaveLength(1);
    type(richText, "-");
    richText.exit();
    await settled();
    expect(saved(host.model)).toEqual(["a", "b", "c"].map((t, i) => (i === index ? `p:-${t}` : `li:${t}`)).concat("p:End"));
    expectInStep(host);
    expect(engine.modelSync.current).toEqual(host.model);
  });

  it("takes the first paragraph out of a quote, byte for byte, and leaves the others in it", async () => {
    const { host, richText } = setUp(`<blockquote><p class="x">One</p><h2>Two</h2></blockquote>`);
    caretIn(richText, "p", 0);
    key(richText, "Backspace");
    expect(document.querySelector("blockquote")!.textContent).toBe("Two");
    expect(document.body.firstElementChild).toBe(richText.activeElement);
    await settled();
    expectInStep(host);
    const op = host.sent[0]!.op;
    expect(op.kind === "replaceBlocks" && op.inserted.map((b) => [b.componentName, b.existing, b.children?.[0]?.existing])).toEqual([
      ["p", true, undefined], ["blockquote", undefined, true],
    ]);
  });

  it("takes an item of a list in a list out of that list first", async () => {
    const { host, richText } = setUp(`<ul><li><img><ul><li>a</li></ul></li></ul>`);
    caretIn(richText, "li li", 0);
    expect(key(richText, "Backspace").defaultPrevented).toBe(true);
    await settled();
    expect(outline()).toBe("<ul><li><img></li><li>a</li></ul>");
    key(richText, "Backspace");
    await settled();
    expect(outline()).toBe("<ul><li><img></li></ul><p>a</p>");
    expect(saved(host.model)).toEqual(["p:a"]);
  });

  it("an empty paragraph after a picture goes away and selects the picture", async () => {
    const { host, engine, richText } = setUp(`<img src="cat.jpg"><p></p>`);
    caretIn(richText, "p", 0);
    key(richText, "Backspace");
    await settled();
    expect(host.model.rootIds).toEqual(["n1"]);
    expect(document.querySelector("p")).toBeNull();
    expect(engine.selection.current).toBe("n1");
    expect(richText.activeBlockId).toBeNull();
  });

  it("saves the typing of the block that stays", async () => {
    const { host, richText } = setUp(`<p></p><p>Two</p>`);
    caretIn(richText, "p", 0, 1);
    type(richText, "New ");
    document.getSelection()!.collapse(richText.activeElement!, 0);
    key(richText, "Backspace");
    await settled();
    expect(saved(host.model)).toEqual(["p:New Two"]);
    expectInStep(host);
  });

  it("leaves the key to the browser away from the edge, and next to a picture", async () => {
    const { host, richText } = setUp(`<img src="cat.jpg"><p>One</p><section><p>Two</p></section>`);
    caretIn(richText, "p", 1);
    expect(key(richText, "Backspace").defaultPrevented).toBe(false);
    caretIn(richText, "p", 0);
    expect(key(richText, "Backspace").defaultPrevented).toBe(false);
    caretIn(richText, "p", 0, 1); // the first in its section
    expect(key(richText, "Backspace").defaultPrevented).toBe(false);
    await settled();
    expect(host.sent).toEqual([]);
  });
});

it("a refused change loads the page again and sends nothing that was typed after it", async () => {
  const { host, engine, richText } = setUp(`<p>Hello</p>`);
  const reload = vi.fn();
  cleanUp.push(__testables.wireTypingFailure(engine, richText, reload));
  host.refuseNext = true;
  caretIn(richText, "p", 2);
  key(richText, "Enter");
  type(richText, "x");
  richText.flush();
  key(richText, "Enter");
  await settled();
  expect(reload).toHaveBeenCalledOnce();
  expect(host.sent).toHaveLength(1);
  expect(richText.activeBlockId).toBeNull();
  expect(saved(engine.modelSync.current)).toEqual(["p:Hello"]);
  expect(document.body.textContent).toContain("the page was loaded again");
  expect(engine.selection.current).toBeNull();
  sessionStorage.clear();
});

it("loads the page again when the host has other blocks after a change, before the next edit can go wrong", async () => {
  const { host, engine, richText } = setUp(`<ul><li>a</li><li>b</li><li>c</li></ul>`);
  const reload = vi.fn();
  cleanUp.push(__testables.wireTypingFailure(engine, richText, reload));
  // A server from before `ownRuns` gives an item with a list in it as an element, not a text.
  const send = host.sendOp.bind(host);
  host.sendOp = async (envelope) => {
    const result = await send(envelope);
    if (result.status !== "applied") return result;
    const blocks = Object.fromEntries(Object.entries(result.model.blocks).map(([id, block]) =>
      [id, block.kind === "text" && block.slots.default ? { ...block, kind: "element" as const, textLocked: true } : block]));
    return { ...result, model: { ...result.model, blocks } };
  };
  caretIn(richText, "li", 0, 1);
  key(richText, "Tab");
  type(richText, "x");
  await settled();
  expect(reload).toHaveBeenCalledOnce();
  expect(richText.activeBlockId).toBeNull();
  expect(engine.selection.current).toBeNull();
  await settled();
  expect(host.sent).toHaveLength(1);
  sessionStorage.clear();
});

it("a long run of random typing keeps the page and the host the same", async () => {
  const { host, engine, richText } = setUp(
    `<h2>Title</h2><section><p>One two</p><p>Three</p></section><ul><li>a</li><li>b<ol><li>x</li><li>y</li></ol></li><li>c</li></ul>` +
    `<blockquote><p>q</p><p>r</p></blockquote><p>Four <em>five</em></p>`);
  let seed = 7;
  const random = (below: number): number => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return Math.floor((seed / 2147483648) * below);
  };
  for (let i = 0; i < 300; i++) {
    const els = document.querySelectorAll(TEXT);
    const index = random(els.length);
    const length = ownText(els[index]!).length;
    const offset = [0, length, random(length + 1)][random(3)]!;
    caretIn(richText, TEXT, offset, index);
    const action = random(7);
    if (action === 0) type(richText, String.fromCharCode(97 + random(26)));
    else if (action <= 2) key(richText, "Enter");
    else if (action <= 4) key(richText, action === 3 ? "Backspace" : "Delete");
    else key(richText, "Tab", { shiftKey: action === 5 });
    if (random(4) === 0) await settled();
  }
  richText.exit();
  await vi.waitFor(() => expect(engine.modelSync.current).toBe(engine.modelSync.confirmed));
  await settled();
  await settled();
  expectInStep(host);
  expect(host.sent.length).toBeGreaterThan(150);
});
