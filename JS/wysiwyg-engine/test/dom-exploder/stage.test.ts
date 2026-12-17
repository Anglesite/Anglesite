// @vitest-environment jsdom
import { describe, it, expect, beforeEach, afterEach } from "vitest";
import { DomExploder, EXPLODER_ID, type DomExploderMessage, type ExploderEngine } from "../../src/dom-exploder/stage.js";
import { createDomExploderApi } from "../../src/dom-exploder/stage.js";
import { inlineVisibility, stubRects } from "./helpers.js";

const PAGE = `<main id="main"><div id="first" data-anglesite-block-id="b1"><p>One</p></div>`
  + `<div id="second" data-anglesite-block-id="b2"></div></main>`;

function fakeEngine(): ExploderEngine & { picks: (string | null)[] } {
  let current: string | null = null;
  const picks: (string | null)[] = [];
  return {
    picks,
    selection: {
      get current() {
        return current;
      },
      select(id) {
        current = id;
        picks.push(id);
      },
    },
  };
}

function press(key: string): void {
  const target = document.activeElement ?? document.getElementById(EXPLODER_ID)!;
  target.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true }));
}

describe("DomExploder (jsdom)", () => {
  let messages: DomExploderMessage[];
  let engine: ReturnType<typeof fakeEngine>;
  let exploder: DomExploder;

  beforeEach(() => {
    document.body.innerHTML = PAGE;
    stubRects({});
    messages = [];
    engine = fakeEngine();
    exploder = new DomExploder({ engine: () => engine, post: (m) => messages.push(m), isVisible: inlineVisibility });
  });

  afterEach(() => exploder.close());

  it("opens a container under <html>, outside the page's body, with one box per node", () => {
    exploder.open();
    const container = document.getElementById(EXPLODER_ID)!;
    expect(container.parentElement).toBe(document.documentElement);
    expect(container.querySelectorAll(".box")).toHaveLength(exploder.model!.nodes.length);
    expect(exploder.model!.nodes).toHaveLength(5);
    expect(messages).toEqual([{ type: "state", open: true }]);
    expect(container.querySelector('[role="dialog"]')?.getAttribute("aria-modal")).toBe("true");
  });

  it("walks the tree with the arrow keys and picks with Enter", () => {
    exploder.open();
    press("ArrowRight"); // body → main
    press("ArrowRight"); // main → #first
    press("ArrowDown"); // #first → #second
    expect(exploder.model!.nodes[exploder.focusedIndex]!.id).toBe("second");
    press("Enter");
    expect(engine.picks).toEqual(["b2"]);
    const pick = messages.find((m) => m.type === "pick");
    expect(pick).toMatchObject({ type: "pick", summary: { blockId: "b2", tag: "div", id: "second" } });
    expect(document.querySelector(".box.selected")).not.toBeNull();
  });

  it("logs one pick, not two, for a double-click", () => {
    exploder.open();
    const index = exploder.model!.nodes.find((n) => n.id === "second")!.index;
    const box = document.querySelector<HTMLElement>(`#${EXPLODER_ID} .box[data-index="${index}"]`)!;
    box.dispatchEvent(new MouseEvent("click", { bubbles: true, detail: 1 }));
    box.dispatchEvent(new MouseEvent("click", { bubbles: true, detail: 2 }));
    box.dispatchEvent(new MouseEvent("dblclick", { bubbles: true, detail: 2 }));
    expect(messages.filter((m) => m.type === "pick")).toHaveLength(1);
    expect(exploder.model!.root.id).toBe("second");
  });

  it("re-roots with D and pops back with Backspace", () => {
    exploder.open();
    press("ArrowRight");
    press("ArrowRight"); // #first
    press("d");
    expect(exploder.model!.root.id).toBe("first");
    expect(exploder.model!.nodes).toHaveLength(2);
    press("Backspace");
    expect(exploder.model!.root).toBe(document.body);
    expect(exploder.model!.nodes[exploder.focusedIndex]!.id).toBe("first");
  });

  it("changes spacing with [ and ] and flattens with F", () => {
    exploder.open();
    const start = exploder.view!.spacing;
    press("]");
    expect(exploder.view!.spacing).toBeGreaterThan(start);
    press("f");
    expect(exploder.view!.spacing).toBe(0);
  });

  it("closes on Escape, leaves the page untouched and reports both states", () => {
    const before = document.body.innerHTML;
    exploder.open();
    press("Escape");
    expect(exploder.isOpen).toBe(false);
    expect(document.getElementById(EXPLODER_ID)).toBeNull();
    expect(document.body.innerHTML).toBe(before);
    expect(messages).toEqual([{ type: "state", open: true }, { type: "state", open: false }]);
  });

  it("keeps the page's own document listeners from seeing its clicks and keys", () => {
    const seen: string[] = [];
    const listener = (e: Event) => seen.push(e.type);
    document.addEventListener("click", listener);
    document.addEventListener("keydown", listener);
    try {
      exploder.open();
      document.querySelector<HTMLElement>(`#${EXPLODER_ID} .box`)!.click();
      press("ArrowRight");
      expect(seen).toEqual([]);
    } finally {
      document.removeEventListener("click", listener);
      document.removeEventListener("keydown", listener);
    }
  });

  it("rebuilds after a page change and keeps the focused element", () => {
    exploder.open();
    press("ArrowRight"); // main
    const added = document.createElement("section");
    document.getElementById("main")!.append(added);
    stubRects({});
    exploder.rebuild();
    expect(exploder.model!.nodes.some((n) => n.element === added)).toBe(true);
    expect(exploder.model!.nodes[exploder.focusedIndex]!.id).toBe("main");
    expect(document.querySelectorAll(`#${EXPLODER_ID} .box`)).toHaveLength(exploder.model!.nodes.length);
  });

  it("toggles through the host API", () => {
    const api = createDomExploderApi(exploder);
    expect(api.toggle()).toBe(true);
    expect(api.isOpen()).toBe(true);
    expect(api.toggle()).toBe(false);
    expect(api.isOpen()).toBe(false);
  });
});
