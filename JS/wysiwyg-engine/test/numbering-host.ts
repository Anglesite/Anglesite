import { applyOp } from "../src/model-ops.js";
import type { BlockId, BlockModel, HostTransport, OpEnvelope, OpResult } from "../src/types.js";

/** Numbers `model`'s blocks in page order (`n1`, `n2`, …), like the sidecar. */
export function numbered(model: Pick<BlockModel, "path" | "rootIds" | "blocks">, version: string): BlockModel {
  const blocks: BlockModel["blocks"] = {};
  let count = 0;
  const visit = (id: BlockId): BlockId => {
    const block = model.blocks[id];
    if (!block) throw new Error(`no block ${id}`);
    count += 1;
    const newId = `n${count}`;
    const placed: BlockModel["blocks"][string] = { ...block, id: newId, slots: {} };
    blocks[newId] = placed;
    for (const [slot, ids] of Object.entries(block.slots)) placed.slots[slot] = ids.map(visit);
    return newId;
  };
  return { path: model.path, version, rootIds: model.rootIds.map(visit), blocks };
}

/** Answers like the sidecar: strict about versions, and with new ids after each change. Holds its
 *  answers while `held`, so a test can type before one comes. */
export class NumberingHost implements HostTransport {
  model: BlockModel;
  sent: OpEnvelope[] = [];
  refuseNext = false;
  #release: (() => void) | null = null;
  #gate: Promise<void> = Promise.resolve();

  constructor(model: BlockModel) {
    this.model = model;
  }

  hold(): void {
    this.#gate = new Promise((resolve) => (this.#release = resolve));
  }

  release(): void {
    this.#release?.();
  }

  async sendOp(envelope: OpEnvelope): Promise<OpResult> {
    this.sent.push(envelope);
    await this.#gate;
    if (this.refuseNext) {
      this.refuseNext = false;
      return { status: "rejected", reason: "host-error", message: "refused" };
    }
    if (envelope.targetVersion !== this.model.version) {
      return { status: "rejected", reason: "version-mismatch", freshModel: this.model };
    }
    const tree = applyOp(this.model, envelope.op);
    if (!tree) return { status: "rejected", reason: "invalid-target" };
    this.model = numbered({ path: this.model.path, ...tree }, `v${this.sent.length}`);
    return { status: "applied", model: this.model };
  }

  onModelUpdate(): () => void {
    return () => {};
  }
}
