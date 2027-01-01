import type { BlockId, HostTransport, Op, OpResult, BlockModel, OpRejectionReason } from "./types.js";
import { invertOp } from "./ops.js";
import { ModelSync } from "./model-sync.js";
import { applyOp, matchBlockIds, renameOpIds, showsInPlace } from "./model-ops.js";

export interface AppliedEvent {
  type: "applied";
  op: Op;
  inverse: Op;
  model: BlockModel;
  /** The blocks whose id changed with this op (old id -> new id), when any did. The host numbers
   *  blocks in page order, so one new block renames every block after it. */
  renamed?: ReadonlyMap<BlockId, BlockId>;
  /** The page shows the change already, but the host's blocks aren't the ones that it shows, so the
   *  ids on the page can name other blocks now. The page must load again before the next edit. */
  outOfStep?: true;
}

export interface RejectedEvent {
  type: "rejected";
  op: Op;
  reason: OpRejectionReason;
  message?: string;
  /**
   * The host's fresh model, present only when one arrived with the rejection and was adopted into
   * `ModelSync` (version-mismatch). A rejection that carries this is also a *render* trigger: the
   * engine's model moved even though the op did not apply, so a consumer that re-renders on
   * "applied"/"model-updated" alone would leave its DOM projection showing the pre-rejection model
   * while the engine holds the host's newer one.
   */
  model?: BlockModel;
}

export type OpQueueEvent = AppliedEvent | RejectedEvent;

let counter = 0;
function nextOpId(): string {
  counter += 1;
  return `op-${counter}`;
}

interface Waiting {
  op: Op;
  /** Set when `op`'s ids may be out of date. */
  staleVersion?: string;
  resolve: (result: OpResult) => void;
  reject: (error: unknown) => void;
}

/**
 * Submits ops to the host and turns every outcome into an event a caller must observe — the
 * mechanism behind spec §9's "no silent loss." A rejection is never swallowed: it is always an
 * emitted `RejectedEvent`, and on version-mismatch the fresh model is adopted into `modelSync`
 * before the event fires, so `retry()` (the "replay" half of §9) targets current state.
 *
 * One op is with the host at a time, and the rest wait in order (#2831): fast typing splits a
 * paragraph again before the first split is answered. A waiting op gets the new ids of the blocks
 * it names when the op before it renames them. When the renaming can't be worked out, the
 * waiting ops go out with the version they were made against, so the host refuses them rather than
 * change the wrong block.
 */
export class OpQueue {
  #transport: HostTransport;
  #modelSync: ModelSync;
  #listeners = new Set<(event: OpQueueEvent) => void>();
  /** The op with the host is the first. */
  #waiting: Waiting[] = [];

  constructor(transport: HostTransport, modelSync: ModelSync) {
    this.#transport = transport;
    this.#modelSync = modelSync;
  }

  onEvent(listener: (event: OpQueueEvent) => void): () => void {
    this.#listeners.add(listener);
    return () => this.#listeners.delete(listener);
  }

  /**
   * Takes a model that the host sent on its own, after a change outside the editor. The ops not
   * answered yet were made against the model before it, and their ids may name other blocks now, so
   * the host must refuse them.
   */
  adoptHostModel(model: BlockModel): void {
    const before = this.#modelSync.confirmed.version;
    if (model.version !== before) for (const op of this.#waiting) op.staleVersion ??= before;
    this.#modelSync.applyModel(model);
    this.#previewWaiting();
  }

  /** Whether any op waits for the host's answer. */
  get isWaiting(): boolean {
    return this.#waiting.length > 0;
  }

  submit(op: Op): Promise<OpResult> {
    return new Promise((resolve, reject) => {
      this.#waiting.push({ op, resolve, reject });
      this.#preview(op);
      if (this.#waiting.length === 1) void this.#sendFirst();
    });
  }

  async #sendFirst(): Promise<void> {
    const first = this.#waiting[0];
    if (!first) return;
    const targetVersion = first.staleVersion ?? this.#modelSync.version;
    const { op, resolve, reject } = first;
    let result: OpResult;
    try {
      result = await this.#transport.sendOp({ id: nextOpId(), targetVersion, op });
    } catch (error) {
      this.#waiting.shift();
      this.#modelSync.applyModel(this.#modelSync.confirmed);
      this.#previewWaiting();
      reject(error);
      void this.#sendFirst();
      return;
    }
    this.#waiting.shift();
    try {
      if (result.status === "applied") this.#onApplied(op, result.model);
      else this.#onRejected(op, result);
      resolve(result);
    } catch (error) {
      reject(error); // a listener's own fault; the ops that wait still go out
    }
    void this.#sendFirst();
  }

  #onApplied(op: Op, model: BlockModel): void {
    const before = this.#modelSync.confirmed;
    const expected = applyOp(before, op);
    const ids = expected && matchBlockIds(expected, model);
    for (const waiting of this.#waiting) {
      if (ids) waiting.op = renameOpIds(waiting.op, ids);
      else waiting.staleVersion ??= before.version;
    }
    this.#modelSync.applyModel(model);
    this.#previewWaiting();
    const renamed = new Map([...(ids ?? [])].filter(([from, to]) => from !== to));
    this.#emit({
      type: "applied", op, inverse: invertOp(op), model: this.#modelSync.current,
      ...(renamed.size > 0 ? { renamed } : {}),
      ...(!ids && op.kind === "replaceBlocks" && showsInPlace(op) ? { outOfStep: true as const } : {}),
    });
  }

  #onRejected(op: Op, result: Extract<OpResult, { status: "rejected" }>): void {
    const before = this.#modelSync.confirmed;
    const { reason, message, freshModel } = result;
    const adopted = reason === "version-mismatch" || reason === "set-aside" ? freshModel : undefined;
    this.#modelSync.applyModel(adopted ?? before);
    if (op.kind === "replaceBlocks") {
      // What waits was typed into blocks that the page now doesn't have.
      const dropped = this.#waiting.splice(0);
      this.#emit({ type: "rejected", op, reason, message, model: adopted });
      for (const { op: waiting, resolve } of dropped) {
        this.#emit({ type: "rejected", op: waiting, reason, message });
        resolve({ status: "rejected", reason, message });
      }
      return;
    }
    if (adopted) for (const waiting of this.#waiting) waiting.staleVersion ??= before.version;
    this.#previewWaiting();
    this.#emit({ type: "rejected", op, reason, message, model: adopted });
  }

  /** What was typed shows before the host answers, because the page already shows it: the caret can
   *  be in a block that the host doesn't know yet, and the next edit starts from this text. */
  #preview(op: Op): void {
    if (op.kind !== "replaceBlocks" && op.kind !== "editText" && !(op.kind === "setProp" && showsInPlace(op))) return;
    const tree = applyOp(this.#modelSync.current, op);
    if (tree) this.#modelSync.preview(tree);
  }

  /** Not the ones that the host will refuse: they would show in the wrong block. */
  #previewWaiting(): void {
    for (const { op, staleVersion } of this.#waiting) if (staleVersion === undefined) this.#preview(op);
  }

  /** Re-submits `op` against the current model version — the "replay" outcome of spec §9's
   *  rejection handling. Callers choose "drop" simply by not calling this. */
  retry(op: Op): Promise<OpResult> {
    return this.submit(op);
  }

  #emit(event: OpQueueEvent): void {
    for (const listener of this.#listeners) listener(event);
  }
}
