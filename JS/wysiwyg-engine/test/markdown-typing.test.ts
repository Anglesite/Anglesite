// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { BlockTyping } from "../src/block-typing.js";
import { WysiwygEngine } from "../src/engine.js";
import { BLOCK_ID_ATTR } from "../src/hit-test.js";
import { renameBlockIds } from "../src/host/block-stamping.js";
import { MarkdownTyping } from "../src/markdown-typing.js";
import { showsInPlace } from "../src/model-ops.js";
import { RichTextEditor, runsFromElement } from "../src/rich-text.js";
import type { BlockModel, BlockNode } from "../src/types.js";
import { NumberingHost } from "./numbering-host.js";

let host: NumberingHost;
let engine: WysiwygEngine;
let richText: RichTextEditor;
let typing: BlockTyping;
let markdown: MarkdownTyping;

function setUp(html: string): void {
  document.body.innerHTML = html;
  const blocks = Array.from(document.body.children).map((el, i): BlockNode => {
    el.setAttribute(BLOCK_ID_ATTR, `n${i + 1}`);
    return {
      id: `n${i + 1}`, kind: "text", componentName: el.tagName.toLowerCase(), props: {}, slots: {}, sourceSpan: [0, 0],
      richText: runsFromElement(el),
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
  richText = new RichTextEditor(engine);
  typing = new BlockTyping(engine, richText).listen();
  markdown = new MarkdownTyping(richText, typing);
}

/** Puts the caret at the start or the end of the last block. */
function edit(atEnd = false): void {
  const el = document.body.lastElementChild as HTMLElement;
  richText.enter(el.getAttribute(BLOCK_ID_ATTR)!);
  if (!el.firstChild) el.append(document.createTextNode(""));
  const text = (atEnd ? el.lastChild : el.firstChild)!;
  document.getSelection()!.collapse(text, atEnd ? text.textContent!.length : 0);
}

/** Types like a browser: a space at the end of a block is a non-breaking one, and the caret at the
 *  edge of a format types in it. */
function type(words: string): void {
  for (const data of words) {
    const el = richText.activeElement!;
    const init = { bubbles: true, cancelable: true, inputType: "insertText", data };
    if (!el.dispatchEvent(new InputEvent("beforeinput", init))) continue;
    const { startContainer, startOffset } = document.getSelection()!.getRangeAt(0);
    let text = startContainer as Text;
    let at = startOffset;
    if (startContainer.nodeType !== 3) {
      const before = startContainer.childNodes[startOffset - 1]?.lastChild;
      el.querySelector("br")?.remove();
      text = (before as Text | undefined) ?? startContainer.appendChild(document.createTextNode(""));
      at = text.data.length;
    }
    text.insertData(at, data === " " && at === text.data.length ? "\u00a0" : data);
    document.getSelection()!.collapse(text, at + 1);
    el.dispatchEvent(new InputEvent("input", init));
  }
}

const page = (): string => document.body.innerHTML.replace(/ (data-|content|tab|aria)[a-z-]*="[^"]*"/g, "");
const settled = () => new Promise((resolve) => setTimeout(resolve, 0));

beforeEach(() => setUp(`<p></p>`));
afterEach(() => {
  markdown.dispose();
  typing.dispose();
  richText.dispose();
});

describe("Markdown at the start of a paragraph (#2831)", () => {
  it.each([
    ["## ", "<h2>Hi</h2>"], ["### ", "<h3>Hi</h3>"], ["# ", "<h1>Hi</h1>"],
    ["- ", "<ul><li>Hi</li></ul>"], ["* ", "<ul><li>Hi</li></ul>"],
    ["1. ", "<ol><li>Hi</li></ol>"], ["> ", "<blockquote><p>Hi</p></blockquote>"],
  ])("%s", async (typed, html) => {
    edit();
    type(typed);
    type("Hi");
    richText.exit();
    await settled();
    expect(page()).toBe(html);
    // The typed characters are saved first, so that one Undo gives them back.
    expect(host.sent.map((e) => e.op.kind)).toEqual(["editText", "replaceBlocks", "editText"]);
    const first = host.sent[0]!.op;
    expect(first.kind === "editText" && first.runs).toEqual([{ kind: "text", text: typed.trim() }]);
  });

  it("takes over the text that is there", async () => {
    setUp(`<h1>Title</h1><p>One <em>two</em></p>`);
    edit();
    type("# ");
    await settled();
    expect(page()).toBe("<h1>Title</h1><h2>One <em>two</em></h2>"); // the page has its title
    expect(document.getSelection()!.anchorOffset).toBe(0);
  });

  it("--- makes a line and goes on in a new paragraph, with no reload", async () => {
    edit();
    type("---");
    type("Hi");
    richText.exit();
    await settled();
    expect(page()).toBe("<hr><p>Hi</p>");
    expect(host.sent.every((e) => showsInPlace(e.op))).toBe(true);
    expect(engine.modelSync.current).toEqual(host.model);
  });

  it.each([["a - ", "<p>a - "], ["-", "<p>-"], ["1.5 ", "<p>1.5 "], ["-- ", "<p>-- "], ["####### ", "<p>####### "]])(
    "%s stays text", (typed, html) => {
      edit();
      type(typed);
      expect(page().replaceAll("&nbsp;", " ")).toBe(`${html}</p>`);
    });

  it.each(["##", "-", "1.", ">"])("%s that was there when the edit started stays text", (mark) => {
    // After Undo, or on purpose: the owner wants the characters.
    setUp(`<p>${mark.replace(">", "&gt;")}</p>`);
    edit(true);
    type(" a");
    expect(document.body.children).toHaveLength(1);
    expect(document.body.firstElementChild!.tagName).toBe("P");
  });

  it("sees a page title that comes from the layout", () => {
    document.body.insertAdjacentHTML("afterbegin", "<header><h1>Shop</h1></header>");
    edit();
    type("# ");
    expect(document.querySelectorAll("h1, h2")).toHaveLength(2);
    expect(richText.activeElement!.tagName).toBe("H2");
  });

  it("stays out of a heading and a list", () => {
    setUp(`<h2></h2><li></li>`);
    edit();
    type("- ");
    expect(document.querySelector("ul")).toBeNull();
  });
});

describe("Markdown in text (#2831)", () => {
  it.each([
    ["so **very big** now", "so <strong>very big</strong> now"],
    ["an *odd* one", "an <em>odd</em> one"],
    ["run `npm i`.", "run <code>npm i</code>."],
    ["(*a*)", "(<em>a</em>)"],
  ])("%s", async (typed, html) => {
    edit();
    type(typed);
    richText.exit();
    await settled();
    expect(page().replaceAll("&nbsp;", " ")).toBe(`<p>${html}</p>`);
    expect(engine.modelSync.current.blocks.n1!.richText!.map((r) => r.text).join("").replaceAll("\u00a0", " ")).toBe(typed.replace(/[*`]/g, ""));
  });

  it("has a plain space after the format once there is text after it", () => {
    edit();
    type("*a* ");
    expect(page()).toBe("<p><em>a</em>&nbsp;</p>");
    type("b");
    expect(page()).toBe("<p><em>a</em> b</p>");
  });

  it.each(["2*3*4", "a ** b **", "a * b *", "snake `", "`**x**`"])("%s stays as it is", (typed) => {
    edit();
    type(typed);
    expect(document.querySelector("strong, em")).toBeNull();
  });

  it("saves the marks first, so that one Undo gives them back", async () => {
    edit();
    type("**a**");
    type(" b");
    richText.exit();
    await settled();
    // The host makes one Undo step of the saves that name the same text before them.
    const marks = [{ kind: "text", text: "**a**" }];
    const format = [{ kind: "strong", text: "a" }];
    expect(host.sent.map((e) => (e.op.kind === "editText" ? [e.op.previousRuns, e.op.runs] : null))).toEqual([
      [[], marks], [marks, format], [format, [...format, { kind: "text", text: " b" }]],
    ]);
  });

  it("types after the format with Option, a dead key, or an input method too", () => {
    edit();
    type("**b**");
    const el = richText.activeElement!;
    for (const key of ["Alt", "Dead", "CapsLock"]) el.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true }));
    const composed = { bubbles: true, inputType: "insertCompositionText", data: "é", isComposing: true };
    el.dispatchEvent(new InputEvent("beforeinput", composed));
    (el.querySelector("strong")!.firstChild as Text).appendData("é");
    el.dispatchEvent(new InputEvent("input", composed));
    el.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: "é" }));
    type("t");
    expect(page()).toBe("<p><strong>b</strong>ét</p>");
  });

  it("types in the format again when an arrow key goes back in it", () => {
    edit();
    type("*a*");
    richText.activeElement!.dispatchEvent(new KeyboardEvent("keydown", { key: "ArrowLeft", bubbles: true }));
    document.getSelection()!.collapse(document.querySelector("em")!.firstChild, 1);
    type("b");
    expect(page()).toBe("<p><em>ab</em></p>");
  });
});
