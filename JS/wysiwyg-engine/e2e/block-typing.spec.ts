import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

/** The paragraphs on the page, and the same as the engine has them. */
async function paragraphs(page: Page): Promise<string[]> {
  const [shown, model] = await page.evaluate(() => [
    Array.from(document.querySelectorAll<HTMLElement>("#canvas > p"), (p) => p.innerText.replace(/\n$/, "")),
    Object.values(window.__engine.modelSync.current.rootIds)
      .map((id) => window.__engine.modelSync.getBlock(id)!)
      .filter((block) => block.kind === "text")
      .map((block) => (block.richText ?? []).map((run) => run.text).join("")),
  ]);
  expect(model).toEqual(shown);
  return shown as string[];
}

test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__enableTextNavigation([]));
  await page.evaluate(() => window.__enableBlockTyping());
  await page.locator("#canvas > p").click();
  await page.keyboard.press("End");
});

test("typing goes on in a new paragraph after Return, and Backspace joins it back", async ({ page }) => {
  await page.keyboard.type(" now");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Second");
  await page.keyboard.press("Enter");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Fourth", { delay: 5 });
  await expect.poll(() => paragraphs(page)).toEqual(["Edit me now", "Second", "", "Fourth"]);

  await page.keyboard.press("Home");
  await page.keyboard.press("Backspace"); // the empty one goes
  await page.keyboard.press("Backspace"); // and this one joins
  await page.keyboard.type(", ");
  await expect.poll(() => paragraphs(page)).toEqual(["Edit me now", "Second, Fourth"]);
});

test("an empty new paragraph has a line of its own, and Return in the middle splits the text", async ({ page }) => {
  await page.keyboard.press("Enter");
  const boxes = await page.locator("#canvas > p").evaluateAll((els) => els.map((el) => el.getBoundingClientRect().height));
  expect(boxes[1]).toBeCloseTo(boxes[0]!, 0);

  await page.keyboard.press("ArrowLeft"); // back to the end of the first one
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("Enter");
  await page.keyboard.type("h");
  await expect.poll(() => paragraphs(page)).toEqual(["Edit m", "he", ""]);
  expect(await page.locator("#canvas > p").nth(1).locator("strong").count()).toBe(1);
});

test("Shift-Return adds a line break to the same paragraph", async ({ page }) => {
  await page.keyboard.press("Shift+Enter");
  await page.keyboard.type("Next line");
  await expect.poll(() => paragraphs(page)).toEqual(["Edit me\nNext line"]);
});
