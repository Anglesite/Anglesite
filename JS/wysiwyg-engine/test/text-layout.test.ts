// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { WysiwygEngine } from "../src/engine.js";
import { BLOCK_ID_ATTR } from "../src/hit-test.js";
import { showsInPlace } from "../src/model-ops.js";
import { markFormulas } from "../src/formula.js";
import { RichTextEditor, runsFromElement } from "../src/rich-text.js";
import { TextLayout } from "../src/text-layout.js";
import type { TextLayoutState } from "../src/text-layout.js";
import type { BlockNode } from "../src/types.js";
import { NumberingHost, numbered } from "./numbering-host.js";

let cleanUp: (() => void)[] = [];
afterEach(() => {
  for (const clean of cleanUp.splice(0)) clean();
  document.head.innerHTML = "";
});

/** A page with `html`, whose top elements are its blocks, and a theme with `css`. */
function setUp(html: string, css = "") {
  document.head.innerHTML = `<style>${css}</style>`;
  document.body.innerHTML = html;
  const blocks: Record<string, BlockNode> = {};
  const rootIds = Array.from(document.body.children).map((el, i) => {
    const id = `n${i + 1}`;
    const props = Object.fromEntries(Array.from(el.attributes).map((a) => [a.name, a.value]));
    const kind = el.matches("img, section") ? "element" : "text";
    blocks[id] = {
      id, kind, componentName: el.localName, props, slots: {}, sourceSpan: [0, 0],
      ...(kind === "text" ? { richText: runsFromElement(el) } : {}),
    };
    el.setAttribute(BLOCK_ID_ATTR, id);
    return id;
  });
  const model = numbered({ path: "src/pages/index.astro", rootIds, blocks }, "v0");
  const host = new NumberingHost(model);
  const engine = new WysiwygEngine(model, host);
  const richText = new RichTextEditor(engine);
  const reports: (TextLayoutState | null)[] = [];
  const layout = new TextLayout(engine, richText, (state) => reports.push(state));
  cleanUp.push(() => layout.dispose(), () => richText.dispose());
  const el = document.body.firstElementChild as HTMLElement;
  return { host, engine, richText, layout, reports, el };
}

function select(el: Node, start: number, end: number): void {
  const range = document.createRange();
  const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  let seen = 0;
  for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) {
    if (start >= seen && start <= seen + text.length) range.setStart(text, start - seen);
    if (end > seen && end <= seen + text.length) range.setEnd(text, end - seen);
    seen += text.length;
  }
  getSelection()!.removeAllRanges();
  getSelection()!.addRange(range);
}

describe("alignment", () => {
  it("adds one class, keeps the others, and takes it away again", async () => {
    const { host, engine, layout, el } = setUp(`<p class="lead  text-note">Hello</p>`);
    engine.selection.select("n1");
    expect(await layout.align("center")).toBe(true);
    expect(Array.from(el.classList)).toEqual(["lead", "text-note", "text-center"]);
    expect(host.sent[0]!.op).toEqual({
      kind: "setProp", blockId: "n1", propName: "class", value: "lead  text-note text-center", previousValue: "lead  text-note",
    });
    expect(await layout.align("right")).toBe(true);
    expect(host.model.blocks.n1!.props.class).toBe("lead  text-note text-end");
    expect(await layout.align("left")).toBe(true);
    expect(host.model.blocks.n1!.props.class).toBe("lead  text-note");
    expect(el.classList.contains("text-end")).toBe(false);
    expect(host.sent.every((e) => showsInPlace(e.op))).toBe(true);
  });

  it("leaves no empty class behind, and changes nothing that is so already", async () => {
    const { host, engine, layout, el } = setUp("<p>Hello</p>");
    engine.selection.select("n1");
    expect(await layout.align("left")).toBe(true);
    expect(host.sent).toHaveLength(0);
    await layout.align("justify");
    expect(host.model.blocks.n1!.props.class).toBe("text-justify");
    await layout.align("left");
    expect(host.sent.at(-1)!.op).toMatchObject({ propName: "class", value: null });
    expect(el.hasAttribute("class")).toBe(false);
  });

  it("writes the left side on a text that the theme puts in the middle", async () => {
    const { host, engine, layout } = setUp("<h2>Hello</h2>", "h2 { text-align: center }");
    engine.selection.select("n1");
    expect(layout.state()).toEqual({ blockId: "n1", align: "center", direction: "ltr" });
    await layout.align("left");
    expect(host.model.blocks.n1!.props.class).toBe("text-start");
    expect(layout.state()!.align).toBe("left");
    await layout.align("center");
    expect(host.model.blocks.n1!.props.class).toBeNull();
  });

  it("means the side that the owner sees, in a text from right to left", async () => {
    const { host, engine, layout } = setUp(`<p style="direction: rtl">שלום</p>`);
    engine.selection.select("n1");
    expect(layout.state()).toMatchObject({ align: "right", direction: "rtl" });
    await layout.align("left");
    expect(host.model.blocks.n1!.props.class).toBe("text-end");
    expect(layout.state()!.align).toBe("left");
  });

  it("puts the page back when the host refuses, and says so", async () => {
    const { host, engine, layout, el } = setUp(`<p class="text-center">Hello</p>`);
    engine.selection.select("n1");
    host.refuseNext = true;
    expect(await layout.align("right")).toBe(false);
    expect(el.className).toBe("text-center");
    expect(layout.state()!.align).toBe("center");
  });

  it("does two changes in a row, before the first answer", async () => {
    const { host, engine, layout } = setUp("<p>Hello</p>");
    engine.selection.select("n1");
    host.hold();
    const first = layout.align("center");
    const second = layout.direct("rtl");
    const third = layout.align("right");
    host.release();
    expect(await Promise.all([first, second, third])).toEqual([true, true, true]);
    expect(host.model.blocks.n1!.props.dir).toBe("rtl");
  });

  it("isn't for pictures, code and sections", async () => {
    for (const html of ["<img>", "<pre>a</pre>", "<section></section>"]) {
      const { engine, layout, host } = setUp(html);
      engine.selection.select("n1");
      expect(layout.state()).toBeNull();
      expect(await layout.align("center")).toBe(false);
      expect(await layout.direct("rtl")).toBe(false);
      expect(layout.copyStyle()).toBeNull();
      expect(host.sent).toHaveLength(0);
    }
  });
});

describe("writing direction", () => {
  it("sets dir, and takes it away when the text has that direction without it", async () => {
    const { host, engine, layout, el } = setUp("<p>Hello</p>");
    engine.selection.select("n1");
    expect(await layout.direct("rtl")).toBe(true);
    expect(host.model.blocks.n1!.props.dir).toBe("rtl");
    expect(el.getAttribute("dir")).toBe("rtl");
    expect(await layout.direct("ltr")).toBe(true);
    expect(host.sent.at(-1)!.op).toMatchObject({ propName: "dir", value: null, previousValue: "rtl" });
    expect(el.hasAttribute("dir")).toBe(false);
  });
});

describe("the host's check marks", () => {
  it("follow the selection, and come only when something changed", async () => {
    const { engine, layout, reports } = setUp("<p>One</p><p>Two</p><img>");
    layout.refresh();
    engine.selection.select("n1");
    await layout.align("center");
    layout.refresh();
    engine.selection.select("n2");
    engine.selection.select("n3");
    expect(reports).toEqual([
      null, { blockId: "n1", align: "left", direction: "ltr" }, { blockId: "n1", align: "center", direction: "ltr" },
      { blockId: "n2", align: "left", direction: "ltr" }, null,
    ]);
  });
});

describe("Copy Style and Paste Style", () => {
  it("copies the formats of the first character, and the alignment", () => {
    const { engine, richText, layout, el } = setUp(`<p class="text-center"><cite><strong>Big</strong></cite> small</p>`);
    engine.selection.select("n1");
    expect(layout.copyStyle()).toEqual({ formats: ["strong"], align: "center" });
    expect(richText.activeBlockId).toBeNull(); // it was only selected, and still is
    richText.enter("n1");
    select(el, 5, 8);
    expect(layout.copyStyle()!.formats).toEqual([]);
    select(el, 3, 3);
    expect(layout.copyStyle()!.formats).toEqual(["strong"]);
  });

  it("replaces the style of the selected text only, and keeps links and phrases", async () => {
    const { host, engine, richText, layout, el } = setUp(`<p>One <em>two <a href="/x">three</a></em> <code>four</code></p>`);
    engine.selection.select("n1");
    richText.enter("n1");
    select(el, 4, 18);
    expect(await layout.pasteStyle({ formats: ["strong", "mark"], align: "center" })).toBe(true);
    await vi.waitFor(() => expect(host.sent).toHaveLength(1));
    expect(el.textContent).toBe("One two three four");
    expect(el.querySelector("em")).toBeNull();
    expect(el.querySelector("a")!.getAttribute("href")).toBe("/x");
    expect(el.querySelector("code")!.textContent).toBe("four");
    expect(el.querySelector("strong")!.textContent).toBe("two three four");
    expect(el.querySelector("strong > mark, mark > strong")).not.toBeNull();
    expect(el.classList.contains("text-center")).toBe(false); // only a part of the text was selected
    expect(getSelection()!.toString()).toBe("two three four");
  });

  it("gives a whole block the formats and the alignment", async () => {
    const { host, engine, richText, layout, el } = setUp("<p><em>One</em> two</p>");
    engine.selection.select("n1");
    expect(await layout.pasteStyle({ formats: ["sup"], align: "right" })).toBe(true);
    expect(el.innerHTML).toBe("<sup>One two</sup>");
    expect(host.sent.map((e) => e.op.kind)).toEqual(["editText", "setProp"]);
    expect(host.model.blocks.n1!.props.class).toBe("text-end");
    expect(richText.activeBlockId).toBeNull();
  });

  it("keeps the caret where it was", async () => {
    const { engine, richText, layout, el } = setUp("<p>One two</p>");
    engine.selection.select("n1");
    richText.enter("n1");
    select(el, 3, 3);
    await layout.pasteStyle({ formats: ["strong"], align: "left" });
    expect(el.innerHTML).toBe("<strong>One two</strong>");
    const range = getSelection()!.getRangeAt(0);
    expect([range.collapsed, range.startOffset]).toEqual([true, 3]);
  });

  it("aligns an empty text, and sends no text edit", async () => {
    const { host, engine, layout } = setUp("<p></p>");
    engine.selection.select("n1");
    expect(await layout.pasteStyle({ formats: ["strong"], align: "center" })).toBe(true);
    expect(host.sent.map((e) => e.op.kind)).toEqual(["setProp"]);
  });

  it("keeps the alignment when the style is that of a post, which has none", async () => {
    const { host, engine, layout } = setUp(`<p class="text-center">Hello</p>`);
    engine.selection.select("n1");
    expect(await layout.pasteStyle({ formats: ["strong"] })).toBe(true);
    await layout.settle();
    expect(host.model.blocks.n1!.richText).toEqual([{ kind: "strong", text: "Hello" }]);
    expect(host.model.blocks.n1!.props.class).toBe("text-center");
  });

  it("takes a ruby text with all of its readings, also when only a part of it is selected", async () => {
    const ruby = "<ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby>";
    const { engine, richText, layout, el } = setUp(`<p>昨日${ruby}に</p>`);
    engine.selection.select("n1");
    richText.enter("n1");
    select(el.querySelector("ruby")!, 0, 1);
    expect(await layout.pasteStyle({ formats: ["strong", "em"], align: "center" })).toBe(true);
    expect(el.innerHTML.replace(/ contenteditable="false"/g, "")).toBe(`昨日<em><strong>${ruby}</strong></em>に`);
    expect(el.className).toBe("");
    expect(layout.copyStyle()?.formats).toEqual(["strong", "em"]);

    expect(await layout.pasteStyle({ formats: [] })).toBe(true);
    expect(el.innerHTML.replace(/ contenteditable="false"/g, "")).toBe(`昨日${ruby}に`);
  });

  it("copies the style of a formula that is before the caret, and gives one a style", async () => {
    const { engine, richText, layout, el } = setUp("<p><strong>a<math><mi>x</mi></math></strong></p>");
    markFormulas(engine.modelSync.current, document);
    engine.selection.select("n1");
    richText.enter("n1");
    getSelection()!.selectAllChildren(el);
    getSelection()!.collapseToEnd();
    expect(layout.copyStyle()?.formats).toEqual(["strong"]);
    expect(await layout.pasteStyle({ formats: ["u"], align: "center" })).toBe(true);
    expect(runsFromElement(el)).toMatchObject([{ kind: "u", children: [{ kind: "text", text: "a" }, { kind: "math" }] }]);
    expect(el.className).toBe("text-center");
  });
});
