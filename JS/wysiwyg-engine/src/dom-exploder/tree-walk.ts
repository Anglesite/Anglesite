import type { LayerModel } from "./layer-model.js";

/**
 * Keyboard navigation over a `LayerModel` (#1999, design doc §7): parent / first child / previous
 * and next sibling, plus the re-root stack. Pure — indices in, index out — so every edge (root,
 * leaf, last sibling) is unit-testable without a page.
 */

export type WalkDirection = "parent" | "child" | "previous" | "next";

/** Indices of `index`'s children, in document order. */
export function childrenOf(model: LayerModel, index: number): number[] {
  const out: number[] = [];
  for (const node of model.nodes) if (node.parent === index) out.push(node.index);
  return out;
}

/** Indices of `index`'s siblings including itself, in document order (just the root, for it). */
export function siblingsOf(model: LayerModel, index: number): number[] {
  const node = model.nodes[index];
  if (!node) return [];
  return node.parent === null ? [index] : childrenOf(model, node.parent);
}

/** The index focus moves to from `index` in `direction`; `index` itself when there is nowhere to
 *  go (the root has no parent, a leaf no child, the last sibling no next). */
export function walk(model: LayerModel, index: number, direction: WalkDirection): number {
  const node = model.nodes[index];
  if (!node) return index;
  switch (direction) {
    case "parent":
      return node.parent ?? index;
    case "child":
      return childrenOf(model, index)[0] ?? index;
    case "previous":
    case "next": {
      const siblings = siblingsOf(model, index);
      const at = siblings.indexOf(index);
      const target = siblings[direction === "next" ? at + 1 : at - 1];
      return target ?? index;
    }
  }
}

/** Indices from the model's root down to `index`, inclusive — the HUD breadcrumb. */
export function ancestorChain(model: LayerModel, index: number): number[] {
  const chain: number[] = [];
  let at: number | null = index;
  while (at !== null) {
    const node: LayerModel["nodes"][number] | undefined = model.nodes[at];
    if (!node) break;
    chain.unshift(at);
    at = node.parent;
  }
  return chain;
}

/** The re-root history: the first entry is the original root and never pops. */
export type RootStack = readonly Element[];

/** Re-roots at `el` (double-click / `D`). Re-rooting at the current root is a no-op. */
export function pushRoot(stack: RootStack, el: Element): RootStack {
  return stack[stack.length - 1] === el ? stack : [...stack, el];
}

/** Pops back to the previous root (⌫); the original root stays. */
export function popRoot(stack: RootStack): RootStack {
  return stack.length > 1 ? stack.slice(0, -1) : stack;
}

/** The root the stage currently shows. */
export function currentRoot(stack: RootStack): Element | undefined {
  return stack[stack.length - 1];
}
