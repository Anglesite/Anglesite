import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

// A new paragraph with the caret at its end. The app's Format menu calls the same object of the page.
test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.addStyleTag({ content: ".text-start { text-align: start } .text-end { text-align: end } .text-center { text-align: center }" });
  await page.evaluate(() => window.__enableTextNavigation([]));
  await page.evaluate(() => window.__enableBlockTyping());
  await page.locator("#canvas > p").click();
  await page.keyboard.press("End");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Fresh bread");
});

const text = (page: Page) => page.locator("#canvas > p").last();

const saved = (page: Page, name: string) =>
  page.evaluate((name) => {
    const { rootIds, blocks } = window.__engine.modelSync.current;
    return blocks[rootIds.at(-1)!]?.props[name] ?? null;
  }, name);

test("an aligned text looks so, and typing goes on in it", async ({ page }) => {
  expect(await page.evaluate(() => window.__textLayout.align("center"))).toBe(true);
  await expect(text(page)).toHaveCSS("text-align", "center");
  await page.keyboard.type("!");
  await expect(text(page)).toHaveText("Fresh bread!");
  expect(await saved(page, "class")).toBe("text-center");
});

test("left stays left in a text that goes from right to left", async ({ page }) => {
  expect(await page.evaluate(() => window.__textLayout.direct("rtl"))).toBe(true);
  await expect(text(page)).toHaveCSS("direction", "rtl");
  expect(await page.evaluate(() => window.__textLayout.state()?.align)).toBe("right");
  expect(await page.evaluate(() => window.__textLayout.align("left"))).toBe(true);
  expect(await page.evaluate(() => window.__textLayout.state()?.align)).toBe("left");
  expect(await saved(page, "class")).toBe("text-end");
  expect(await saved(page, "dir")).toBe("rtl");
});

test("a style goes on the selected word only, which stays selected", async ({ page }) => {
  for (let i = 0; i < 5; i++) await page.keyboard.press("Shift+ArrowLeft");
  expect(await page.evaluate(() => window.__textLayout.pasteStyle({ formats: ["strong"], align: "center" }))).toBe(true);
  await expect(text(page).locator("strong")).toHaveText("bread");
  expect(await page.evaluate(() => getSelection()!.toString())).toBe("bread");
  expect(await page.evaluate(() => window.__textLayout.copyStyle())).toEqual({ formats: ["strong"], align: "left" });
  expect(await saved(page, "class")).toBe(null);
});
