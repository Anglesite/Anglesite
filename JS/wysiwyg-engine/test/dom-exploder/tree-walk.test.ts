// @vitest-environment jsdom
import { describe, it, expect } from "vitest";
import { buildLayerModel } from "../../src/dom-exploder/layer-model.js";
import { ancestorChain, currentRoot, popRoot, pushRoot, walk } from "../../src/dom-exploder/tree-walk.js";
import { inlineVisibility, stubRects } from "./helpers.js";

function model() {
  document.body.innerHTML = `<div id="a"><p id="a1"></p><p id="a2"></p></div><div id="b"></div>`;
  stubRects({});
  return buildLayerModel(document.body, { isVisible: inlineVisibility, scroll: { x: 0, y: 0 } });
}

const indexOf = (m: ReturnType<typeof model>, id: string) => m.nodes.find((n) => n.id === id)!.index;

describe("walk", () => {
  it("moves to parent, first child and siblings", () => {
    const m = model();
    const a = indexOf(m, "a");
    expect(walk(m, a, "child")).toBe(indexOf(m, "a1"));
    expect(walk(m, a, "next")).toBe(indexOf(m, "b"));
    expect(walk(m, indexOf(m, "b"), "previous")).toBe(a);
    expect(walk(m, indexOf(m, "a2"), "parent")).toBe(a);
  });

  it("stays put at every edge", () => {
    const m = model();
    expect(walk(m, 0, "parent")).toBe(0);
    expect(walk(m, 0, "next")).toBe(0);
    expect(walk(m, indexOf(m, "b"), "child")).toBe(indexOf(m, "b"));
    expect(walk(m, indexOf(m, "a2"), "next")).toBe(indexOf(m, "a2"));
    expect(walk(m, indexOf(m, "a1"), "previous")).toBe(indexOf(m, "a1"));
  });

  it("gives the breadcrumb chain", () => {
    const m = model();
    expect(ancestorChain(m, indexOf(m, "a2"))).toEqual([0, indexOf(m, "a"), indexOf(m, "a2")]);
  });
});

describe("root stack", () => {
  it("pushes, ignores a repeat push and never pops the first root", () => {
    const body = document.body;
    const div = document.createElement("div");
    let stack = pushRoot([body], div);
    expect(currentRoot(stack)).toBe(div);
    expect(pushRoot(stack, div)).toBe(stack);
    stack = popRoot(stack);
    expect(stack).toEqual([body]);
    expect(popRoot(stack)).toEqual([body]);
  });
});
