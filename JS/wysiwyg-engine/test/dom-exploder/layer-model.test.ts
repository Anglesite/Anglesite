// @vitest-environment jsdom
import { describe, it, expect, beforeEach } from "vitest";
import {
  buildLayerModel,
  formatElementPath,
  formatNodeLabel,
  isSkippedElement,
  startsStackingContext,
  summarizeNode,
  type LayoutFlags,
  type StackingInputs,
} from "../../src/dom-exploder/layer-model.js";
import { inlineVisibility, stubRects } from "./helpers.js";

const NO_SCROLL = { x: 0, y: 0 };

function page(html: string): void {
  document.body.innerHTML = html;
}

describe("buildLayerModel", () => {
  beforeEach(() => page(""));

  it("walks breadth-first with depth and parent links", () => {
    page(`<main id="m"><section id="s1"><p id="p1"></p></section><section id="s2"></section></main>`);
    stubRects({});
    const model = buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: NO_SCROLL });
    expect(model.nodes.map((n) => n.id ?? n.tag)).toEqual(["body", "m", "s1", "s2", "p1"]);
    expect(model.nodes.map((n) => n.depth)).toEqual([0, 1, 2, 2, 3]);
    expect(model.nodes.map((n) => n.parent)).toEqual([null, 0, 1, 1, 2]);
    expect(model.truncated).toBe(false);
    expect(model.total).toBe(5);
  });

  it("stores rects in document coordinates", () => {
    page(`<div id="a"></div>`);
    stubRects({ a: { x: 10, y: 20, width: 30, height: 40 } });
    const model = buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: { x: 5, y: 100 } });
    expect(model.nodes[1]!.rect).toEqual({ x: 15, y: 120, width: 30, height: 40 });
  });

  it("keeps zero-size elements and drops invisible subtrees", () => {
    page(`<div id="zero"><p></p></div><div id="gone" style="display: none"><span></span></div>`);
    stubRects({ zero: { x: 0, y: 0, width: 0, height: 0 } });
    const model = buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: NO_SCROLL });
    expect(model.nodes.map((n) => n.id ?? n.tag)).toEqual(["body", "zero", "p"]);
    expect(model.nodes[1]!.rect.width).toBe(0);
  });

  it("skips non-rendering tags, app chrome and the Astro dev toolbar", () => {
    page(`<script></script><style></style><template></template><noscript></noscript>
      <div id="__anglesite-hud"><p></p></div><astro-dev-toolbar></astro-dev-toolbar><div id="kept"></div>`);
    stubRects({});
    const model = buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: NO_SCROLL });
    expect(model.nodes.map((n) => n.id ?? n.tag)).toEqual(["body", "kept"]);
    expect(isSkippedElement(document.getElementById("__anglesite-hud")!)).toBe(true);
  });

  it("inherits the nearest block id", () => {
    page(`<div data-anglesite-block-id="b1"><p><em></em></p></div><div></div>`);
    stubRects({});
    const model = buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: NO_SCROLL });
    expect(model.nodes.map((n) => n.blockId)).toEqual([undefined, "b1", undefined, "b1", "b1"]);
  });

  it("caps breadth-first and counts dropped subtrees onto the nearest kept ancestor", () => {
    page(`<div id="a"><p></p><p></p></div><div id="b"><p><span></span></p></div>`);
    stubRects({});
    const model = buildLayerModel(document.body, { cap: 3, isVisible: inlineVisibility, scroll: NO_SCROLL });
    expect(model.nodes.map((n) => n.id ?? n.tag)).toEqual(["body", "a", "b"]);
    expect(model.truncated).toBe(true);
    expect(model.total).toBe(7);
    expect(model.nodes[1]!.collapsed).toBe(2);
    expect(model.nodes[2]!.collapsed).toBe(2);
  });

  it("walks through display: contents wrappers without drawing them", () => {
    // Like Astro's islands: the wrapper has no box, so `checkVisibility()` says false for it.
    page(`<astro-island style="display: contents" data-anglesite-block-id="b9"><div id="inner"><p></p></div></astro-island>
      <div id="sibling"></div>`);
    stubRects({});
    const chromiumLike = (el: Element) => !["none", "contents"].includes((el as HTMLElement).style.display);
    const model = buildLayerModel(document.body, { isVisible: chromiumLike, scroll: NO_SCROLL });
    expect(model.nodes.map((n) => n.id ?? n.tag)).toEqual(["body", "inner", "sibling", "p"]);
    const inner = model.nodes[1]!;
    expect(inner.parent).toBe(0);
    expect(inner.depth).toBe(1);
    expect(inner.blockId).toBe("b9");
    expect(model.nodes[3]!.blockId).toBe("b9");
  });

  it("counts what is inside a display: contents wrapper when the cap drops it", () => {
    page(`<div id="a"><astro-island style="display: contents"><p></p><p></p></astro-island></div>`);
    stubRects({});
    const chromiumLike = (el: Element) => !["none", "contents"].includes((el as HTMLElement).style.display);
    const model = buildLayerModel(document.body, { cap: 2, isVisible: chromiumLike, scroll: NO_SCROLL });
    expect(model.nodes[1]!.collapsed).toBe(2);
    expect(model.total).toBe(4);
  });

  it("keeps the first three classes and the full count", () => {
    page(`<div class="a b c d e"></div>`);
    stubRects({});
    const node = buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: NO_SCROLL }).nodes[1]!;
    expect(node.classes).toEqual(["a", "b", "c"]);
    expect(node.classCount).toBe(5);
    expect(formatNodeLabel(node)).toBe("div.a.b.c +2");
  });
});

describe("formatElementPath", () => {
  it("adds :nth-child only where a sibling matches the same segment", () => {
    page(`<main><section></section><section><div class="card"></div><div class="other"></div></section></main>`);
    const card = document.querySelector(".card")!;
    expect(formatElementPath(card)).toBe("main > section:nth-child(2) > div.card");
  });

  it("starts at the nearest id", () => {
    page(`<main><div id="canvas"><div></div><div><b></b></div></div></main>`);
    expect(formatElementPath(document.querySelector("b")!)).toBe("div#canvas > div:nth-child(2) > b");
    expect(formatElementPath(document.body)).toBe("body");
  });
});

describe("formatNodeLabel", () => {
  it("shows tag, id and classes", () => {
    expect(formatNodeLabel({ tag: "div", id: "hero", classes: ["card"], classCount: 1 })).toBe("div#hero.card");
  });
});

describe("startsStackingContext", () => {
  const plain: StackingInputs = {
    isRoot: false, position: "static", zIndex: "auto", opacity: "1", transform: "none", filter: "none",
    backdropFilter: "none", perspective: "none", clipPath: "none", mask: "none", mixBlendMode: "normal",
    isolation: "auto", contain: "none", willChange: "auto", containerType: "normal", parentDisplay: "block",
  };

  it("is false for a plain element and true for the root", () => {
    expect(startsStackingContext(plain)).toBe(false);
    expect(startsStackingContext({ ...plain, isRoot: true })).toBe(true);
  });

  it.each<[string, Partial<StackingInputs>]>([
    ["fixed", { position: "fixed" }],
    ["sticky", { position: "sticky" }],
    ["relative + z-index", { position: "relative", zIndex: "1" }],
    ["z-index in a flex parent", { zIndex: "0", parentDisplay: "inline-flex" }],
    ["opacity", { opacity: "0.5" }],
    ["transform", { transform: "matrix(1, 0, 0, 1, 0, 0)" }],
    ["isolation", { isolation: "isolate" }],
    ["contain: paint", { contain: "paint" }],
    ["container-type", { containerType: "inline-size" }],
    ["will-change", { willChange: "scroll-position, transform" }],
  ])("is true for %s", (_name, change) => {
    expect(startsStackingContext({ ...plain, ...change })).toBe(true);
  });

  it("ignores z-index on a static element in block flow", () => {
    expect(startsStackingContext({ ...plain, zIndex: "5" })).toBe(false);
  });
});

describe("summarizeNode", () => {
  it("writes the Debug Pane line", () => {
    page(`<div id="canvas"><div></div><div data-anglesite-block-id="b2"></div></div>`);
    stubRects({});
    const model = buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: NO_SCROLL });
    const node = model.nodes.find((n) => n.blockId === "b2")!;
    const flags = { clips: true, overflow: "hidden", position: "relative", startsStackingContext: true } as LayoutFlags;
    const summary = summarizeNode(node, flags);
    expect(summary.blockId).toBe("b2");
    expect(summary.line).toBe(
      "exploder: div#canvas > div:nth-child(2) (depth 2, 10×10, overflow:hidden, position:relative, stacking context)",
    );
  });
});
