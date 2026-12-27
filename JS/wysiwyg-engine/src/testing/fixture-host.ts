import type {
  BlockModel,
  BlockNode,
  HostTransport,
  Op,
  OpEnvelope,
  OpResult,
  BlockId,
  OpRejectionReason,
} from "../types.js";
import { applyOp } from "../model-ops.js";

/** Fixture-only, dependency-free stand-in for the sidecar's real content hash (`fileVersion()` in
 *  `Anglesite/anglesite-skills`'s server hashes actual source bytes). Good enough to detect
 *  "something in the block tree changed" for tests — never treat this as a real hash algorithm. */
function hashModel(rootIds: BlockId[], blocks: Record<BlockId, BlockNode>): string {
  const json = JSON.stringify({ rootIds, blocks });
  let h = 0;
  for (let i = 0; i < json.length; i++) {
    h = (Math.imul(31, h) + json.charCodeAt(i)) | 0;
  }
  return `fixture-${h}`;
}

function applied(model: BlockModel, op: Op): BlockModel | null {
  const tree = applyOp(model, op);
  return tree && { ...model, ...tree, version: hashModel(tree.rootIds, tree.blocks) };
}

/** In-memory `HostTransport` standing in for the real sidecar-backed host (#1222, not yet
 *  shipped) — used by unit tests and by e2e/fixture-page.ts for the Playwright goldens. Test-only:
 *  never re-exported from src/index.ts. */
export class FixtureHost implements HostTransport {
  #model: BlockModel;
  #listeners = new Set<(model: BlockModel) => void>();
  #forceRejectNext: { reason: OpRejectionReason; message?: string } | null = null;
  #forcedMismatchCount = 0;

  constructor(initialModel: BlockModel) {
    this.#model = initialModel;
  }

  get model(): BlockModel {
    return this.#model;
  }

  /** Test hook: make the next sendOp() reject regardless of version, e.g. to simulate a host-side
   *  failure unrelated to staleness.
   *
   *  For `"version-mismatch"` the rejection also *advances the host's model* (see
   *  `#withSyntheticHostEdit`) and returns the advanced model as `freshModel` — because a mismatch
   *  means the host moved on. Returning the engine's own unchanged model here would make the
   *  rejection indistinguishable from a no-op, and no test could then tell whether the engine
   *  actually adopted and re-rendered the fresh model or silently desynced from the host. */
  forceReject(reason: OpRejectionReason, message?: string): void {
    this.#forceRejectNext = { reason, message };
  }

  /** Appends a synthetic root block the engine has never seen, so "did the fresh model land?" is
   *  answerable by looking at the model (or the host's rendered DOM projection), not just at a
   *  version string. */
  #withSyntheticHostEdit(model: BlockModel): BlockModel {
    this.#forcedMismatchCount += 1;
    const id: BlockId = `host-edit-${this.#forcedMismatchCount}`;
    const blocks: Record<BlockId, BlockNode> = {
      ...model.blocks,
      [id]: { id, kind: "astro", componentName: "HostEdit", props: {}, slots: {}, sourceSpan: [0, 0] },
    };
    const rootIds = [...model.rootIds, id];
    return { ...model, blocks, rootIds, version: hashModel(rootIds, blocks) };
  }

  /** Test hook: mutate the model out from under a pending op, as an outside hand edit would
   *  (spec §9's "roundtrip honesty" scenario). */
  simulateExternalEdit(model: BlockModel): void {
    this.#model = model;
    for (const listener of this.#listeners) listener(model);
  }

  async sendOp(envelope: OpEnvelope): Promise<OpResult> {
    if (this.#forceRejectNext) {
      const { reason, message } = this.#forceRejectNext;
      this.#forceRejectNext = null;
      if (reason !== "version-mismatch") return { status: "rejected", reason, message };
      this.#model = this.#withSyntheticHostEdit(this.#model);
      return { status: "rejected", reason, message, freshModel: this.#model };
    }
    if (envelope.targetVersion !== this.#model.version) {
      return { status: "rejected", reason: "version-mismatch", freshModel: this.#model, message: "stale model version" };
    }
    const next = applied(this.#model, envelope.op);
    if (next === null) {
      return { status: "rejected", reason: "invalid-target", message: "target block not found" };
    }
    this.#model = next;
    return { status: "applied", model: next };
  }

  onModelUpdate(listener: (model: BlockModel) => void): () => void {
    this.#listeners.add(listener);
    return () => this.#listeners.delete(listener);
  }
}
