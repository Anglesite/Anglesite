import { test, expect } from "@playwright/test";
import type { BlockSpec } from "../src/types.js";

const text = (componentName: string, words = ""): BlockSpec => ({
  kind: "text", componentName, props: {}, slots: {}, sourceSpan: [0, 0], ...(words ? { richText: [{ kind: "text", text: words }] } : {}),
});
const element = (componentName: string, ...children: BlockSpec[]): BlockSpec => ({
  kind: "element", componentName, props: {}, slots: {}, sourceSpan: [0, 0], children,
});
const items = [
  { id: "details", title: "Details", keywords: [], block: element("details", text("summary", "Details"), text("p")) },
  { id: "section", title: "Section", keywords: [], block: element("section", text("h2"), text("p")) },
];

test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__enableTextNavigation([]));
  await page.evaluate((json) => window.__enableBlockTyping(JSON.parse(json)), JSON.stringify(items));
  await page.locator("#canvas > p").click();
  await page.keyboard.press("End");
});

test("typing takes the place of the words in a new element, and a space in them is text", async ({ page }) => {
  await page.keyboard.press("Enter");
  await page.keyboard.type("/det");
  await page.keyboard.press("Enter");
  await page.keyboard.type("More about us");
  await expect(page.locator("#canvas > details > summary")).toHaveText("More about us");
  await expect(page.locator("#canvas > details")).not.toHaveAttribute("open");
  await expect.poll(() => page.evaluate(() =>
    Object.values(window.__engine.modelSync.current.blocks).find((b) => b.componentName === "summary")?.richText)).toEqual(
    [{ kind: "text", text: "More about us" }]);
});

test("Return goes from a title to its text, and from an empty last paragraph out of the section", async ({ page }) => {
  await page.keyboard.press("Enter");
  await page.keyboard.type("/sec");
  await page.keyboard.press("Enter");
  for (const words of ["Title", "First", "", "After"]) {
    if (words !== "Title") await page.keyboard.press("Enter");
    await page.keyboard.type(words);
  }
  await expect(page.locator("#canvas > section > h2")).toHaveText("Title");
  await expect(page.locator("#canvas > section > p")).toHaveText(["First"]);
  await expect(page.locator("#canvas > section + p")).toHaveText("After");
});

test("Insert ▸ Line Break starts a new line in the same paragraph", async ({ page }) => {
  await page.evaluate(() => window.__richText.insertLineBreak());
  await page.keyboard.type("again");
  await expect.poll(() => page.locator("#canvas > p").evaluate((p) => (p as HTMLElement).innerText)).toBe("Edit me\nagain");
  await expect.poll(() => page.evaluate(() =>
    // The caret is in a word with a format, so the break is too.
    JSON.stringify(window.__engine.modelSync.current.blocks).includes(`"kind":"break"`))).toBe(true);
});
