// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { ELEMENT_MARK_ID, revealElement } from "../../src/host/reveal-element.js";

describe("revealElement", () => {
  const selected: string[] = [];

  beforeEach(() => {
    selected.length = 0;
    (window as any).__anglesiteWysiwygEngine = { selection: { select: (id: string) => selected.push(id) } };
    document.body.innerHTML = `
      <p>Text</p>
      <section data-anglesite-block-id="b1"><a href="/x"></a></section>`;
  });

  afterEach(() => {
    document.getElementById(ELEMENT_MARK_ID)?.remove();
    delete (window as any).__anglesiteWysiwygEngine;
  });

  it("marks the element and selects its block, and the page's markup stays as it was", () => {
    const before = document.body.innerHTML;
    expect(revealElement('a[href="/x"]')).toEqual({ found: true, exact: true, blockId: "b1" });
    expect(selected).toEqual(["b1"]);
    expect(document.getElementById(ELEMENT_MARK_ID)).not.toBeNull();
    expect(document.body.innerHTML).toBe(before);
  });

  it("marks an element of the layout, which has no block", () => {
    expect(revealElement("p")).toEqual({ found: true, exact: true, blockId: null });
    expect(selected).toEqual([]);
  });

  it("has one mark at a time, and takes it off at the next key or click", () => {
    revealElement("p");
    revealElement("a");
    expect(document.querySelectorAll(`#${ELEMENT_MARK_ID}`)).toHaveLength(1);
    document.dispatchEvent(new Event("keydown"));
    expect(document.getElementById(ELEMENT_MARK_ID)).toBeNull();
  });

  it.each(["h1", "a[href="])("marks nothing for %s", (selector) => {
    expect(revealElement(selector)).toEqual({ found: false, exact: false, blockId: null });
    expect(document.getElementById(ELEMENT_MARK_ID)).toBeNull();
  });
});
