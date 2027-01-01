import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

// A new paragraph with the word "Tea", all of it selected. The fixture keeps the page as it is after a
// change, as a real site does.
test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__enableTextNavigation([]));
  await page.evaluate(() => window.__enableBlockTyping());
  await page.locator("#canvas > p").click();
  await page.keyboard.press("End");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Tea");
  await page.keyboard.press("ControlOrMeta+a");
});

/** The saved runs of the last paragraph. A browser writes some typed spaces as no-break spaces. */
const saved = (page: Page) =>
  page.evaluate(() => {
    const { rootIds, blocks } = window.__engine.modelSync.current;
    return (blocks[rootIds.at(-1)!]?.richText ?? []).map((run) => ({ ...run, text: run.text.replaceAll("\u00a0", " ") }));
  });

test("a reading is over the text, and typing goes on after it", async ({ page }) => {
  expect(await page.evaluate(() => {
    window.__richText.beginValueEdit("ruby");
    return window.__richText.commitValueEdit("ruby", "tee");
  })).toBe("applied");
  await expect(page.locator("#canvas ruby > rt")).toHaveText("tee");
  await page.keyboard.type(" time");
  await expect(page.locator("#canvas ruby > rt")).toHaveText("tee");
  await expect.poll(() => saved(page)).toEqual([{ kind: "ruby", text: "Tea", value: "tee" }, { kind: "text", text: " time" }]);
});

test("each character has its own reading, and a format goes around all of them", async ({ page }) => {
  await page.keyboard.type("東京は");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("Shift+ArrowLeft");
  await page.keyboard.press("Shift+ArrowLeft");
  expect(await page.evaluate(() => {
    const parts = window.__richText.beginValueEdit("ruby")?.characters ?? [];
    return window.__richText.commitValueEdit("ruby", parts.map((text, i) => ({ text, value: ["とう", "きょう"][i]! })));
  })).toBe("applied");
  await expect(page.locator("#canvas ruby > rt")).toHaveText(["とう", "きょう"]);
  await page.locator("#canvas ruby").click();
  await page.evaluate(() => window.__richText.toggleFormat("strong"));
  await expect(page.locator("#canvas strong > ruby > rt")).toHaveText(["とう", "きょう"]);
  const ruby = [{ kind: "ruby", text: "東", value: "とう" }, { kind: "ruby", text: "京", value: "きょう", start: "pair" }];
  await expect.poll(() => saved(page)).toEqual([{ kind: "strong", text: "東京", children: ruby }, { kind: "text", text: "は" }]);
});

test("a date goes on the selected text, which stays selected", async ({ page }) => {
  expect(await page.evaluate(() => {
    window.__richText.beginValueEdit("time");
    return window.__richText.commitValueEdit("time", "2027-01-01");
  })).toBe("applied");
  await expect(page.locator("#canvas time")).toHaveAttribute("datetime", "2027-01-01");
  expect(await page.evaluate(() => getSelection()!.toString())).toBe("Tea");
  await expect.poll(() => saved(page)).toEqual([{ kind: "time", text: "Tea", value: "2027-01-01" }]);
});
