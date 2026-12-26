import type { BlockId, BlockModel, BlockNode, NewBlock, Op, ParentRef } from "./types.js";
import { ROOT_PARENT_ID } from "./types.js";

type BlockTree = Pick<BlockModel, "rootIds" | "blocks">;

function toBlock({ attrsFrom, existing, ...block }: NewBlock): BlockNode {
  void attrsFrom;
  void existing;
  return block;
}

/** The block tree that `op` makes of `model`, or `null` when `op` names a block that isn't there.
 *  Pure: `model` is not changed. The host's answer has the last word; this is what to expect. */
export function applyOp(model: BlockTree, op: Op): BlockTree | null {
  const blocks = { ...model.blocks };
  const rootIds = [...model.rootIds];

  /** Replaces the child list of `parentId`/`slot` with what `edit` makes of a copy of it. */
  const editSlot = (parentId: ParentRef, slot: string, edit: (ids: BlockId[]) => boolean): boolean => {
    if (parentId === ROOT_PARENT_ID) return edit(rootIds);
    const parent = blocks[parentId];
    if (!parent) return false;
    const ids = [...(parent.slots[slot] ?? [])];
    if (!edit(ids)) return false;
    blocks[parentId] = { ...parent, slots: { ...parent.slots, [slot]: ids } };
    return true;
  };
  const insert = (parentId: ParentRef, slot: string, index: number, id: BlockId): boolean =>
    editSlot(parentId, slot, (ids) => {
      ids.splice(index, 0, id);
      return true;
    });
  const remove = (parentId: ParentRef, slot: string, id: BlockId): boolean =>
    editSlot(parentId, slot, (ids) => {
      const i = ids.indexOf(id);
      if (i !== -1) ids.splice(i, 1);
      return i !== -1;
    });

  switch (op.kind) {
    case "insertBlock": {
      blocks[op.newId] = { ...op.block, id: op.newId };
      if (!insert(op.parentId, op.slot, op.index, op.newId)) return null;
      break;
    }
    case "deleteBlock": {
      if (!remove(op.parentId, op.slot, op.blockId)) return null;
      delete blocks[op.blockId];
      break;
    }
    case "moveBlock": {
      if (!remove(op.fromParentId, op.fromSlot, op.blockId)) return null;
      if (!insert(op.toParentId, op.toSlot, op.toIndex, op.blockId)) return null;
      break;
    }
    case "replaceBlocks": {
      const { removed, inserted } = op;
      const kept = new Map(inserted.filter((b) => b.existing).map((b) => [b.id, model.blocks[b.id]]));
      const replaced = editSlot(op.parentId, op.slot, (ids) => {
        const first = ids.indexOf(removed[0]?.id ?? "");
        if (first === -1 || removed.some((b, i) => ids[first + i] !== b.id)) return false;
        ids.splice(first, removed.length, ...inserted.map((b) => b.id));
        return true;
      });
      if (!replaced) return null;
      for (const { id } of removed) delete blocks[id];
      for (const block of inserted) blocks[block.id] = kept.get(block.id) ?? toBlock(block);
      break;
    }
    case "setProp": {
      const block = blocks[op.blockId];
      if (!block) return null;
      blocks[op.blockId] = { ...block, props: { ...block.props, [op.propName]: op.value } };
      break;
    }
    case "editText": {
      const block = blocks[op.blockId];
      if (!block) return null;
      blocks[op.blockId] = { ...block, richText: op.runs };
      break;
    }
    case "setDesignToken":
      // Design tokens aren't part of the block tree.
      break;
    default:
      return null;
  }
  return { rootIds, blocks };
}

/**
 * Pairs each block of `expected` with the block in the same place of `actual`: the ids the host
 * uses for them now. The sidecar numbers blocks in page order, so one new block changes the id of
 * every block after it. `null` when the two trees don't have the same blocks in the same places.
 */
export function matchBlockIds(expected: BlockTree, actual: BlockTree): Map<BlockId, BlockId> | null {
  const matched = new Map<BlockId, BlockId>();
  const matchList = (from: BlockId[], to: BlockId[]): boolean =>
    from.length === to.length && from.every((id, i) => match(id, to[i] as BlockId));
  const match = (from: BlockId, to: BlockId): boolean => {
    const a = expected.blocks[from];
    const b = actual.blocks[to];
    if (!a || !b || a.kind !== b.kind || a.componentName !== b.componentName || matched.has(from)) return false;
    matched.set(from, to);
    const slots = new Set([...Object.keys(a.slots), ...Object.keys(b.slots)]);
    return [...slots].every((slot) => matchList(a.slots[slot] ?? [], b.slots[slot] ?? []));
  };
  return matchList(expected.rootIds, actual.rootIds) ? matched : null;
}

/** `op` with every block id it names replaced by its new id from `ids`. */
export function renameOpIds(op: Op, ids: ReadonlyMap<BlockId, BlockId>): Op {
  const id = (old: BlockId): BlockId => ids.get(old) ?? old;
  const node = <T extends BlockNode>(block: T): T => ({
    ...block,
    id: id(block.id),
    slots: Object.fromEntries(Object.entries(block.slots).map(([slot, children]) => [slot, children.map(id)])),
  });
  switch (op.kind) {
    case "insertBlock":
      return { ...op, parentId: id(op.parentId) };
    case "deleteBlock":
      return { ...op, parentId: id(op.parentId), blockId: id(op.blockId), block: node(op.block) };
    case "moveBlock":
      return { ...op, blockId: id(op.blockId), fromParentId: id(op.fromParentId), toParentId: id(op.toParentId) };
    case "replaceBlocks":
      return {
        ...op,
        parentId: id(op.parentId),
        removed: op.removed.map(node),
        inserted: op.inserted.map((block) => {
          const renamed = node(block);
          return block.attrsFrom === undefined ? renamed : { ...renamed, attrsFrom: id(block.attrsFrom) };
        }),
      };
    case "setProp":
    case "editText":
      return { ...op, blockId: id(op.blockId) };
    case "setDesignToken":
      return op;
  }
}

/** Where a block is: its parent, the parent's slot, and its place among its siblings. */
export interface BlockPlace {
  parentId: ParentRef;
  slot: string;
  siblings: BlockId[];
  index: number;
}

export function placeOf(model: BlockTree, id: BlockId): BlockPlace | null {
  const atRoot = model.rootIds.indexOf(id);
  if (atRoot !== -1) return { parentId: ROOT_PARENT_ID, slot: "default", siblings: model.rootIds, index: atRoot };
  for (const parent of Object.values(model.blocks)) {
    // The page's own root is a block too, with the same children as `rootIds`.
    for (const [slot, siblings] of Object.entries(parent.slots)) {
      const index = siblings.indexOf(id);
      if (index !== -1) return { parentId: parent.id, slot, siblings, index };
    }
  }
  return null;
}
