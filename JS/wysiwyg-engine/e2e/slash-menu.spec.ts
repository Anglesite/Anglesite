import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";
import type { BlockSpec } from "../src/types.js";

const block = (componentName: string, extra: Partial<BlockSpec> = {}): BlockSpec => ({
  kind: "text", componentName, props: {}, slots: {}, sourceSpan: [0, 0], ...extra,
});
const items = [
  { id: "p", title: "Paragraph", keywords: ["text"], block: block("p") },
  { id: "h2", title: "Heading", keywords: ["title"], block: block("h2") },
  { id: "ul", title: "Bulleted List", keywords: [], block: block("ul", { kind: "element", children: [block("li")] }) },
];

const menu = (page: Page) => page.evaluate(() => window.__slashMenu);

test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__enableTextNavigation([]));
  // As text: Playwright's types can't follow a block that holds blocks.
  await page.evaluate((json) => window.__enableBlockTyping(JSON.parse(json)), JSON.stringify(items));
  await page.locator("#canvas > p").click();
  await page.keyboard.press("End");
  await page.keyboard.press("Enter");
});

test("/ opens the menu at the caret, typing narrows it, and Return puts the block in place", async ({ page }) => {
  await page.keyboard.type("/");
  const line = (await page.locator("#canvas > p").nth(1).boundingBox())!;
  const state = (await menu(page))!;
  expect(state.items).toEqual(["p", "h2", "ul"]);
  expect(state.rect.x).toBeGreaterThanOrEqual(line.x);
  expect(state.rect.y).toBeGreaterThanOrEqual(line.y);
  expect(state.rect.y).toBeLessThan(line.y + line.height);

  await page.keyboard.type("he");
  expect(await menu(page)).toMatchObject({ items: ["h2"], selected: "h2" });
  await page.keyboard.press("Enter");
  expect(await menu(page)).toBeNull();
  await page.keyboard.type("News");
  await expect(page.locator("#canvas > h2")).toHaveText("News");
  await expect.poll(() => page.evaluate(() =>
    Object.values(window.__engine.modelSync.current.blocks).find((b) => b.componentName === "h2")?.richText)).toEqual(
    [{ kind: "text", text: "News" }]);
});

test("the arrow keys choose, and a list takes over the text that is there", async ({ page }) => {
  await page.keyboard.type("Milk /");
  await page.keyboard.press("ArrowUp"); // from the first item to the last
  expect(await menu(page)).toMatchObject({ selected: "ul" });
  await page.keyboard.press("Enter");
  await page.keyboard.type("and eggs");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Bread");
  await expect(page.locator("#canvas > ul > li")).toHaveText(["Milk and eggs", "Bread"]);
  // With a plain space in the page's source, not a non-breaking one.
  await expect.poll(() => page.evaluate(() =>
    Object.values(window.__engine.modelSync.current.blocks).filter((b) => b.componentName === "li").map((b) => b.richText))).toEqual(
    [[{ kind: "text", text: "Milk and eggs" }], [{ kind: "text", text: "Bread" }]]);
});

test("Escape closes the menu and keeps the text and the edit", async ({ page }) => {
  await page.keyboard.type("/he");
  await page.keyboard.press("Escape");
  expect(await menu(page)).toBeNull();
  await page.keyboard.type("llo");
  expect(await menu(page)).toBeNull();
  await expect(page.locator("#canvas > p").nth(1)).toHaveText("/hello");
});
