// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { preview, report, watch } from "../../src/host/page-styles.js";

const posted = vi.fn();

function addStyle(css: string, id = ""): HTMLStyleElement {
  const style = document.createElement("style");
  style.id = id;
  style.textContent = css;
  document.head.append(style);
  return style;
}

const color = () => (document.querySelector("h1") as HTMLElement).style.getPropertyValue("color");
const lastColor = () => posted.mock.lastCall?.[0].rules[0]?.declarations[0]?.value;

beforeEach(() => {
  posted.mockClear();
  (window as any).webkit = { messageHandlers: { wysiwyg: { postMessage: posted } } };
  document.head.innerHTML = "";
  document.body.innerHTML = '<h1 data-anglesite-block-id="b1">Title</h1>';
  addStyle("h1 { color: red }");
});
afterEach(() => {
  watch(null);
  delete (window as any).webkit;
});

describe("the styles of a block on a page", () => {
  it("gives the site's rules for a block, and not the editor's own", () => {
    addStyle("h1 { outline: 0 }", "__anglesite-wysiwyg-hover-style");
    expect(report("b1")?.rules.map((rule) => rule.declarations)).toEqual([[{ property: "color", value: "red" }]]);
    expect(report("gone")).toBeNull();
  });

  it("posts a report at once and at each change of the site's styles, until it stops", async () => {
    watch("b1");
    expect(posted).toHaveBeenCalledTimes(1);
    expect(posted.mock.lastCall?.[0]).toMatchObject({ type: "anglesite:matched-styles", block: "b1" });

    document.querySelector("style")!.textContent = "h1 { color: green }";
    await vi.waitFor(() => expect(lastColor()).toBe("green"));

    posted.mockClear();
    addStyle("h1 { outline: 0 }", "anglesite-scrub");
    watch(null);
    addStyle("h1 { color: blue }");
    await new Promise((resolve) => setTimeout(resolve));
    expect(posted).not.toHaveBeenCalled();
  });

  it("shows a value on the block, keeps its own style attribute, and leaves the value out of a report", () => {
    const heading = document.querySelector("h1")!;
    heading.setAttribute("style", "top: 0");
    preview("b1", "color", "blue");
    preview("b1", "color", "navy");
    expect(color()).toBe("navy");
    expect(report("b1")?.elements[0]?.inline).toEqual([{ property: "top", value: "0px" }]);
    expect(heading.getAttribute("style")).toBe("top: 0");

    preview("b1", "color", "blue");
    preview("b1", "color", null);
    expect(color()).toBe("");
  });
});
