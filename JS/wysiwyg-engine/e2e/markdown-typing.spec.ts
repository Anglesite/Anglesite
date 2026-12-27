import { test, expect } from "@playwright/test";
import type { Page } from "@playwright/test";

test.beforeEach(async ({ page }) => {
  await page.goto("/fixture.html");
  await page.evaluate(() => window.__enableTextNavigation([]));
  await page.evaluate(() => window.__enableBlockTyping());
  await page.locator("#canvas > p").click();
  await page.keyboard.press("End");
  await page.keyboard.press("Enter");
});

/** The runs that are saved for each text block after the first, once the typing is. */
const saved = (page: Page) =>
  page.evaluate(() => {
    const list = (ids: string[]): unknown[] => ids.flatMap((id) => {
      const block = window.__engine.modelSync.getBlock(id)!;
      const inside = list(Object.values(block.slots).flat());
      return block.kind === "text"
        ? [[block.componentName, ...(block.richText ?? []).map((run) => `${run.kind}:${run.text}`)], ...inside]
        : inside;
    });
    return list(window.__engine.modelSync.current.rootIds).slice(1);
  });

test("a list from a dash, and Return in an empty item ends it", async ({ page }) => {
  await page.keyboard.type("- Milk");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Eggs");
  await page.keyboard.press("Enter");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Thanks");
  await expect(page.locator("#canvas > ul > li")).toHaveText(["Milk", "Eggs"]);
  await expect(page.locator("#canvas > ul + p")).toHaveText("Thanks");
  await expect.poll(() => saved(page)).toEqual([["li", "text:Milk"], ["li", "text:Eggs"], ["p", "text:Thanks"]]);
});

test("Tab puts an item under the one before it, and the text of both goes on being editable", async ({ page }) => {
  await page.keyboard.type("- Milk");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Oat");
  await page.keyboard.press("Tab");
  await page.keyboard.type(" milk");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Eggs");
  await page.keyboard.press("Shift+Tab");
  await expect(page.locator("#canvas > ul > li > ul > li")).toHaveText(["Oat milk"]);
  await expect(page.locator("#canvas > ul > li").nth(1)).toHaveText("Eggs");

  // In the text of an item that has a list, Select All takes that text only.
  await page.keyboard.press("ArrowUp");
  await page.keyboard.press("ArrowUp");
  await page.keyboard.press("ControlOrMeta+a");
  await page.keyboard.type("Drinks");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Soy");
  await expect.poll(() => saved(page)).toEqual([
    ["li", "text:Drinks"], ["li", "text:Soy"], ["li", "text:Oat milk"], ["li", "text:Eggs"],
  ]);
  await expect(page.locator("#canvas > ul > li").nth(1).locator("ul > li")).toHaveText(["Oat milk"]);
});

test("a heading, a line, and Backspace that makes a paragraph again", async ({ page }) => {
  await page.keyboard.type("## Hours");
  await page.keyboard.press("Home");
  await page.keyboard.press("Backspace");
  await expect(page.locator("#canvas > h2")).toHaveCount(0);
  await page.keyboard.press("End");
  await page.keyboard.press("Enter");
  await page.keyboard.type("---");
  await page.keyboard.type("After");
  await expect(page.locator("#canvas > hr + p")).toHaveText("After");
  await expect.poll(() => saved(page)).toEqual([["p", "text:Hours"], ["p", "text:After"]]);
});

test("bold, italic and code end where their marks end, with plain spaces around them", async ({ page }) => {
  await page.keyboard.type("so **very big** and *odd*, `x` too");
  await expect(page.locator("#canvas > p strong").last()).toHaveText("very big");
  await expect.poll(() => saved(page)).toEqual([
    ["p", "text:so ", "strong:very big", "text: and ", "em:odd", "text:, ", "code:x", "text: too"],
  ]);
});

test("a code block from three backticks keeps its lines and spaces, and Return on an empty line ends it", async ({ page }) => {
  await page.keyboard.type("```if (a) {");
  await page.keyboard.press("Enter");
  await page.keyboard.press("Tab");
  await page.keyboard.type("b()  // c");
  await page.keyboard.press("Enter");
  await page.keyboard.press("Backspace");
  await page.keyboard.press("Backspace");
  await page.keyboard.type("}");
  await page.keyboard.press("Enter");
  await page.keyboard.press("Enter");
  await page.keyboard.type("Thanks");
  const code = "if (a) {\n  b()  // c\n}";
  await expect(page.locator("#canvas > pre + p")).toHaveText("Thanks");
  expect(await page.locator("#canvas > pre > code").evaluate((el) => el.textContent)).toBe(code);
  await expect.poll(() => saved(page)).toEqual([["pre", `code:${code}`], ["p", "text:Thanks"]]);
});

test("a code block that is emptied can be typed in again, and Backspace makes it a paragraph", async ({ page }) => {
  await page.keyboard.type("```a");
  await page.keyboard.press("Backspace");
  await page.keyboard.type("b");
  await expect.poll(() => saved(page)).toEqual([["pre", "code:b"]]);
  await page.keyboard.press("Backspace");
  await page.keyboard.press("Backspace");
  await page.keyboard.type("c");
  await expect.poll(() => saved(page)).toEqual([["p", "text:c"]]);
});
