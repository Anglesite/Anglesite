// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from "vitest";
import { WysiwygEngine } from "../../src/engine.js";
import type { BlockModel, HostTransport, OpResult } from "../../src/types.js";
import * as visibleElements from "../../src/host/visible-elements.js";
import { __testables } from "../../src/host/mount.js";

vi.mock("../../src/host/visible-elements.js", async (original) => ({
  ...(await original<typeof visibleElements>()),
  reportSelectedElement: vi.fn(),
}));

const model: BlockModel = { path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: {} };
const transport: HostTransport = {
  sendOp: async (): Promise<OpResult> => ({ status: "applied", model }),
  onModelUpdate: () => () => {},
};

/** What the reporter would find now. `undefined` when it has nothing to look with. */
function reported(): Element | null | undefined {
  return vi.mocked(visibleElements.reportSelectedElement).mock.lastCall?.[0]?.();
}

describe("mount.ts wireSelectedElement", () => {
  beforeEach(() => {
    document.body.innerHTML = '<h1 data-anglesite-block-id="b1">Title</h1>';
  });

  it("gives Siri's reporter the selected block's element, then nothing after the editor is gone", () => {
    const engine = new WysiwygEngine(model, transport);
    const dispose = __testables.wireSelectedElement(engine);
    expect(reported()).toBeNull();

    engine.selection.select("b1");
    expect(reported()).toBe(document.querySelector("h1"));

    engine.selection.select(null);
    expect(reported()).toBeNull();

    dispose();
    expect(visibleElements.reportSelectedElement).toHaveBeenLastCalledWith(null);
  });
});
