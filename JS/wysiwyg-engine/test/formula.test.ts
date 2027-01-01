// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { WysiwygEngine } from "../src/engine.js";
import { FixtureHost } from "../src/testing/fixture-host.js";
import { BLOCK_ID_ATTR } from "../src/hit-test.js";
import { formulaSource, markFormulas } from "../src/formula.js";
import { KeyboardNavigation } from "../src/keyboard-nav.js";
import { TextNavigation } from "../src/text-navigation.js";
import { cleanHtml } from "../src/paste-cleaner.js";
import { RichTextEditor, runsFromElement } from "../src/rich-text.js";
import type { BlockModel, RichTextRun } from "../src/types.js";

// Not as a browser writes it: odd quotes, a reference with a name, and an attribute with a brace.
const SQUARE = `<math  alttext='{x}'><msup><mi>x</mi><mn>2</mn></msup><mo>&minus;</mo><mn>1</mn></math>`;
const ROOT = `<math><msqrt><mi>y</mi></msqrt></math>`;
const formula = (value: string): RichTextRun => ({ kind: "math", text: "\ufffc", value });

describe("formulas in a text", () => {
  let richText: RichTextEditor;
  let host: FixtureHost;
  let engine: WysiwygEngine;
  let asked: number;
  const p = () => document.querySelector("p")!;
  const saved = () => host.model.blocks.n1!.richText;
  const selection = () => document.getSelection()!;
  const key = (name: string, init: KeyboardEventInit = {}) => {
    const event = new KeyboardEvent("keydown", { key: name, bubbles: true, cancelable: true, ...init });
    p().dispatchEvent(event);
    return event.defaultPrevented;
  };
  /** What is selected, or what is right before and after the caret. */
  const place = (): string => {
    const range = selection().getRangeAt(0);
    if (!range.collapsed) return `[${range.toString().replaceAll("\ufeff", "")}]`;
    const before = document.createRange();
    before.setStart(p(), 0);
    before.setEnd(range.startContainer, range.startOffset);
    return `${before.toString().replaceAll("\ufeff", "")}|`;
  };

  /** Starts an edit of a paragraph with `runs`. The page shows the formulas as Astro's preview does. */
  function start(runs: RichTextRun[], html: string): void {
    document.body.innerHTML = `<p ${BLOCK_ID_ATTR}="n1">${html.replaceAll("<math", '<math data-astro-source-loc="1:1"')}</p>`;
    const model: BlockModel = {
      path: "src/pages/index.astro", version: "v1", rootIds: ["n1"],
      blocks: { n1: { id: "n1", kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0], richText: runs } },
    };
    host = new FixtureHost(model);
    asked = 0;
    engine = new WysiwygEngine(model, host);
    richText = new RichTextEditor(engine, { debounceMs: 0, onEditFormula: () => asked++ });
    richText.enter("n1");
  }
  const text = (value: string): RichTextRun => ({ kind: "text", text: value });

  beforeEach(() => start([text("So "), formula(SQUARE), text(" and "), formula(ROOT)], `So ${SQUARE} and ${ROOT}`));
  afterEach(() => {
    richText.dispose();
    document.body.innerHTML = "";
  });

  it("reads each formula as its source in the page's file, and leaves nothing of the edit on the page", () => {
    expect(runsFromElement(p())).toEqual(saved());
    richText.exit();
    expect(p().querySelector("anglesite-formula")).toBeNull();
    expect(p().textContent).toBe("So x2−1 and y");
    expect(runsFromElement(p())).toEqual(saved());
  });

  it("saves other words without a change to the formulas", async () => {
    selection().collapse(p().firstChild, 2);
    richText.change(() => (p().firstChild as Text).replaceData(0, 2, "Then"));
    await Promise.resolve();
    expect(saved()).toEqual([text("Then "), formula(SQUARE), text(" and "), formula(ROOT)]);
  });

  it("goes to a formula, and then past it, with the arrow keys", () => {
    selection().collapse(p().firstChild, 2);
    expect(key("ArrowRight")).toBe(false); // the browser goes over the space
    selection().collapse(p().firstChild, 3);
    expect(key("ArrowRight", { shiftKey: true })).toBe(false);
    expect(key("ArrowRight")).toBe(true);
    expect(place()).toBe("[x2−1]");
    expect(key("ArrowRight")).toBe(true);
    expect(place()).toBe("So x2−1|");
    expect(key("ArrowLeft")).toBe(true);
    expect(place()).toBe("[x2−1]");
    key("ArrowLeft");
    expect(place()).toBe("So |");
  });

  it("has a place for the caret after a formula at the end, where typing goes on", async () => {
    selection().collapse(p(), p().childNodes.length);
    key("ArrowLeft");
    expect(place()).toBe("[y]");
    key("ArrowRight");
    const caret = selection().getRangeAt(0);
    expect(caret.startContainer.nodeType).toBe(3);
    richText.change(() => (caret.startContainer as Text).appendData("!"));
    await Promise.resolve();
    expect(saved()!.at(-1)).toEqual(text("!"));
  });

  it.each(["Backspace", "Delete"])("%s takes a formula away, next to it or selected", async (name) => {
    if (name === "Delete") selection().collapse(p().firstChild, 3);
    else selection().collapse(p().childNodes[2]!, 0);
    expect(key(name)).toBe(true);
    await Promise.resolve();
    expect(saved()).toEqual([text("So  and "), formula(ROOT)]);
    p().querySelector("math")!.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    expect(place()).toBe("[y]");
    key(name);
    await Promise.resolve();
    expect(saved()).toEqual([text("So  and")]);
  });

  it("keeps a text open that had only a formula", async () => {
    richText.dispose();
    start([formula(ROOT)], ROOT);
    selection().collapse(p(), 0);
    key("ArrowRight");
    key("Delete");
    await Promise.resolve();
    expect(saved()).toEqual([]);
    expect(p().innerHTML).toBe("<br>");
  });

  it("puts a format around a formula and takes it off again", async () => {
    selection().selectAllChildren(p());
    richText.toggleFormat("strong");
    await Promise.resolve();
    expect(saved()).toEqual([{ kind: "strong", text: "So \ufffc and \ufffc", children: [text("So "), formula(SQUARE), text(" and "), formula(ROOT)] }]);
    p().querySelector("math")!.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    richText.toggleFormat("strong");
    await Promise.resolve();
    expect(saved()!.map((run) => run.kind)).toEqual(["strong", "math", "strong"]);
    expect(saved()![1]).toEqual(formula(SQUARE));
  });

  it("changes a formula that was double-clicked, in its place", async () => {
    p().querySelector("math")!.dispatchEvent(new MouseEvent("dblclick", { bubbles: true, cancelable: true }));
    expect(asked).toBe(1);
    expect(richText.beginFormulaEdit()).toEqual({ source: SQUARE, isAlone: false });
    p().dispatchEvent(new FocusEvent("blur")); // the sheet has the keyboard now
    expect(richText.commitFormulaEdit(ROOT)).toBe("applied");
    await Promise.resolve();
    expect(saved()).toEqual([text("So "), formula(ROOT), text(" and "), formula(ROOT)]);
    expect(place()).toBe("So y|");
  });

  it("opens a selected formula with Return, and not two times for a held key", () => {
    expect(key("Enter", { shiftKey: true })).toBe(false);
    p().querySelectorAll("math")[1]!.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    expect(key("Enter")).toBe(true);
    expect(key("Enter", { repeat: true })).toBe(true);
    expect(asked).toBe(1);
    expect(richText.beginFormulaEdit()).toEqual({ source: ROOT, isAlone: false });
    richText.cancelLinkEdit();
    expect(place()).toBe("[y]");
  });

  it.each([
    ["in the words", 0, 1, "S|", ["S", ROOT, "o ", SQUARE, " and ", ROOT]],
    ["before a formula", 0, 3, "So |", ["So ", ROOT, SQUARE, " and ", ROOT]],
    ["after a formula", 2, 0, "So x2−1|", ["So ", SQUARE, ROOT, " and ", ROOT]],
  ] as const)("puts a new formula at the caret: %s", async (_, child, offset, before, runs) => {
    selection().collapse(p().childNodes[child]!, offset);
    expect(richText.beginFormulaEdit()).toEqual({ source: null, isAlone: false });
    richText.cancelLinkEdit();
    expect(place()).toBe(before);
    richText.beginFormulaEdit();
    expect(richText.commitFormulaEdit("<math></math><p>x</p>")).toBe("stale");
    selection().collapse(p().childNodes[child]!, offset);
    richText.beginFormulaEdit();
    expect(richText.commitFormulaEdit(ROOT)).toBe("applied");
    await Promise.resolve();
    expect(saved()).toEqual(runs.map((run) => (run.startsWith("<") ? formula(run) : text(run))));
  });

  it("keeps the selected words, and puts a new formula after them", async () => {
    selection().setBaseAndExtent(p().firstChild!, 0, p().firstChild!, 2);
    expect(richText.beginFormulaEdit()).toEqual({ source: null, isAlone: false });
    richText.commitFormulaEdit(ROOT);
    await Promise.resolve();
    expect(saved()!.slice(0, 3)).toEqual([text("So"), formula(ROOT), text(" ")]);
  });

  it("puts a formula in an empty text, after `/` too", async () => {
    richText.dispose();
    start([text("/")], "/");
    (p().firstChild as Text).data = "";
    richText.askForFormula();
    expect(asked).toBe(1);
    expect(p().innerHTML).toBe("<br>");
    expect(richText.beginFormulaEdit()).toEqual({ source: null, isAlone: true });
    expect(richText.commitFormulaEdit(SQUARE)).toBe("applied");
    await Promise.resolve();
    expect(saved()).toEqual([formula(SQUARE)]);
    expect(p().querySelector("br")).toBeNull();
  });

  it("changes nothing when the formula is gone, and with no text being edited", () => {
    p().querySelector("math")!.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    richText.beginFormulaEdit();
    p().querySelector("anglesite-formula")!.remove();
    expect(richText.commitFormulaEdit(ROOT)).toBe("stale");
    expect(p().querySelectorAll("math")).toHaveLength(1);
    richText.exit();
    expect(richText.beginFormulaEdit()).toBeNull();
    expect(richText.commitFormulaEdit(ROOT)).toBe("stale");
  });

  it("opens a formula that isn't in a text with a double click, or with Return", () => {
    richText.exit();
    document.body.innerHTML = `<math ${BLOCK_ID_ATTR}="n1"><mi>x</mi></math>`;
    Object.assign(engine.modelSync.current.blocks.n1!, { kind: "element", componentName: "math", math: "<math><mi>x</mi></math>", richText: undefined });
    const opened: string[] = [];
    const navigation = new TextNavigation(engine, richText, document, () => {}, (id) => opened.push(id));
    const keys = new KeyboardNavigation(engine, richText, document, () => {}, () => {}, (id) => opened.push(id));
    document.querySelector("mi")!.dispatchEvent(new MouseEvent("dblclick", { bubbles: true }));
    engine.selection.select("n1");
    document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
    expect(opened).toEqual(["n1", "n1"]);
    navigation.dispose();
    keys.dispose();
  });

  it("has no bar for a formula alone, and its sign in the text of a longer selection", () => {
    p().querySelector("math")!.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    expect(richText.currentSelectionContext()).toBeNull();
    selection().selectAllChildren(p());
    expect(richText.currentSelectionContext()?.text).toBe("So \ufffc and \ufffc");
  });

  it("gives formulas that moved the source that they had", () => {
    richText.exit();
    p().append(...Array.from(p().querySelectorAll("math")).reverse());
    markFormulas(host.model, document);
    expect(Array.from(p().querySelectorAll("math")).map(formulaSource)).toEqual([ROOT, SQUARE]);
  });

  it("writes a formula that it has no source for in the form that an Astro page can hold", () => {
    document.body.innerHTML = `<p><math data-astro-source-loc="1:1"><mo>{</mo></math></p>`;
    expect(runsFromElement(p())).toEqual([formula("<math><mo>&#123;</mo></math>")]);
  });

  it("pastes a formula that was copied from a page of the site", () => {
    const copied = `<p>So <strong>${p().querySelector("math")!.outerHTML}</strong>${p().querySelectorAll("math")[1]!.outerHTML} </p>`;
    const { blocks } = cleanHtml(copied, document);
    expect(runsFromElement(blocks[0]!)).toEqual([text("So "), { kind: "strong", text: "\ufffc", children: [formula(SQUARE)] }, formula(ROOT)]);
  });

  it("pastes a formula that Safari copied, without the look that Safari gave each part of it", () => {
    const math = p().querySelector("math")!.cloneNode(true) as Element;
    for (const el of [math, ...Array.from(math.querySelectorAll("*"))]) el.setAttribute("style", "color: red");
    const { blocks } = cleanHtml(`<p>${math.outerHTML}</p>`, document);
    expect(runsFromElement(blocks[0]!)).toEqual([formula(SQUARE)]);
    expect(blocks[0]!.querySelector("[style]")).toBeNull();
  });

  it.each([
    "<math><mtext><img src=x onerror=alert(1)></mtext></math>", "<math><mi onclick='a()'>x</mi></math>", "<math href='javascript:a()'><mi>x</mi></math>",
    "<math><mi>x</mi></math><p>x</p>", "x", "<math><mi>x</mi></math><math><mi>x</mi></math>", "<math><mi>x</mi>", "<math><mi>x</mi><!-- </math> --></math>",
    '<math><mi title="a"onclick="a()">x</mi></math>', "<math><mi x=a/onclick=a()>x</mi></math>", "<math><mi\nONCLICK = 'a()'>x</mi></math>",
  ])("doesn't paste %s as a formula from this editor", (source) => {
    const math = document.createElement("math");
    math.setAttribute("data-anglesite-mathml", source);
    math.textContent = "x";
    const { blocks } = cleanHtml(math.outerHTML, document);
    expect(blocks.map((block) => block.outerHTML)).toEqual(["<p>x</p>"]);
  });
});
