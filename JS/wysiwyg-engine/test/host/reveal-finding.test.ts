// @vitest-environment jsdom
import { describe, it, expect, beforeEach } from "vitest";
import { installRevealFinding, linkFinding, maskDigits, maskExcerpt, revealFinding } from "../../src/host/reveal-finding.js";
import { RichTextEditor } from "../../src/rich-text.js";
import { WysiwygEngine } from "../../src/engine.js";
import { FixtureHost } from "../../src/testing/fixture-host.js";
import type { BlockModel } from "../../src/types.js";

/**
 * #2306: "Show the Page" asks the page to find a blocked finding's value from its masked excerpt.
 * The masks must equal the safety check's own (`Resources/Template/scripts/gate-checks.ts`), so
 * the first block pins the same examples as `gate-checks.test.ts`.
 */
describe("masks mirror gate-checks.ts", () => {
  it("masks emails and secrets with two characters at each end", () => {
    expect(maskExcerpt("jo@example.com")).toBe("jo…om");
    expect(maskExcerpt("secret")).toBe("s…");
    expect(maskExcerpt("")).toBe("…");
  });

  it("masks phone numbers and SSNs to their last two digits", () => {
    expect(maskDigits("123-45-6789")).toBe("•••-••-••89");
    expect(maskDigits("555-1234")).toBe("•••-••34");
    expect(maskDigits("555-123-4567")).toBe("•••-•••-••67");
  });
});

describe("revealFinding", () => {
  beforeEach(() => {
    document.body.innerHTML = "";
    window.getSelection()?.removeAllRanges();
  });

  it("finds the match whose mask equals the excerpt, and reports its block", () => {
    document.body.innerHTML = `
      <section data-anglesite-block-id="b1"><p>Call 555-111-2201 for sales.</p></section>
      <section data-anglesite-block-id="b2"><p>Or 555-222-3367 after hours.</p></section>`;
    const result = revealFinding("phone", "•••-•••-••67");
    expect(result).toEqual({ found: true, exact: true, blockId: "b2" });
    expect(window.getSelection()?.toString()).toBe("555-222-3367");
  });

  it("marks and selects nothing when no match has the excerpt's mask", () => {
    const selected: string[] = [];
    (window as any).__anglesiteWysiwygEngine = { selection: { select: (id: string) => selected.push(id) } };
    // Two other phone numbers: neither is the one the scan found, so neither may be pointed at.
    document.body.innerHTML = `
      <p data-anglesite-block-id="b1">Sales 555-111-2201</p>
      <p data-anglesite-block-id="b2">Order 555-222-3301</p>`;
    expect(revealFinding("phone", "•••-•••-••67")).toEqual({ found: true, exact: false, blockId: null });
    delete (window as any).__anglesiteWysiwygEngine;
    expect(selected).toEqual([]);
    expect(window.getSelection()?.toString()).toBe("");
  });

  it("finds an SSN and reports no block when the editor has stamped none", () => {
    document.body.innerHTML = `<p>SSN 123-45-6789</p>`;
    expect(revealFinding("ssn", "•••-••-••89")).toEqual({ found: true, exact: true, blockId: null });
  });

  it("passes over a fediverse handle and a Unix time, as the safety check does (#2676)", () => {
    // Each has the same mask as the value the scan reported, and comes first on the page.
    document.body.innerHTML = `
      <p data-anglesite-block-id="b1">@jo@social.com wrote this at 1715712567</p>
      <p data-anglesite-block-id="b2">jo@example.com or 5551234567</p>`;
    expect(revealFinding("email", "jo…om")).toEqual({ found: true, exact: true, blockId: "b2" });
    expect(revealFinding("phone", "••••••••67")).toEqual({ found: true, exact: true, blockId: "b2" });
  });

  it("passes over a coordinate in a link address, as the safety check does (#2775)", () => {
    document.body.innerHTML = `
      <p data-anglesite-block-id="b1">https://example.com/?ll=37.3268981267,-121.9552367</p>
      <p data-anglesite-block-id="b2">https://example.com/?ll=43.6044622345,+1.4442469067</p>
      <p data-anglesite-block-id="b3">https://example.com/?n=1.5551234567 or 555.1234567</p>`;
    expect(revealFinding("phone", "••••••••67")).toEqual({ found: true, exact: true, blockId: "b3" });
    expect(revealFinding("phone", "•••.•••••67")).toEqual({ found: true, exact: true, blockId: "b3" });
  });

  it("marks nothing for the excerpt of a value that masks like the published one (#2681 review)", () => {
    document.body.innerHTML = `
      <p data-anglesite-block-id="b1">me@example.com</p>
      <p data-anglesite-block-id="b2">me@gmail.com</p>`;
    expect(revealFinding("email", "me…")).toEqual({ found: true, exact: false, blockId: null });
    document.body.innerHTML = `<p>408-555-1234</p><p>415-555-9934</p>`;
    expect(revealFinding("phone", "•••-•••-••••")).toEqual({ found: true, exact: false, blockId: null });
  });

  it("ignores script and style text", () => {
    document.body.innerHTML = `<script>var e = "jo@example.com";</script><style>/* jo@example.com */</style>`;
    expect(revealFinding("email", "jo…om")).toEqual({ found: false, exact: false, blockId: null });
  });

  it("reports nothing found for a value that is only in an attribute", () => {
    document.body.innerHTML = `<a href="tel:555-222-3367">Call us</a>`;
    expect(revealFinding("phone", "•••-•••-••67").found).toBe(false);
  });

  it("never returns the value", () => {
    document.body.innerHTML = `<p data-anglesite-block-id="b1">jo@example.com</p>`;
    expect(JSON.stringify(revealFinding("email", "jo…om"))).not.toContain("example");
  });

  it("selects the block in a mounted block editor", () => {
    const selected: string[] = [];
    (window as any).__anglesiteWysiwygEngine = { selection: { select: (id: string) => selected.push(id) } };
    document.body.innerHTML = `<p data-anglesite-block-id="b7">SSN 123-45-6789</p>`;
    revealFinding("ssn", "•••-••-••89");
    delete (window as any).__anglesiteWysiwygEngine;
    expect(selected).toEqual(["b7"]);
  });

  it("clears the highlight the first time the owner clicks or types", () => {
    const highlights = new Map<string, unknown>();
    (window as any).Highlight = class { constructor(..._ranges: Range[]) {} };
    (window as any).CSS = { highlights };
    document.body.innerHTML = `<p>SSN 123-45-6789</p>`;
    revealFinding("ssn", "•••-••-••89");
    expect(highlights.has("anglesite-finding")).toBe(true);
    document.dispatchEvent(new Event("keydown"));
    expect(highlights.has("anglesite-finding")).toBe(false);
    highlights.set("anglesite-finding", {});
    document.dispatchEvent(new Event("pointerdown"));
    expect(highlights.has("anglesite-finding")).toBe(true);
    delete (window as any).Highlight;
    delete (window as any).CSS;
  });

  it("is installed as window.anglesite._revealFinding", () => {
    delete (window as any).anglesite;
    installRevealFinding(window);
    document.body.innerHTML = `<p>123-45-6789</p>`;
    expect((window as any).anglesite._revealFinding("ssn", "•••-••-••89").found).toBe(true);
  });
});

/** A stand-in for the mounted rich-text editor that records what `linkFinding` asks of it. */
function fakeEditor(editableIds: string[], { applies = true, rerender = false } = {}) {
  const calls: string[] = [];
  const editor = {
    activeBlockId: null as string | null,
    enter(blockId: string) {
      calls.push(`enter ${blockId}`);
      if (editableIds.includes(blockId)) editor.activeBlockId = blockId;
      // Like a re-render on enter: the block's text nodes are replaced.
      if (rerender) {
        const el = document.querySelector(`[data-anglesite-block-id="${blockId}"]`);
        if (el) el.replaceChildren(...Array.from(el.childNodes, (node) => node.cloneNode(true)));
      }
    },
    setLink(href: string) {
      calls.push(`setLink ${href} on "${window.getSelection()?.toString()}"`);
      if (!applies) return;
      const range = window.getSelection()?.getRangeAt(0);
      const anchor = document.createElement("a");
      anchor.setAttribute("href", href);
      range?.surroundContents(anchor);
    },
    exit() {
      calls.push("exit");
      editor.activeBlockId = null;
    },
  };
  (window as any).__anglesiteWysiwygRichTextEditor = editor;
  return calls;
}

describe("linkFinding", () => {
  beforeEach(() => {
    document.body.innerHTML = "";
    window.getSelection()?.removeAllRanges();
    delete (window as any).__anglesiteWysiwygRichTextEditor;
  });

  it("links the exact address through the editor, and never returns it", () => {
    const calls = fakeEditor(["b2"]);
    document.body.innerHTML = `
      <p data-anglesite-block-id="b1">Sales: al.ex@example.com</p>
      <p data-anglesite-block-id="b2">Write to jo.smith@example.com today.</p>`;
    const result = linkFinding("jo…om");
    expect(result).toEqual({ linked: true, blockId: "b2" });
    expect(calls).toEqual(["enter b2", 'setLink mailto:jo.smith@example.com on "jo.smith@example.com"', "exit"]);
    expect(JSON.stringify(result)).not.toContain("example");
  });

  it("links nothing when no address has the excerpt's mask", () => {
    const calls = fakeEditor(["b1"]);
    document.body.innerHTML = `<p data-anglesite-block-id="b1">Write to jo.smith@example.com</p>`;
    expect(linkFinding("zz…zz")).toEqual({ linked: false, reason: "not-found", blockId: null });
    expect(calls).toEqual([]);
  });

  it("leaves an address that is already in a link", () => {
    const calls = fakeEditor(["b1"]);
    document.body.innerHTML = `<p data-anglesite-block-id="b1"><a href="/contact">jo.smith@example.com</a></p>`;
    expect(linkFinding("jo…om")).toEqual({ linked: false, reason: "already-linked", blockId: "b1" });
    expect(calls).toEqual([]);
  });

  it("reports not editable without a block, without the editor, or when the editor won't enter", () => {
    fakeEditor([]);
    document.body.innerHTML = `<footer>jo.smith@example.com</footer>`;
    expect(linkFinding("jo…om")).toEqual({ linked: false, reason: "not-editable", blockId: null });
    document.body.innerHTML = `<p data-anglesite-block-id="b1">jo.smith@example.com</p>`;
    expect(linkFinding("jo…om")).toEqual({ linked: false, reason: "not-editable", blockId: "b1" });
    delete (window as any).__anglesiteWysiwygRichTextEditor;
    expect(linkFinding("jo…om")).toEqual({ linked: false, reason: "not-editable", blockId: "b1" });
  });

  it("commits a link run through the real editor", async () => {
    document.body.innerHTML = `<p data-anglesite-block-id="t1">Write jo.smith@example.com</p>`;
    const model: BlockModel = {
      path: "src/pages/index.md",
      version: "v1",
      rootIds: ["t1"],
      blocks: {
        t1: {
          id: "t1", kind: "text", componentName: "paragraph", props: {}, slots: {}, sourceSpan: [0, 26],
          richText: [{ kind: "text", text: "Write jo.smith@example.com" }],
        },
      },
    };
    const engine = new WysiwygEngine(model, new FixtureHost(model));
    (window as any).__anglesiteWysiwygRichTextEditor = new RichTextEditor(engine);
    const applied = new Promise<void>((resolve) => {
      const off = engine.onEvent((event) => {
        if (event.type === "applied") { off(); resolve(); }
      });
    });
    expect(linkFinding("jo…om")).toEqual({ linked: true, blockId: "t1" });
    await applied;
    expect(JSON.stringify(engine.modelSync.getBlock("t1")?.richText)).toContain("mailto:jo.smith@example.com");
  });

  it("finds the address again when entering the block re-renders it", () => {
    const calls = fakeEditor(["b1"], { rerender: true });
    document.body.innerHTML = `<p data-anglesite-block-id="b1">Write <em>to</em> jo.smith@example.com</p>`;
    expect(linkFinding("jo…om")).toEqual({ linked: true, blockId: "b1" });
    expect(calls[1]).toBe('setLink mailto:jo.smith@example.com on "jo.smith@example.com"');
    expect(document.querySelector("a")?.textContent).toBe("jo.smith@example.com");
  });

  it("reports not applied when no mailto link holds the address afterwards", () => {
    fakeEditor(["b1"], { applies: false });
    document.body.innerHTML = `<p data-anglesite-block-id="b1">jo.smith@example.com</p>`;
    expect(linkFinding("jo…om")).toEqual({ linked: false, reason: "not-applied", blockId: "b1" });
  });

  it("is installed as window.anglesite._linkFinding", () => {
    fakeEditor(["b1"]);
    delete (window as any).anglesite;
    installRevealFinding(window);
    document.body.innerHTML = `<p data-anglesite-block-id="b1">jo.smith@example.com</p>`;
    expect((window as any).anglesite._linkFinding("jo…om").linked).toBe(true);
  });
});
