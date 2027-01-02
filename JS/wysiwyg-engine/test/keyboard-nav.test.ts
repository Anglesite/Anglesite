// @vitest-environment jsdom
import { describe, it, expect } from "vitest";
import { WysiwygEngine } from "../src/engine.js";
import { RichTextEditor } from "../src/rich-text.js";
import { KeyboardNavigation } from "../src/keyboard-nav.js";
import type { BlockModel, HostTransport } from "../src/types.js";

function fixtureModel(): BlockModel {
  return {
    path: "src/pages/index.astro",
    version: "v0",
    rootIds: ["b1", "b2", "b3"],
    blocks: {
      b1: { id: "b1", kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0], richText: [{ kind: "text", text: "one" }] },
      b2: { id: "b2", kind: "astro", componentName: "Testimonial", props: {}, slots: {}, sourceSpan: [0, 0] },
      b3: { id: "b3", kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0], richText: [{ kind: "text", text: "three" }] },
    },
  };
}

function fixtureTransport(): HostTransport {
  return { sendOp: async () => ({ status: "applied", model: fixtureModel() }), onModelUpdate: () => () => {} };
}

function dispatchKey(target: EventTarget, key: string): void {
  target.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true }));
}

describe("KeyboardNavigation (#1589)", () => {
  /** b1, then b2 around b3, in a layout that renders no element of its own. */
  function nested(): { engine: WysiwygEngine; richText: RichTextEditor; navigation: KeyboardNavigation } {
    document.body.innerHTML = `
      <p data-anglesite-block-id="b1">one</p>
      <section data-anglesite-block-id="b2"><p data-anglesite-block-id="b3">three</p></section>`;
    const model = fixtureModel();
    model.blocks.layout = { id: "layout", kind: "astro", componentName: "BaseLayout", props: {}, slots: { default: ["b1", "b2"] }, sourceSpan: [0, 0] };
    model.blocks.b2!.slots = { default: ["b3"] };
    model.rootIds = ["layout"];
    const engine = new WysiwygEngine(model, fixtureTransport());
    const richText = new RichTextEditor(engine);
    return { engine, richText, navigation: new KeyboardNavigation(engine, richText, document) };
  }

  const press = (engine: WysiwygEngine, ...keys: string[]): (string | null)[] =>
    keys.map((key) => {
      dispatchKey(document, key);
      return engine.selection.current;
    });

  it("Down and Up go through every block on the page, and stay at the ends", () => {
    const { engine, navigation } = nested();
    expect(press(engine, "ArrowDown", "ArrowDown", "ArrowDown", "ArrowDown")).toEqual(["b1", "b2", "b3", "b3"]);
    expect(press(engine, "ArrowUp", "ArrowUp", "ArrowUp")).toEqual(["b2", "b1", "b1"]);
    navigation.dispose();
  });

  it("the arrows don't stop at a block that nobody sees, and do at one without a box of its own", () => {
    const { engine, navigation } = nested();
    document.body.innerHTML = `
      <nav style="visibility: hidden"><p data-anglesite-block-id="b1">one</p></nav>
      <div style="display: none"><div data-anglesite-block-id="b2" style="display: contents">two</div></div>
      <p data-anglesite-block-id="b3">three</p>`;
    // jsdom has no layout. This is what the browsers do, for the styles of this test.
    Element.prototype.checkVisibility = function (this: Element, options?: CheckVisibilityOptions): boolean {
      if (getComputedStyle(this).display === "contents") return false;
      if (this.closest(`[style*="display: none"]`)) return false;
      return !options?.visibilityProperty || getComputedStyle(this).visibility === "visible";
    };
    try {
      expect(press(engine, "ArrowDown", "ArrowUp")).toEqual(["b3", "b3"]);
      document.querySelector<HTMLElement>("nav")!.style.visibility = "";
      document.querySelector<HTMLElement>("body > div")!.style.display = "";
      expect(press(engine, "ArrowUp", "ArrowUp")).toEqual(["b2", "b1"]);
    } finally {
      Reflect.deleteProperty(Element.prototype, "checkVisibility");
    }
    navigation.dispose();
  });

  it("Up with nothing selected starts at the last block", () => {
    const { engine, navigation } = nested();
    expect(press(engine, "ArrowUp")).toEqual(["b3"]);
    navigation.dispose();
  });

  it("Right goes into a block and Left out of it, and the other way round in a page that reads from the right", () => {
    const { engine, navigation } = nested();
    engine.selection.select("b2");
    expect(press(engine, "ArrowRight", "ArrowRight", "ArrowLeft", "ArrowLeft")).toEqual(["b3", "b3", "b2", "b2"]);
    for (const element of document.querySelectorAll<HTMLElement>("section, p")) element.style.direction = "rtl";
    expect(press(engine, "ArrowLeft", "ArrowRight")).toEqual(["b3", "b2"]);
    navigation.dispose();
  });

  it("Select Parent ends an edit in the text, and says when there is no block around", () => {
    const { engine, richText, navigation } = nested();
    engine.selection.select("b3");
    richText.enter("b3");
    expect(navigation.selectParent()).toBe(true);
    expect(richText.activeBlockId).toBeNull();
    expect(engine.selection.current).toBe("b2");
    expect(navigation.selectParent()).toBe(false);
    expect(engine.selection.current).toBe("b2");
    navigation.dispose();
  });

  it("Return and Space on a selected link don't follow it", () => {
    const { engine, navigation } = nested();
    document.body.innerHTML = `<a data-anglesite-block-id="b2" href="/x">x</a>`;
    engine.selection.select("b2");
    for (const key of ["Enter", " "]) {
      const event = new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true });
      document.querySelector("a")!.dispatchEvent(event);
      expect(event.defaultPrevented).toBe(true);
    }
    navigation.dispose();
  });

  it("Return enters text editing on a selected text-kind block", () => {
    document.body.innerHTML = `<p data-anglesite-block-id="b1"></p>`;
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    new KeyboardNavigation(engine, richText, document);
    engine.selection.select("b1");

    dispatchKey(document, "Enter");

    expect(richText.activeBlockId).toBe("b1");
  });

  it("Return puts the caret in a text that has the focus already, as the selected block (#569)", () => {
    const { engine, richText, navigation } = nested();
    press(engine, "ArrowDown");
    const text = document.querySelector<HTMLElement>('[data-anglesite-block-id="b1"]')!;
    text.tabIndex = -1;
    text.focus();
    document.getSelection()?.removeAllRanges();
    dispatchKey(document, "Enter");
    expect(richText.activeBlockId).toBe("b1");
    expect(text.contains(document.getSelection()!.anchorNode)).toBe(true);
    navigation.dispose();
  });

  it("a held Return starts or ends an edit one time (#2831)", () => {
    // An id of its own: the navigators of the other tests still listen on `document`.
    document.body.innerHTML = `<p data-anglesite-block-id="held">one</p>`;
    const model = fixtureModel();
    model.rootIds = ["held"];
    model.blocks.held = { ...model.blocks.b1!, id: "held" };
    const engine = new WysiwygEngine(model, fixtureTransport());
    const richText = new RichTextEditor(engine);
    const navigation = new KeyboardNavigation(engine, richText, document);
    engine.selection.select("held");
    const block = document.querySelector("p")!;
    const holdReturn = (): void => {
      for (let i = 0; i < 6; i++) {
        const event = new KeyboardEvent("keydown", { key: "Enter", repeat: i > 0, bubbles: true, cancelable: true });
        block.dispatchEvent(event);
        if (block.contentEditable === "true") expect(event.defaultPrevented).toBe(true);
      }
    };

    holdReturn();
    expect(richText.activeBlockId).toBe("held");
    holdReturn();
    expect(richText.activeBlockId).toBeNull();
    navigation.dispose();
  });

  it("Return no-ops on a non-text-kind selected block", () => {
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    new KeyboardNavigation(engine, richText, document);
    engine.selection.select("b2");

    dispatchKey(document, "Enter");

    expect(richText.activeBlockId).toBeNull();
  });

  it("Return on locked text tells the host instead of editing (#2393)", () => {
    const model = fixtureModel();
    model.blocks.b2 = { ...model.blocks.b2!, kind: "element", componentName: "p", textLocked: true };
    document.body.innerHTML = `<p data-anglesite-block-id="b2"></p>`;
    const engine = new WysiwygEngine(model, fixtureTransport());
    const richText = new RichTextEditor(engine);
    const locked: string[] = [];
    new KeyboardNavigation(engine, richText, document, () => {}, (id) => locked.push(id));
    engine.selection.select("b2");

    const event = new KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true });
    document.dispatchEvent(event);

    expect(locked).toEqual(["b2"]);
    expect(richText.activeBlockId).toBeNull();
    expect(event.defaultPrevented).toBe(true);
  });

  it("Return on a Drawing block of the site asks the host for its sheet", () => {
    const model = fixtureModel();
    model.blocks.b2 = { ...model.blocks.b2!, kind: "astro", componentName: "Drawing", manifestName: "Drawing" };
    const engine = new WysiwygEngine(model, fixtureTransport());
    const asked: string[] = [];
    new KeyboardNavigation(engine, new RichTextEditor(engine), document, () => {}, () => {}, (id) => asked.push(id));
    engine.selection.select("b2");

    dispatchKey(document, "Enter");

    expect(asked).toEqual(["b2"]);
  });

  it("Escape clears block selection when not editing", () => {
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    new KeyboardNavigation(engine, richText, document);
    engine.selection.select("b1");

    dispatchKey(document, "Escape");

    expect(engine.selection.current).toBeNull();
  });

  it("arrows/Return/Escape are no-ops while a text-editing session is active", () => {
    document.body.innerHTML = `<p data-anglesite-block-id="b1"></p>`;
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    new KeyboardNavigation(engine, richText, document);
    engine.selection.select("b1");
    richText.enter("b1");

    dispatchKey(document, "ArrowDown");

    expect(engine.selection.current).toBe("b1"); // unchanged — the caret moves, not block selection
  });

  it("dispose() removes the keydown listener", () => {
    document.body.innerHTML = `<p data-anglesite-block-id="b1"></p>`;
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    const nav = new KeyboardNavigation(engine, richText, document);
    nav.dispose();

    dispatchKey(document, "ArrowDown");

    expect(engine.selection.current).toBeNull();
  });

  it("Tab requests forward focus into the inspector for the currently selected block (#1616)", () => {
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    const requests: Array<{ direction: "forward" | "backward"; blockId: string }> = [];
    new KeyboardNavigation(engine, richText, document, (direction, blockId) => requests.push({ direction, blockId }));
    engine.selection.select("b1");

    dispatchKey(document, "Tab");

    expect(requests).toEqual([{ direction: "forward", blockId: "b1" }]);
  });

  it("Shift+Tab requests backward focus for the currently selected block (#1616)", () => {
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    const requests: Array<{ direction: "forward" | "backward"; blockId: string }> = [];
    new KeyboardNavigation(engine, richText, document, (direction, blockId) => requests.push({ direction, blockId }));
    engine.selection.select("b1");

    document.dispatchEvent(new KeyboardEvent("keydown", { key: "Tab", shiftKey: true, bubbles: true, cancelable: true }));

    expect(requests).toEqual([{ direction: "backward", blockId: "b1" }]);
  });

  it("Tab does nothing when no block is selected (#1616)", () => {
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    const requests: Array<{ direction: "forward" | "backward"; blockId: string }> = [];
    new KeyboardNavigation(engine, richText, document, (direction, blockId) => requests.push({ direction, blockId }));

    dispatchKey(document, "Tab");

    expect(requests).toEqual([]);
  });

  it("Tab is a no-op while a text-editing session is active (#1616)", () => {
    document.body.innerHTML = `<p data-anglesite-block-id="b1"></p>`;
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const richText = new RichTextEditor(engine);
    const requests: Array<{ direction: "forward" | "backward"; blockId: string }> = [];
    new KeyboardNavigation(engine, richText, document, (direction, blockId) => requests.push({ direction, blockId }));
    engine.selection.select("b1");
    richText.enter("b1");

    dispatchKey(document, "Tab");

    expect(requests).toEqual([]);
  });
});
