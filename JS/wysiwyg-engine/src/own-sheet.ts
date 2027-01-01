import type { BlockNode } from "./types.js";

/**
 * Whether the host has a sheet that changes what the block shows: a formula that isn't in a text, and the
 * Drawing block. A double click or Return on such a block asks the host for it (`edit-formula`), and the
 * host sees from the block which sheet to open.
 */
export function hasOwnSheet(block: BlockNode): boolean {
  return block.math !== undefined || (block.componentName === "Drawing" && block.manifestName !== undefined);
}
