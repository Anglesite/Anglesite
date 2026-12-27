import { test, expect } from "@playwright/test";
import type { TextBarAction } from "../src/host/selection-toolbar.js";

/** Selects "Edit" (the first 4 characters of t1's leading text node — see fixture-page.ts's
 *  `initialModel`) the same way rich-text.spec.ts's bold-toggle test does, then waits a tick for
 *  the browser's own `selectionchange` event (fired asynchronously, unlike jsdom) to reach
 *  `SelectionToolbar`. */
async function selectEditWord(page: import("@playwright/test").Page): Promise<void> {
  await page.evaluate(() => window.__richText.enter("t1"));
  const block = page.locator('[data-anglesite-block-id="t1"]');
  await block.evaluate((el) => {
    const textNode = el.firstChild;
    if (!textNode) throw new Error("expected a text node");
    const range = document.createRange();
    range.setStart(textNode, 0);
    range.setEnd(textNode, 4); // "Edit" (of "Edit ")
    const selection = window.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(range);
  });
}

type Page = import("@playwright/test").Page;
/** What the host's native bar shows. */
const bar = (page: Page) => page.evaluate(() => window.__textBar);
const phase = (page: Page) => page.evaluate(() => window.__textBar?.phase ?? null);
const press = (page: Page, action: TextBarAction) =>
  page.evaluate((name) => window.__selectionToolbar.perform(name as TextBarAction), action);

test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__enableBlockTyping()); // keeps the page after an op, like a real site
  await selectEditWord(page);
  await expect.poll(() => phase(page)).toEqual({ kind: "buttons" });
});

test("the bar is where the selected text is, and closes with the selection", async ({ page }) => {
  const { rect } = (await bar(page))!;
  expect(rect.width).toBeGreaterThan(5);
  expect(rect.height).toBeGreaterThan(5);
  await page.evaluate(() => window.getSelection()?.removeAllRanges());
  await expect.poll(() => bar(page)).toBeNull();
});

test("it opens when a drag over the text ends", async ({ page }) => {
  // A press on text that is selected would drag that text.
  await page.evaluate(() => window.getSelection()?.removeAllRanges());
  await expect.poll(() => bar(page)).toBeNull();
  const box = (await page.locator('[data-anglesite-block-id="t1"]').boundingBox())!;
  await page.mouse.move(box.x + 9, box.y + box.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + 60, box.y + box.height / 2, { steps: 4 });
  await expect.poll(() => bar(page)).toBeNull();
  await page.mouse.up();
  await expect.poll(() => phase(page)).toEqual({ kind: "buttons" });
});

test("a format goes on and off, and the text stays selected", async ({ page }) => {
  const block = page.locator('[data-anglesite-block-id="t1"]');
  await press(page, "em");
  await expect(block.locator("em")).toHaveText("Edit");
  await expect.poll(async () => (await bar(page))?.formats).toEqual(["em"]);
  await press(page, "em");
  await expect(block.locator("em")).toHaveCount(0);
  expect(await page.evaluate(() => window.getSelection()!.toString())).toBe("Edit");
});

test("a rewrite is shown first, and Accept puts it in the text", async ({ page }) => {
  const block = page.locator('[data-anglesite-block-id="t1"]');
  await press(page, "rewrite");
  expect(await phase(page)).toEqual({ kind: "rewriting" });
  await page.evaluate(() => window.__resolveWritingHelp({ status: "rewritten", text: "Modify" }));
  await expect.poll(() => phase(page)).toEqual({ kind: "preview", text: "Modify" });
  await expect(block).toContainText("Edit me");
  await press(page, "accept");
  await expect.poll(() => bar(page)).toBeNull();
  await expect(block).toContainText("Modify me");
});

test("Discard leaves the text as it is", async ({ page }) => {
  await press(page, "tighten");
  await page.evaluate(() => window.__resolveWritingHelp({ status: "rewritten", text: "Modify" }));
  await expect.poll(() => phase(page)).toMatchObject({ kind: "preview" });
  await press(page, "discard");
  await expect.poll(() => phase(page)).toEqual({ kind: "buttons" });
  await expect(page.locator('[data-anglesite-block-id="t1"]')).toContainText("Edit me");
});
