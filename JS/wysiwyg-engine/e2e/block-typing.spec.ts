import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

/** Waits until the page shows these paragraphs, and the engine's model has the same ones: typed text
 *  gets there after a short pause. */
async function expectParagraphs(page: Page, expected: string[], tag?: string): Promise<void> {
  await expect.poll(() => page.evaluate((only) => ({
    shown: Array.from(document.querySelectorAll<HTMLElement>("#canvas > p"), (p) => p.innerText.replace(/\n$/, "")),
    model: window.__engine.modelSync.current.rootIds
      .map((id) => window.__engine.modelSync.getBlock(id)!)
      .filter((block) => block.kind === "text" && (!only || block.componentName !== "h2"))
      .map((block) => (block.richText ?? []).map((run) => run.text).join("")),
  }), tag)).toEqual({ shown: expected, model: expected });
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
  await expectParagraphs(page, ["Edit me now", "Second", "", "Fourth"]);

  await page.keyboard.press("Home");
  await page.keyboard.press("Backspace"); // the empty one goes
  await page.keyboard.press("Backspace"); // and this one joins
  await page.keyboard.type(", ");
  await expectParagraphs(page, ["Edit me now", "Second, Fourth"]);
});

test("an empty new paragraph has a line of its own, and Return in the middle splits the text", async ({ page }) => {
  await page.keyboard.press("Enter");
  const boxes = await page.locator("#canvas > p").evaluateAll((els) => els.map((el) => el.getBoundingClientRect().height));
  expect(boxes[1]).toBeCloseTo(boxes[0]!, 0);

  await page.keyboard.press("ArrowLeft"); // back to the end of the first one
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("Enter");
  await page.keyboard.type("h");
  await expectParagraphs(page, ["Edit m", "he", ""]);
  expect(await page.locator("#canvas > p").nth(1).locator("strong").count()).toBe(1);
});

test("copied paragraphs, a heading and a list are blocks of the page, and typing goes on after them", async ({ page }) => {
  await page.keyboard.press("ArrowLeft"); // before the last letter
  await page.evaluate(() => {
    const clipboardData = new DataTransfer();
    clipboardData.setData("text/html", `<p style="color:red">y <b>big</b></p><h2>Head</h2><ul><li>One</li></ul><p>Last</p>`);
    document.activeElement!.dispatchEvent(new ClipboardEvent("paste", { clipboardData, bubbles: true, cancelable: true }));
  });
  await page.keyboard.type("!");
  await expectParagraphs(page, ["Edit my big", "Last!e"], "p");
  await expect(page.locator("#canvas > h2")).toHaveText("Head");
  await expect(page.locator("#canvas > ul > li")).toHaveText(["One"]);
  expect(await page.locator("#canvas [style*=red]").count()).toBe(0);
});

test("Shift-Return adds a line break to the same paragraph", async ({ page }) => {
  await page.keyboard.press("Shift+Enter");
  await page.keyboard.type("Next line");
  await expectParagraphs(page, ["Edit me\nNext line"]);
});
