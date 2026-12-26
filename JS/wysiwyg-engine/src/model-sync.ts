import type { BlockModel, BlockId, BlockNode } from "./types.js";

/** Holds the engine's current view of one page's block model and answers the staleness question
 *  every op-targeting decision depends on (spec §3.2/§9: versioning by content hash). */
export class ModelSync {
  #model: BlockModel;
  /** The last model the host sent. The same as `#model`, unless a `preview` is showing. */
  #confirmed: BlockModel;

  constructor(initialModel: BlockModel) {
    this.#model = initialModel;
    this.#confirmed = initialModel;
  }

  get current(): BlockModel {
    return this.#model;
  }

  get confirmed(): BlockModel {
    return this.#confirmed;
  }

  get version(): string {
    return this.#model.version;
  }

  isStale(targetVersion: string): boolean {
    return targetVersion !== this.#model.version;
  }

  applyModel(model: BlockModel): void {
    if (model.path !== this.#model.path) {
      throw new Error(`ModelSync: model path changed from ${this.#model.path} to ${model.path}`);
    }
    this.#model = model;
    this.#confirmed = model;
  }

  /** Shows what an op that isn't answered yet will make of the page, so that typing can go on in a
   *  new paragraph at once. The version stays the host's. The next `applyModel` ends it. */
  preview(tree: Pick<BlockModel, "rootIds" | "blocks">): void {
    this.#model = { ...this.#model, ...tree };
  }

  getBlock(id: BlockId): BlockNode | undefined {
    return this.#model.blocks[id];
  }
}
