// @vitest-environment jsdom
import { describe, it, expect } from "vitest";
import { WysiwygEngine } from "../src/engine.js";
import { AccessibilityAnnotator } from "../src/accessibility.js";
import type { BlockModel, HostTransport } from "../src/types.js";

function fixtureModel(): BlockModel {
  return {
    path: "src/pages/index.astro",
    version: "v0",
    rootIds: ["b1", "b2"],
    blocks: {
      b1: { id: "b1", kind: "text", componentName: "h2", props: {}, slots: {}, sourceSpan: [0, 0], richText: [] },
      b2: { id: "b2", kind: "astro", componentName: "Testimonial", props: {}, slots: {}, sourceSpan: [0, 0] },
    },
  };
}

function fixtureTransport(): HostTransport {
  return { sendOp: async () => ({ status: "applied", model: fixtureModel() }), onModelUpdate: () => () => {} };
}

const block = (id: string): HTMLElement => document.querySelector(`[data-anglesite-block-id="${id}"]`)!;

describe("AccessibilityAnnotator (#1589)", () => {
  it("names a container by its display name, falling back to componentName", () => {
    document.body.innerHTML = `<section data-anglesite-block-id="b1"></section><div data-anglesite-block-id="b2"></div>`;
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    new AccessibilityAnnotator(engine, { h2: "Heading" });

    expect(block("b1").getAttribute("aria-label")).toBe("Heading");
    expect(block("b2").getAttribute("aria-label")).toBe("Testimonial"); // no palette entry
  });

  it("leaves a picture its description, a heading its words, and a menu the name that the page gives it", () => {
    document.body.innerHTML = `
      <img data-anglesite-block-id="b1" alt="A red barn">
      <nav data-anglesite-block-id="b2" aria-label="Main">…</nav>`;
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const annotator = new AccessibilityAnnotator(engine, { h2: "Image", Testimonial: "Navigation" });

    expect(block("b1").hasAttribute("aria-label")).toBe(false);
    expect(block("b2").getAttribute("aria-label")).toBe("Main");
    annotator.dispose();
    expect(block("b2").getAttribute("aria-label")).toBe("Main");
  });

  it("marks and focuses the selected block, also one inside another, and gives the last one back its tabindex", () => {
    document.body.innerHTML = `
      <div data-anglesite-block-id="b2"><h2 data-anglesite-block-id="b1" tabindex="-1">Title</h2></div>`;
    const engine = new WysiwygEngine({ ...fixtureModel(), rootIds: ["b2"] }, fixtureTransport());
    new AccessibilityAnnotator(engine, {});

    engine.selection.select("b1");
    expect(block("b1").getAttribute("aria-current")).toBe("true");
    expect(block("b1").tabIndex).toBe(0);
    expect(document.activeElement).toBe(block("b1"));

    // The block around it: the focus is inside that one, and still has to move.
    engine.selection.select("b2");
    expect(document.activeElement).toBe(block("b2"));
    expect(block("b1").hasAttribute("aria-current")).toBe(false);
    expect(block("b1").getAttribute("tabindex")).toBe("-1");
  });

  it("keeps the focus in place when nothing is selected any more", () => {
    document.body.innerHTML = `<h2 data-anglesite-block-id="b1"></h2>`;
    const engine = new WysiwygEngine(fixtureModel(), fixtureTransport());
    const annotator = new AccessibilityAnnotator(engine, {});
    engine.selection.select("b1");
    engine.selection.clear();

    expect(document.activeElement).toBe(block("b1"));
    expect(block("b1").hasAttribute("aria-current")).toBe(false);
    annotator.dispose();
    expect(block("b1").hasAttribute("tabindex")).toBe(false);
  });

  it("re-annotates after a model update (e.g. a new block inserted)", async () => {
    document.body.innerHTML = `<h2 data-anglesite-block-id="b1"></h2>`;
    const engine = new WysiwygEngine({ ...fixtureModel(), rootIds: ["b1"], blocks: { b1: fixtureModel().blocks.b1! } }, fixtureTransport());
    new AccessibilityAnnotator(engine, { h2: "Heading" });

    document.body.innerHTML += `<div data-anglesite-block-id="b2"></div>`;
    await engine.submit({ kind: "setDesignToken", tokenName: "x", value: "1", previousValue: "0" });

    // fixtureTransport's sendOp always resolves with fixtureModel(), which includes b2 — proves
    // the annotator re-ran after the applied event, not just once at construction.
    expect(block("b2").getAttribute("aria-label")).toBe("Testimonial");
  });
});
