// @vitest-environment jsdom
import { describe, it, expect, beforeEach } from "vitest";
import { installRevealFinding, maskDigits, maskExcerpt, revealFinding } from "../../src/host/reveal-finding.js";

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
