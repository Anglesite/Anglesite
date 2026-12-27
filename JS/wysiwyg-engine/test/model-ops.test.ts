import { describe, expect, it } from "vitest";
import { applyOp, matchBlockIds, placeOf, renameOpIds } from "../src/model-ops.js";
import { invertOp } from "../src/ops.js";
import { ROOT_PARENT_ID } from "../src/types.js";
import type { BlockModel, BlockNode, Op } from "../src/types.js";

const node = (id: string, componentName = "p", children: string[] = []): BlockNode => ({
  id, kind: children.length > 0 ? "element" : "text", componentName, props: {},
  slots: children.length > 0 ? { default: children } : {}, sourceSpan: [0, 0],
});
const model = (rootIds: string[], ...nodes: BlockNode[]): BlockModel => ({
  path: "p", version: "v", rootIds, blocks: Object.fromEntries(nodes.map((n) => [n.id, n])),
});

const page = model(["s", "c"], node("s", "section", ["a", "b"]), node("a"), node("b"), node("c", "h2"));
const split: Op = {
  kind: "replaceBlocks", parentId: "s", slot: "default",
  removed: [node("b")], inserted: [{ ...node("b"), attrsFrom: "b" }, { ...node("new"), attrsFrom: "b" }],
};

describe("replaceBlocks (#2831)", () => {
  it("puts the new blocks in the place of the old ones", () => {
    const after = applyOp(page, split);
    expect(after?.blocks.s?.slots.default).toEqual(["a", "b", "new"]);
    expect(after?.blocks.new).toEqual(node("new")); // `attrsFrom` is for the host only
    expect(page.blocks.s?.slots.default).toEqual(["a", "b"]);
  });

  it("is undone by its inverse", () => {
    const after = applyOp(page, split);
    expect(applyOp({ ...page, ...after }, invertOp(split))).toEqual({ rootIds: page.rootIds, blocks: page.blocks });
  });

  it("keeps an existing block with all that is in it", () => {
    const op: Op = {
      kind: "replaceBlocks", parentId: ROOT_PARENT_ID, slot: "default",
      removed: [page.blocks.s as BlockNode, page.blocks.c as BlockNode],
      inserted: [{ ...node("s", "section"), existing: true }],
    };
    const after = applyOp(page, op);
    expect(after?.rootIds).toEqual(["s"]);
    expect(after?.blocks.s).toEqual(page.blocks.s);
    expect(after?.blocks.c).toBeUndefined();
  });

  it("refuses blocks that aren't there, or that don't follow each other", () => {
    expect(applyOp(page, { ...split, removed: [node("gone")] })).toBeNull();
    expect(applyOp(page, { ...split, removed: [node("b"), node("a")] })).toBeNull();
  });
});

describe("matchBlockIds", () => {
  const renumbered = model(["n1", "n4"], node("n1", "section", ["n2", "n3"]), node("n2"), node("n3"), node("n4", "h2"));

  it("pairs the blocks by their place", () => {
    expect([...(matchBlockIds(page, renumbered) ?? [])]).toEqual([["s", "n1"], ["a", "n2"], ["b", "n3"], ["c", "n4"]]);
  });

  it("is null when a block is missing, added, or another one", () => {
    expect(matchBlockIds(page, model(["n1"], node("n1", "section", ["n2", "n3"]), node("n2"), node("n3")))).toBeNull();
    expect(matchBlockIds(page, model(["n1", "n4"], node("n1", "section", ["n2"]), node("n2"), node("n4", "h2")))).toBeNull();
    expect(matchBlockIds(page, { ...renumbered, blocks: { ...renumbered.blocks, n4: node("n4", "h3") } })).toBeNull();
  });
});

it("renameOpIds renames every id an op names", () => {
  const ids = new Map([["s", "S"], ["b", "B"]]);
  expect(renameOpIds(split, ids)).toEqual({
    ...split, parentId: "S", removed: [node("B")],
    inserted: [{ ...node("B"), attrsFrom: "B" }, { ...node("new"), attrsFrom: "B" }],
  });
  expect(renameOpIds({ kind: "editText", blockId: "b", runs: [], previousRuns: [] }, ids)).toMatchObject({ blockId: "B" });
});

it("placeOf finds a block among its siblings", () => {
  expect(placeOf(page, "c")).toEqual({ parentId: ROOT_PARENT_ID, slot: "default", siblings: ["s", "c"], index: 1 });
  expect(placeOf(page, "b")).toEqual({ parentId: "s", slot: "default", siblings: ["a", "b"], index: 1 });
  expect(placeOf(page, "gone")).toBeNull();
});
