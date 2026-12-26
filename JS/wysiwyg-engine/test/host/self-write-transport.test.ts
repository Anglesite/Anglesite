import { describe, it, expect, vi } from "vitest";
import {
  SelfWriteAnnouncingTransport,
  type EditorWriteMessage,
} from "../../src/host/self-write-transport.js";
import type { BlockModel, BlockNode, HostTransport, OpEnvelope, OpResult } from "../../src/types.js";

const model: BlockModel = { path: "src/pages/index.astro", version: "sha256:aaaaaaaaaaaa", rootIds: [], blocks: {} };

const editText: OpEnvelope = {
  id: "op-1",
  targetVersion: "sha256:000000000000",
  op: { kind: "editText", blockId: "t1", runs: [], previousRuns: [] },
};

function fakeInner(result: OpResult, log: string[] = []): HostTransport {
  return {
    sendOp: vi.fn(async () => {
      log.push("sendOp");
      return result;
    }),
    onModelUpdate: vi.fn(() => () => {}),
  };
}

describe("SelfWriteAnnouncingTransport (#2214)", () => {
  it("announces an editText write before sending it, then settles it with the new version", async () => {
    const log: string[] = [];
    const messages: EditorWriteMessage[] = [];
    const post = async (message: EditorWriteMessage) => {
      log.push(message.phase);
      messages.push(message);
    };
    const transport = new SelfWriteAnnouncingTransport(fakeInner({ status: "applied", model }, log), model.path, post);

    await expect(transport.sendOp(editText)).resolves.toEqual({ status: "applied", model });
    expect(log).toEqual(["expect", "sendOp", "settle"]);
    expect(messages).toEqual([
      { id: "op-1", phase: "expect", path: "src/pages/index.astro" },
      { id: "op-1", phase: "settle", version: "sha256:aaaaaaaaaaaa" },
    ]);
  });

  it("settles a rejected op as null, so the dev server doesn't skip a reload for it", async () => {
    const messages: EditorWriteMessage[] = [];
    const transport = new SelfWriteAnnouncingTransport(
      fakeInner({ status: "rejected", reason: "version-mismatch" }),
      model.path,
      async (message) => void messages.push(message),
    );

    await transport.sendOp(editText);
    expect(messages.at(-1)).toEqual({ id: "op-1", phase: "settle", version: null });
  });

  it("settles as null when the inner transport throws, and rethrows", async () => {
    const messages: EditorWriteMessage[] = [];
    const inner: HostTransport = { sendOp: async () => Promise.reject(new Error("bridge gone")), onModelUpdate: () => () => {} };
    const transport = new SelfWriteAnnouncingTransport(inner, model.path, async (message) => void messages.push(message));

    await expect(transport.sendOp(editText)).rejects.toThrow("bridge gone");
    expect(messages.at(-1)).toEqual({ id: "op-1", phase: "settle", version: null });
  });

  it("passes structural ops through without announcing them", async () => {
    const post = vi.fn(async () => {});
    const inner = fakeInner({ status: "applied", model });
    const transport = new SelfWriteAnnouncingTransport(inner, model.path, post);
    const insert: OpEnvelope = {
      id: "op-2",
      targetVersion: "v",
      op: { kind: "deleteBlock", blockId: "t1", previous: { parentId: "root", slot: "default", index: 0, block: { kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 1] } } },
    } as unknown as OpEnvelope;

    await transport.sendOp(insert);
    expect(post).not.toHaveBeenCalled();
    expect(inner.sendOp).toHaveBeenCalledWith(insert);
  });

  it("settles a split paragraph with its version when the page has the same blocks (#2831)", async () => {
    const p = (id: string): BlockNode => ({ id, kind: "text", componentName: "p", props: {}, slots: {}, sourceSpan: [0, 0] });
    const page = (version: string, ...ids: string[]): BlockModel => ({
      path: model.path, version, rootIds: ids, blocks: Object.fromEntries(ids.map((id) => [id, p(id)])),
    });
    const envelope: OpEnvelope = {
      ...editText,
      op: { kind: "replaceBlocks", parentId: "__root__", slot: "default", removed: [p("n1")], inserted: [p("n1"), p("new")] },
    };
    const settled = async (after: BlockModel): Promise<EditorWriteMessage | undefined> => {
      const messages: EditorWriteMessage[] = [];
      const inner = fakeInner({ status: "applied", model: after });
      await new SelfWriteAnnouncingTransport(inner, model.path, async (m) => void messages.push(m), () => page("v1", "n1", "n2"))
        .sendOp(envelope);
      return messages.at(-1);
    };
    expect(await settled(page("v2", "n1", "n2", "n3"))).toMatchObject({ version: "v2" });
    expect(await settled(page("v2", "n1", "n2"))).toMatchObject({ version: null });
  });

  it("doesn't hold an op hostage to a slow dev server", async () => {
    vi.useFakeTimers();
    const inner = fakeInner({ status: "applied", model });
    const transport = new SelfWriteAnnouncingTransport(inner, model.path, () => new Promise(() => {}));

    const pending = transport.sendOp(editText);
    await vi.advanceTimersByTimeAsync(250);
    await expect(pending).resolves.toEqual({ status: "applied", model });
    vi.useRealTimers();
  });

  it("forwards model-update subscriptions to the inner transport", () => {
    const inner = fakeInner({ status: "applied", model });
    const transport = new SelfWriteAnnouncingTransport(inner, model.path, async () => {});
    const listener = () => {};
    transport.onModelUpdate(listener);
    expect(inner.onModelUpdate).toHaveBeenCalledWith(listener);
  });
});

describe("an edit reloads the page unless every block still has its place (#2243 review)", () => {
  const text = (id: string, value: string) => ({ id, kind: "text" as const, componentName: "", props: {}, slots: {}, sourceSpan: [0, 0] as [number, number], richText: [{ kind: "text" as const, text: value }] });
  const el = (id: string, tag: string, children: string[]): BlockNode => ({ id, kind: "element", componentName: tag, props: {}, slots: children.length ? { default: children } : {}, sourceSpan: [0, 0] });

  // The template's home page, roughly: <h1>Welcome</h1><p>Ready</p>.
  const before: BlockModel = {
    path: "src/pages/index.astro", version: "sha256:before000000", rootIds: ["n1", "n3"],
    blocks: { n1: el("n1", "h1", ["n2"]), n2: text("n2", "Welcome"), n3: el("n3", "p", ["n4"]), n4: text("n4", "Ready") },
  };
  // Plain text edit: same tree, new text.
  const retyped: BlockModel = { ...before, version: "sha256:retyped00000", blocks: { ...before.blocks, n2: text("n2", "Welcome home") } };
  // Add Link on "Welcome": <h1><a>Welcome</a></h1>. The sidecar renumbers in tree order, so the
  // <p> that was n3 is now n5, and n3 names the link's text.
  const linked: BlockModel = {
    path: "src/pages/index.astro", version: "sha256:linked000000", rootIds: ["n1", "n5"],
    blocks: { n1: el("n1", "h1", ["n2"]), n2: el("n2", "a", ["n3"]), n3: text("n3", "Welcome"), n5: el("n5", "p", ["n6"]), n6: text("n6", "Ready") },
  };

  async function settleFor(applied: BlockModel): Promise<string | null | undefined> {
    const messages: EditorWriteMessage[] = [];
    const transport = new SelfWriteAnnouncingTransport(
      fakeInner({ status: "applied", model: applied }),
      before.path,
      async (message) => void messages.push(message),
      () => before,
    );
    await transport.sendOp({ ...editText, op: { kind: "editText", blockId: "n2", runs: [], previousRuns: [] } });
    const settle = messages.find((m) => m.phase === "settle");
    return settle?.phase === "settle" ? settle.version : undefined;
  }

  it("a plain text edit settles with its version, so the dev server keeps the page", async () => {
    expect(await settleFor(retyped)).toBe("sha256:retyped00000");
  });

  it("a formatting edit that only renumbered later blocks keeps the page too (#2831)", async () => {
    // The app reports a paragraph and its bold text as one block, so only the ids move.
    const page = (id: string): BlockModel => ({
      path: before.path, version: `sha256:${id}`, rootIds: ["n1", id],
      blocks: { n1: { ...text("n1", "Welcome"), componentName: "h1" }, [id]: { ...text(id, "Ready"), componentName: "p" } },
    });
    const messages: EditorWriteMessage[] = [];
    const inner = fakeInner({ status: "applied", model: page("n5") });
    const op: OpEnvelope = { ...editText, op: { kind: "editText", blockId: "n1", runs: [], previousRuns: [] } };
    await new SelfWriteAnnouncingTransport(inner, before.path, async (m) => void messages.push(m), () => page("n3")).sendOp(op);
    expect(messages.at(-1)).toMatchObject({ phase: "settle", version: "sha256:n5" });
  });

  it("an edit that changed the block tree in another way settles as null, so the page reloads", async () => {
    expect(await settleFor(linked)).toBeNull();
  });
});

describe("a set-aside edit reloads the page (#2251)", () => {
  it("settles as null, so the page reloads to its saved version", async () => {
    const messages: EditorWriteMessage[] = [];
    const fresh: BlockModel = { ...model, version: "sha256:saved000000" };
    const transport = new SelfWriteAnnouncingTransport(
      fakeInner({ status: "rejected", reason: "set-aside", message: "kept", freshModel: fresh }),
      model.path,
      async (message) => void messages.push(message),
      () => model,
    );

    await transport.sendOp(editText);
    expect(messages.at(-1)).toEqual({ id: "op-1", phase: "settle", version: null });
  });
});
