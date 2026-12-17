import { describe, it, expect } from "vitest";
import {
  DEFAULT_SPACING,
  MAX_ROTATION,
  MAX_SPACING,
  commandForKey,
  fitView,
  initialViewState,
  resetView,
  rotateBy,
  setDepthLimit,
  setSpacing,
  stageTransform,
  stepSpacing,
  toggleFlatten,
  zoomAt,
} from "../../src/dom-exploder/controls.js";

const viewport = { width: 1000, height: 800 };

describe("fitView", () => {
  it("leaves a document that fits at zoom 1 so boxes sit on their elements", () => {
    expect(fitView({ width: 1000, height: 600 }, viewport)).toEqual({ rotateX: 0, rotateY: 0, zoom: 1, panX: 0, panY: 0 });
  });

  it("zooms a tall document out to fit and centers it", () => {
    const fit = fitView({ width: 1000, height: 1600 }, viewport);
    expect(fit.zoom).toBe(0.5);
    expect(fit.panX).toBe(250);
    expect(fit.panY).toBe(0);
  });
});

describe("view reducers", () => {
  const start = initialViewState({ width: 1000, height: 600 }, viewport);

  it("rotates from a drag and clamps", () => {
    const turned = rotateBy(start, 100, 50);
    expect(turned.rotateY).toBeGreaterThan(0);
    expect(turned.rotateX).toBeLessThan(0);
    expect(rotateBy(start, 10_000, -10_000)).toMatchObject({ rotateY: MAX_ROTATION, rotateX: MAX_ROTATION });
  });

  it("zooms about the pointer", () => {
    const zoomed = zoomAt(start, 2, 100, 100);
    expect(zoomed.zoom).toBe(2);
    // The document point under (100, 100) was (100, 100) and stays there.
    expect((100 - zoomed.panX) / zoomed.zoom).toBe(100);
  });

  it("flattens and restores the last spacing", () => {
    const wide = setSpacing(start, 64);
    const flat = toggleFlatten(wide);
    expect(flat.spacing).toBe(0);
    expect(toggleFlatten(flat).spacing).toBe(64);
  });

  it("clamps spacing steps", () => {
    expect(stepSpacing(setSpacing(start, MAX_SPACING), 1).spacing).toBe(MAX_SPACING);
    expect(stepSpacing(setSpacing(start, 0), -1).spacing).toBe(0);
    expect(start.spacing).toBe(DEFAULT_SPACING);
  });

  it("resets rotation, zoom and pan but keeps spacing", () => {
    const moved = setSpacing(zoomAt(rotateBy(start, 50, 50), 3, 0, 0), 40);
    const reset = resetView(moved, { width: 1000, height: 600 }, viewport);
    expect(reset).toMatchObject({ rotateX: 0, rotateY: 0, zoom: 1, panX: 0, panY: 0, spacing: 40 });
  });

  it("treats a depth limit at the deepest level as no limit", () => {
    expect(setDepthLimit(start, 5, 5).depthLimit).toBeNull();
    expect(setDepthLimit(start, 2, 5).depthLimit).toBe(2);
  });

  it("pivots the stage on the document center", () => {
    expect(stageTransform(start, { width: 200, height: 100 })).toBe(
      "translate(0px, 0px) scale(1) translate(100px, 50px) rotateX(0deg) rotateY(0deg) translate(-100px, -50px)",
    );
  });
});

describe("commandForKey", () => {
  it.each([
    ["ArrowLeft", { kind: "walk", direction: "parent" }],
    ["ArrowRight", { kind: "walk", direction: "child" }],
    ["ArrowUp", { kind: "walk", direction: "previous" }],
    ["ArrowDown", { kind: "walk", direction: "next" }],
    ["Enter", { kind: "select" }],
    ["[", { kind: "spacing", direction: -1 }],
    ["]", { kind: "spacing", direction: 1 }],
    ["F", { kind: "flatten" }],
    ["0", { kind: "reset" }],
    ["d", { kind: "reroot" }],
    ["Backspace", { kind: "pop-root" }],
    ["Escape", { kind: "close" }],
  ])("maps %s", (key, command) => {
    expect(commandForKey({ key })).toEqual(command);
  });

  it("maps ⌘C and Ctrl+C to copy-path and lets other chords through", () => {
    expect(commandForKey({ key: "c", metaKey: true })).toEqual({ kind: "copy-path" });
    expect(commandForKey({ key: "c", ctrlKey: true })).toEqual({ kind: "copy-path" });
    expect(commandForKey({ key: "f", metaKey: true })).toBeNull();
    expect(commandForKey({ key: "f", altKey: true })).toBeNull();
    expect(commandForKey({ key: "Tab" })).toBeNull();
  });
});
