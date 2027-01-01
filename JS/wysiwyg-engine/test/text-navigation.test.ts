// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { WysiwygEngine } from "../src/engine.js";
import { KeyboardNavigation } from "../src/keyboard-nav.js";
import { RichTextEditor } from "../src/rich-text.js";
import { TextNavigation } from "../src/text-navigation.js";
import { FixtureHost } from "../src/testing/fixture-host.js";
import type { BlockModel, BlockNode } from "../src/types.js";

// jsdom has no layout: where a click puts the caret, and moving by line, are in
// e2e/text-navigation.spec.ts.
const node = (id: string, extra: Partial<BlockNode> = {}): BlockNode => ({
  id, kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0], richText: [], ...extra,
});

let engine: WysiwygEngine;
let richText: RichTextEditor;
let navigation: TextNavigation;
let keyboard: KeyboardNavigation;
const onLockedText = vi.fn();

beforeEach(() => {
  document.body.innerHTML =
    `<p data-anglesite-block-id="a">One</p>` +
    `<img data-anglesite-block-id="img">` +
    `<p data-anglesite-block-id="locked">Price</p>` +
    `<button data-anglesite-block-id="button">Buy</button>` +
    `<p data-anglesite-block-id="b">Two <a href="#x"><em>link</em></a></p>` +
    `<footer>Not a block</footer>`;
  const blocks = [
    node("a"), node("img", { kind: "element", componentName: "img" }), node("locked", { kind: "element", textLocked: true }),
    node("button", { componentName: "button" }), node("b"),
  ];
  const model: BlockModel = {
    path: "src/pages/index.astro", version: "v0", rootIds: blocks.map((b) => b.id),
    blocks: Object.fromEntries(blocks.map((b) => [b.id, b])),
  };
  onLockedText.mockClear();
  engine = new WysiwygEngine(model, new FixtureHost(model));
  richText = new RichTextEditor(engine);
  keyboard = new KeyboardNavigation(engine, richText, document);
  navigation = new TextNavigation(engine, richText, document, onLockedText);
});

afterEach(() => {
  navigation.dispose();
  keyboard.dispose();
  richText.dispose();
});

const el = (selector: string): Element => document.querySelector(selector)!;
const press = (selector: string, init: MouseEventInit = {}, type = "mousedown"): MouseEvent => {
  const event = new MouseEvent(type, { bubbles: true, cancelable: true, ...init });
  el(selector).dispatchEvent(event);
  return event;
};

describe("TextNavigation (#2831)", () => {
  it("edits a text block on mouse down, and leaves the press to the browser", () => {
    expect(press(`[data-anglesite-block-id="a"]`).defaultPrevented).toBe(false);
    expect(richText.activeBlockId).toBe("a");
    press("em"); // inside the other block
    expect(richText.activeBlockId).toBe("b");
  });

  it("edits nothing on a picture, locked text, a button, or outside the blocks", () => {
    for (const selector of ["img", `[data-anglesite-block-id="locked"]`, "button", "footer"]) press(selector);
    expect(richText.activeBlockId).toBeNull();
  });

  it.each([{ button: 2 }, { ctrlKey: true }, { metaKey: true }, { altKey: true }, { shiftKey: true }])(
    "leaves a press with %o alone", (init) => {
      press(`[data-anglesite-block-id="a"]`, init);
      expect(richText.activeBlockId).toBeNull();
    });

  it.each([{ metaKey: true }, { ctrlKey: true }])("doesn't follow a link in the text being edited, but does with %o", (key) => {
    const platform = vi.spyOn(Navigator.prototype, "platform", "get").mockReturnValue("Win32");
    expect(press("em", {}, "click").defaultPrevented).toBe(false);
    press("em");
    expect(press("em", {}, "click").defaultPrevented).toBe(true);
    press("em", key);
    expect(richText.activeBlockId).toBeNull(); // a browser doesn't follow a link in editable text
    expect(press("em", key, "click").defaultPrevented).toBe(false);
    platform.mockRestore();
  });

  it("leaves Control-click on a Mac to the context menu", () => {
    const platform = vi.spyOn(Navigator.prototype, "platform", "get").mockReturnValue("MacIntel");
    press("em");
    press("em", { ctrlKey: true });
    expect(richText.activeBlockId).not.toBeNull();
    platform.mockRestore();
  });

  it("tells the owner about locked text on a double click", () => {
    press(`[data-anglesite-block-id="a"]`, {}, "dblclick");
    expect(onLockedText).not.toHaveBeenCalled();
    press(`[data-anglesite-block-id="locked"]`, {}, "dblclick");
    expect(onLockedText).toHaveBeenCalledOnce();
  });

  const caretIn = (selector: string, offset: number): void => {
    document.getSelection()!.collapse(el(selector).firstChild, offset);
  };
  const arrow = (key: string, init: KeyboardEventInit = {}): KeyboardEvent => {
    const event = new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...init });
    richText.activeElement!.dispatchEvent(event);
    return event;
  };

  it("goes to the next text at the end and back at the start, past what isn't text", () => {
    press(`[data-anglesite-block-id="a"]`);
    caretIn(`[data-anglesite-block-id="a"]`, 1);
    expect(arrow("ArrowRight").defaultPrevented).toBe(false);
    expect(richText.activeBlockId).toBe("a");

    caretIn(`[data-anglesite-block-id="a"]`, 3);
    expect(arrow("ArrowRight", { shiftKey: true }).defaultPrevented).toBe(false);
    expect(arrow("ArrowRight").defaultPrevented).toBe(true);
    expect(richText.activeBlockId).toBe("b");
    expect(engine.selection.current).toBe("b");
    expect(document.getSelection()!.anchorOffset).toBe(0);

    expect(arrow("ArrowLeft").defaultPrevented).toBe(true);
    expect(richText.activeBlockId).toBe("a");
    expect(document.getSelection()!.isCollapsed).toBe(true);
  });

  it("ignores a line wrap in the page's source at the edge of a text, but not in preformatted text", () => {
    const a = el(`[data-anglesite-block-id="a"]`) as HTMLElement;
    a.textContent = "\n  One\n";
    press(`[data-anglesite-block-id="a"]`);
    caretIn(`[data-anglesite-block-id="a"]`, 5);
    expect(arrow("ArrowRight").defaultPrevented).toBe(false);
    caretIn(`[data-anglesite-block-id="a"]`, 6);
    a.style.whiteSpace = "pre-wrap";
    expect(arrow("ArrowRight").defaultPrevented).toBe(false);
    a.style.whiteSpace = "";
    expect(arrow("ArrowRight").defaultPrevented).toBe(true);
    expect(richText.activeBlockId).toBe("b");
  });

  it("goes back with Right, and on with Left, in right-to-left text", () => {
    const [a, b] = ["a", "b"].map((id) => el(`[data-anglesite-block-id="${id}"]`) as HTMLElement);
    a!.style.direction = b!.style.direction = "rtl";
    press(`[data-anglesite-block-id="a"]`);
    caretIn(`[data-anglesite-block-id="a"]`, 3);
    expect(arrow("ArrowRight").defaultPrevented).toBe(false);
    expect(arrow("ArrowLeft").defaultPrevented).toBe(true);
    expect(richText.activeBlockId).toBe("b");
    expect(arrow("ArrowRight").defaultPrevented).toBe(true);
    expect(richText.activeBlockId).toBe("a");
  });

  it("goes past a text that doesn't show", () => {
    const hidden = Object.assign(el(`[data-anglesite-block-id="b"]`), { checkVisibility: (): boolean => false });
    press(`[data-anglesite-block-id="a"]`);
    caretIn(`[data-anglesite-block-id="a"]`, 3);
    expect(arrow("ArrowRight").defaultPrevented).toBe(false);
    hidden.checkVisibility = () => true;
    expect(arrow("ArrowRight").defaultPrevented).toBe(true);
  });

  it("selects the text it edits, and says that the press was in it", () => {
    press(`[data-anglesite-block-id="a"]`);
    expect(engine.selection.current).toBe("a");
    expect(navigation.pressIsInText).toBe(true);
    engine.selection.select("img");
    press(`[data-anglesite-block-id="a"]`, { shiftKey: true });
    expect(engine.selection.current).toBe("a");
    press("img");
    expect(navigation.pressIsInText).toBe(false);
  });

  it("stays put before the first text and after the last", () => {
    press(`[data-anglesite-block-id="a"]`);
    caretIn(`[data-anglesite-block-id="a"]`, 0);
    expect(arrow("ArrowUp").defaultPrevented).toBe(false);
    expect(arrow("ArrowLeft").defaultPrevented).toBe(false);
    expect(richText.activeBlockId).toBe("a");
    expect(engine.selection.current).toBe("a"); // and the block selection doesn't move either
  });

  it("does nothing after dispose", () => {
    navigation.dispose();
    press(`[data-anglesite-block-id="a"]`);
    expect(richText.activeBlockId).toBeNull();
  });
});
